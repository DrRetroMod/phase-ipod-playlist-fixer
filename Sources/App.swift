import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct PlaylistFixerApp: App {
    var body: some Scene {
        WindowGroup("Phase (iPod Game) Playlist Fixer") {
            ContentView().frame(width: 360)
        }
        .windowResizability(.contentSize)
    }
}

@MainActor
final class Model: ObservableObject {
    @Published var itunesReady = ITunesSetup.isReady
    @Published var ipods: [IPod] = []
    @Published var ipod: IPod? { didSet { loadPlaylists() } }
    @Published var playlists: [ITunesDB.Playlist] = []
    @Published var playlistID: UInt64?
    @Published var busy = false
    @Published var progress: Double = 0
    @Published var status = ""
    @Published var confirm: SyncPlan?
    @Published var confirmClear = false
    @Published var alert: String?
    @Published var showGuide = false
    @Published var allowOverCap = UserDefaults.standard.bool(forKey: "allowOverCap") {
        didSet { UserDefaults.standard.set(allowOverCap, forKey: "allowOverCap") }
    }
    @Published var confirmOverCap = false
    @Published var rosettaOK = true          // checked in the background by start()
    @Published var warning: String?          // Phase points at a playlist that is gone
    private var db: ITunesDB?
    private var dbDate: Date?                // when the loaded database was written

    private var started = false

    /// Called once the window is up (not during init: SwiftUI must not be re-entered while building views).
    func start() {
        guard !started else { return }
        started = true
        refresh()
        // show the checklist on first launch, or while setup isn't finished
        showGuide = !UserDefaults.standard.bool(forKey: "guideSeen") || !itunesReady || ipod?.hasPhase != true
        checkRosetta()
    }

    func checkRosetta() {
        Task.detached {
            let ok = Rosetta.installed
            await MainActor.run { self.rosettaOK = ok }
        }
    }

    func confirmText(_ plan: SyncPlan) -> String {
        var t = "“\(plan.playlist.name)”: \(plan.usable) songs, \(plan.todo.count) to analyze"
        if !plan.todo.isEmpty { t += " (about \(max(1, plan.todo.count * 2 / 60)) min)" }
        if !plan.skipped.isEmpty { t += ", \(plan.skipped.count) skipped" }
        t += "."
        let capped = plan.skipped.filter { $0.1.hasPrefix("over Phase") }.count
        if capped > 0 {
            t += "\n\nThe playlist has more than \(Sync.songCap) songs, Phase's limit: only the first \(Sync.songCap) are used."
        }
        if allowOverCap && plan.usable > Sync.songCap {
            t += "\n\nMore than \(Sync.songCap) songs is untested: Phase may ignore the extra songs or misbehave."
        }
        return t + "\n\nLet Finder finish syncing the iPod first. Phase will use this playlist. The current Phase Library is backed up first."
    }

    func guideSeen() { UserDefaults.standard.set(true, forKey: "guideSeen") }

    func refresh() {
        ipods = IPod.all()
        if ipod == nil || !ipods.contains(where: { $0 == ipod }) { ipod = ipods.first }
        else { loadPlaylists() }
        if ipods.isEmpty { status = "Connect your iPod with disk mode enabled." }
    }

    private func loadPlaylists() {
        let chosen = playlistID
        playlists = []; playlistID = nil; db = nil; warning = nil
        dbDate = databaseDate()
        guard let ipod else { return }
        do {
            let d = try ITunesDB.load(ipod: ipod.url)
            db = d
            playlists = d.playlists.filter { !$0.isLibrary && !$0.items.isEmpty }
            let inUse = (try? PhaseLibrary.read(ipod.phaseData.appendingPathComponent("Phase Library")))??.playlistID
            playlistID = Sync.preferredPlaylist(playlists, chosen: chosen, inUse: inUse)
            if let inUse, !d.playlists.contains(where: { $0.pid == inUse }) {
                warning = "The playlist Phase was using is no longer on this iPod. Choose a playlist and sync again."
            }
            status = ipod.hasPhase ? "Ready." : "Open Phase on the iPod once first, then click ↻."
        } catch { status = error.localizedDescription }
    }

    private func databaseDate() -> Date? {
        guard let dir = ipod?.url.appendingPathComponent("iPod_Control/iTunes") else { return nil }
        return ["iTunesCDB", "iTunesDB"].compactMap {
            (try? FileManager.default.attributesOfItem(atPath: dir.appendingPathComponent($0).path))?[.modificationDate] as? Date
        }.max()
    }

    var refreshBlocked: Bool { busy || confirm != nil || confirmClear }

    /// Check on activation, volume changes and after a protected operation ends.
    func refreshIfChanged() {
        guard started, !refreshBlocked else { return }
        if IPod.all() != ipods || databaseDate() != dbDate { refresh() }
    }

    func chooseITunes() {
        let p = NSOpenPanel()
        p.message = "Choose iTunes10.7.dmg (or iTunes.app / Install iTunes.pkg)"
        p.allowedContentTypes = [.diskImage, .applicationBundle, .item]
        p.allowsMultipleSelection = false
        guard p.runModal() == .OK, let url = p.url else { return }
        busy = true; status = "Checking iTunes…"
        Task.detached {
            do {
                try ITunesSetup.install(from: url)
                await MainActor.run { self.itunesReady = true; self.busy = false; self.status = "iTunes 10.7 verified." }
            } catch {
                await MainActor.run { self.busy = false; self.status = ""; self.alert = error.localizedDescription }
            }
        }
    }

    func prepare() {
        let wanted = playlists.first { $0.pid == playlistID }
        refresh()                            // Finder may have synced since the list was read
        guard let ipod, let db, let wanted else { return }
        guard let pl = playlists.first(where: { $0.pid == wanted.pid }) else {
            alert = "“\(wanted.name)” is no longer on the iPod. Choose a playlist again."
            return
        }
        guard ipod.hasPhase else {
            alert = "Phase hasn't been opened on this iPod yet. Open it once on the iPod, then reconnect and sync again."
            return
        }
        if !rosettaOK {
            checkRosetta()                   // in case it was installed since
            alert = "This app needs Rosetta. Install it from Terminal with:\nsoftwareupdate --install-rosetta"
            return
        }
        do { confirm = try Sync.plan(ipod: ipod, db: db, playlist: pl, allowOverCap: allowOverCap) }
        catch { alert = error.localizedDescription }
    }

    func execute(_ plan: SyncPlan) {
        busy = true; progress = 0
        status = plan.todo.isEmpty ? "Updating the iPod…" : "Analyzing \(plan.todo.count) songs…"
        Task.detached {
            do {
                let r = try await Sync.execute(plan) { done, total, what in
                    Task { @MainActor in
                        guard self.busy else { return }      // a late update must not replace "Done"
                        self.progress = total == 0 ? 1 : Double(done) / Double(total)
                        self.status = total == 0 ? what : "\(done)/\(total)  \(what)"
                    }
                }
                await MainActor.run {
                    self.busy = false; self.progress = 1
                    self.warning = nil
                    self.status = "Done: “\(plan.playlist.name)” has \(plan.usable - r.failed.count) songs ready (\(r.written) new"
                        + (r.failed.isEmpty ? ")." : ", \(r.failed.count) failed).") + " Eject the iPod, then play."
                    if !r.failed.isEmpty {
                        self.alert = "These songs couldn't be analyzed:\n" +
                            r.failed.prefix(15).map { "• \($0.0): \($0.1)" }.joined(separator: "\n")
                    }
                }
            } catch {
                await MainActor.run { self.busy = false; self.status = ""; self.alert = error.localizedDescription }
            }
        }
    }

    func clear() {
        guard let ipod else { return }
        do {
            let n = try Sync.clearSongData(ipod)
            refresh(); status = "Removed \(n) song files. Saves were not touched."
        } catch { alert = error.localizedDescription }
    }

    func restore() {
        guard let ipod else { return }
        do { _ = try Sync.restoreLatestBackup(ipod); refresh(); status = "Previous Phase Library restored." }
        catch { alert = error.localizedDescription }
    }

    func eject() {
        guard let ipod else { return }
        do { try NSWorkspace.shared.unmountAndEjectDevice(at: ipod.url); refresh(); status = "Ejected. You can unplug the iPod." }
        catch { alert = error.localizedDescription }
    }
}

struct ContentView: View {
    @StateObject private var m = Model()

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: m.itunesReady ? "checkmark.circle.fill" : "exclamationmark.circle")
                    .foregroundStyle(m.itunesReady ? .green : .orange)
                Text(m.itunesReady ? "iTunes 10.7 ready" : "iTunes 10.7 needed")
                Spacer()
                Button(m.itunesReady ? "Change…" : "Choose…") { m.chooseITunes() }.disabled(m.busy)
            }
            if !m.itunesReady {
                Link("Download iTunes10.7.dmg from Apple", destination: ITunesSetup.downloadURL).font(.caption)
            }
            Divider()
            HStack {
                Picker("iPod", selection: $m.ipod) {
                    if m.ipods.isEmpty { Text("None found").tag(IPod?.none) }
                    ForEach(m.ipods) { Text($0.name).tag(IPod?.some($0)) }
                }
                Button { m.refresh() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(.borderless).help("Look for iPods again").disabled(m.busy)
            }
            Picker("Playlist", selection: $m.playlistID) {
                ForEach(m.playlists) { Text("\($0.name)  (\($0.items.count))").tag(UInt64?.some($0.pid)) }
            }
            .disabled(m.playlists.isEmpty)
            HStack {
                Button("Sync Phase songs") { m.prepare() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(m.busy || !m.itunesReady || m.ipod == nil || m.playlistID == nil)
                Button("Eject") { m.eject() }.disabled(m.busy || m.ipod == nil)
                Spacer()
                Button { m.showGuide = true } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.borderless).help("Getting started")
                Menu {
                    Button("Getting started…") { m.showGuide = true }
                    Divider()
                    Button("Clear Phase song data…") { m.confirmClear = true }
                    Button("Restore previous Phase Library") { m.restore() }
                    Divider()
                    Toggle("Allow more than \(Sync.songCap) songs (untested)", isOn: Binding(
                        get: { m.allowOverCap },
                        set: { if $0 { m.confirmOverCap = true } else { m.allowOverCap = false } }))
                } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().disabled(m.busy || m.ipod == nil)
            }
            if m.busy { ProgressView(value: m.progress) }
            if let w = m.warning {
                Label(w, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(m.status).font(.caption).foregroundStyle(.secondary).lineLimit(3)
        }
        .padding(14)
        .task { m.start() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in m.refreshIfChanged() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in m.refreshIfChanged() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in m.refreshIfChanged() }
        .onChange(of: m.refreshBlocked) { blocked in
            if !blocked { m.refreshIfChanged() }
        }
        .sheet(isPresented: $m.showGuide) { GuideView(m: m) }
        .alert("Sync Phase songs?", isPresented: Binding(get: { m.confirm != nil }, set: { if !$0 { m.confirm = nil } }),
               presenting: m.confirm) { plan in
            Button("Sync") { m.execute(plan) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text(m.confirmText(plan))
        }
        .alert("Allow more than \(Sync.songCap) songs?", isPresented: $m.confirmOverCap) {
            Button("Allow (untested)") { m.allowOverCap = true }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Phase is documented to support up to \(Sync.songCap) songs, so by default only the first \(Sync.songCap) songs of a playlist are used. Nobody has tested what the game does with more: it may ignore the extra songs, slow down, or crash. Your saves aren't touched, and you can always restore the previous Phase Library from this menu.")
        }
        .alert("Clear Phase song data?", isPresented: $m.confirmClear) {
            Button("Clear", role: .destructive) { m.clear() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Deletes the generated song files and the Phase Library on the iPod. Your saves and scores are kept. Songs are analyzed again on the next sync.")
        }
        .alert("Phase Playlist Fixer", isPresented: Binding(get: { m.alert != nil }, set: { if !$0 { m.alert = nil } })) {
            Button("OK") {}
        } message: { Text(m.alert ?? "") }
    }
}
