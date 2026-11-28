import CryptoKit
import Foundation

enum EngineError: LocalizedError {
    case message(String)
    var errorDescription: String? { if case .message(let m) = self { return m }; return nil }
}

/// Where the app keeps the user's extracted iTunes executable, staging and backups.
enum Paths {
    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let u = base.appendingPathComponent("Phase Playlist Fixer", isDirectory: true)
        let old = base.appendingPathComponent("Phase Sync", isDirectory: true)   // pre-release name
        if !FileManager.default.fileExists(atPath: u.path), FileManager.default.fileExists(atPath: old.path) {
            try? FileManager.default.moveItem(at: old, to: u)
        }
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }()
    static var itunes: URL { support.appendingPathComponent("iTunes-10.7-x86_64") }
    static func staging(_ key: String) -> URL { support.appendingPathComponent("staging/\(key)", isDirectory: true) }
    static func backups(_ key: String) -> URL { support.appendingPathComponent("backups/\(key)", isDirectory: true) }
    static var helper: URL? {
        if let p = ProcessInfo.processInfo.environment["PHASE_SYNC_HELPER"] { return URL(fileURLWithPath: p) }
        return Bundle.main.url(forResource: "phase_analyze", withExtension: nil)
    }
}

@discardableResult
func run(_ tool: String, _ args: [String]) throws -> String {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: tool)
    p.arguments = args
    let out = Pipe(), err = Pipe()
    p.standardOutput = out; p.standardError = err
    // Wait with a semaphore, not waitUntilExit(): that spins the run loop, which
    // on the main thread lets SwiftUI re-enter mid-update and abort.
    let exited = DispatchSemaphore(value: 0)
    p.terminationHandler = { _ in exited.signal() }
    try p.run()
    let o = out.fileHandleForReading.readDataToEndOfFile()
    let e = err.fileHandleForReading.readDataToEndOfFile()
    exited.wait()
    guard p.terminationStatus == 0 else {
        let msg = String(decoding: e, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        throw EngineError.message("\((tool as NSString).lastPathComponent) failed: \(msg.split(separator: "\n").last ?? "")")
    }
    return String(decoding: o, as: UTF8.self)
}

// MARK: - The user's own iTunes 10.7

enum ITunesSetup {
    /// SHA-256 of the x86_64 slice of iTunes 10.7 (build from Apple's iTunes10.7.dmg).
    static let expectedSHA256 = "2abf0eb8193e9b5f41ef7a40252c154d004884c8b68d16763a53fd47714cb6df"
    static let downloadURL = URL(string: "https://secure-appldnld.apple.com/iTunes10/041-7195.20120912.d3uzQ/iTunes10.7.dmg")!

    static var isReady: Bool { (try? verify(Paths.itunes)) == true }

    static func verify(_ url: URL) throws -> Bool {
        let d = try Data(contentsOf: url, options: .mappedIfSafe)
        return SHA256.hash(data: d).map { String(format: "%02x", $0) }.joined() == expectedSHA256
    }

    /// Accepts iTunes10.7.dmg, the "Install iTunes.pkg" inside it, an iTunes.app, or the iTunes executable.
    /// Copies only the iTunes executable's x86_64 part into Application Support.
    static func install(from src: URL) throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("playlistfixer-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        var exe: URL
        switch src.pathExtension.lowercased() {
        case "dmg":
            let mnt = tmp.appendingPathComponent("mnt")
            try run("/usr/bin/hdiutil", ["attach", "-readonly", "-nobrowse", "-noverify", "-mountpoint", mnt.path, src.path])
            defer { _ = try? run("/usr/bin/hdiutil", ["detach", "-force", mnt.path]) }
            guard let pkg = try fm.contentsOfDirectory(at: mnt, includingPropertiesForKeys: nil)
                .first(where: { $0.pathExtension == "pkg" }) else {
                throw EngineError.message("That disk image doesn't contain an iTunes installer.")
            }
            exe = try extract(pkg: pkg, into: tmp)
        case "pkg":
            exe = try extract(pkg: src, into: tmp)
        case "app":
            exe = src.appendingPathComponent("Contents/MacOS/iTunes")
        default:
            exe = src
        }
        guard fm.fileExists(atPath: exe.path) else { throw EngineError.message("Couldn't find the iTunes program in that file.") }
        let thin = tmp.appendingPathComponent("iTunes-x86_64")
        do { try run("/usr/bin/lipo", [exe.path, "-thin", "x86_64", "-output", thin.path]) }
        catch { try fm.copyItem(at: exe, to: thin) }   // already a thin x86_64 file
        guard try verify(thin) else {
            throw EngineError.message("This isn't iTunes 10.7. This app needs exactly iTunes 10.7 for Mac (iTunes10.7.dmg).")
        }
        try? fm.removeItem(at: Paths.itunes)
        try fm.moveItem(at: thin, to: Paths.itunes)
    }

    private static func extract(pkg: URL, into tmp: URL) throws -> URL {
        let expanded = tmp.appendingPathComponent("pkg")
        try run("/usr/sbin/pkgutil", ["--expand", pkg.path, expanded.path])
        let payload = expanded.appendingPathComponent("iTunesX.pkg/Payload")
        guard FileManager.default.fileExists(atPath: payload.path) else {
            throw EngineError.message("That installer doesn't contain iTunes (iTunesX.pkg is missing).")
        }
        let out = tmp.appendingPathComponent("x")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let member = "./Applications/iTunes.app/Contents/MacOS/iTunes"
        try run("/bin/sh", ["-c", "cd \"$1\" && /usr/bin/gunzip -c \"$2\" | /usr/bin/cpio -id \"$3\"",
                            "sh", out.path, payload.path, member])
        return out.appendingPathComponent(member)
    }
}

enum Rosetta {
    static var needed: Bool {
        var v: Int32 = 0; var n = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &v, &n, nil, 0) == 0 && v == 1
    }
    /// Runs a tiny x86_64 command, so call it off the main thread (it can take
    /// a few seconds the first time while Rosetta translates).
    static var installed: Bool {
        !needed || (try? run("/usr/bin/arch", ["-x86_64", "/usr/bin/true"])) != nil
    }
}

// MARK: - iPods

struct IPod: Identifiable, Hashable {
    let url: URL
    let name: String
    let key: String              // stable id for staging/backups (volume UUID)
    var id: String { url.path }
    var phaseData: URL { url.appendingPathComponent("iPod_Control/GameData_RW/1D000/Phase Data") }
    var hasPhase: Bool { FileManager.default.fileExists(atPath: url.appendingPathComponent("iPod_Control/GameData_RW/1D000").path) }

    static func all() -> [IPod] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeUUIDStringKey]
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        return vols.compactMap { v in
            let t = v.appendingPathComponent("iPod_Control/iTunes")
            guard FileManager.default.fileExists(atPath: t.appendingPathComponent("iTunesDB").path) ||
                  FileManager.default.fileExists(atPath: t.appendingPathComponent("iTunesCDB").path) else { return nil }
            let r = try? v.resourceValues(forKeys: Set(keys))
            return IPod(url: v, name: r?.volumeName ?? v.lastPathComponent, key: r?.volumeUUIDString ?? v.lastPathComponent)
        }
    }
}

// MARK: - Sync

struct SyncPlan {
    struct Song { let track: ITunesDB.Track; let file: URL; var display: String { "\(track.artist) – \(track.title)" } }
    let ipod: IPod
    let playlist: ITunesDB.Playlist
    var keep: [UInt64: PhaseLibrary.Record]     // records that stay
    var todo: [Song]                            // need analysis
    var skipped: [(String, String)]
    var usable: Int
    var oldLibrary: PhaseLibrary?
}

enum Sync {
    static let audioTypes: Set<String> = ["mp3", "m4a", "aac", "m4b", "wav", "aif", "aiff"]
    /// Phase's documented playlist limit (iTunes 7.5 era docs). Not verifiable in code:
    /// the game is encrypted, and iTunes' Phase code has no explicit check.
    static let songCap = 1000

    static func plan(ipod: IPod, db: ITunesDB, playlist: ITunesDB.Playlist, allowOverCap: Bool = false) throws -> SyncPlan {
        let fm = FileManager.default
        let old = try PhaseLibrary.read(ipod.phaseData.appendingPathComponent("Phase Library"))
        let liveIDs = Set(db.tracks.values.map(\.dbid))
        // keep records whose song still exists on the iPod (drops ones orphaned by a re-sync)
        var keep = (old?.records ?? [:]).filter { liveIDs.contains($0.key) }
        var todo: [SyncPlan.Song] = [], skipped: [(String, String)] = [], usable = 0
        for tid in playlist.items {
            guard let t = db.tracks[tid], !t.location.isEmpty else { continue }
            let name = "\(t.artist.isEmpty ? "?" : t.artist) – \(t.title.isEmpty ? "?" : t.title)"
            let file = ipod.url.appendingPathComponent(t.location.split(separator: ":").joined(separator: "/"))
            if !audioTypes.contains(file.pathExtension.lowercased()) { skipped.append((name, "not a music file")); continue }
            if t.ms < 30_000 || t.ms > 30 * 60_000 { skipped.append((name, "shorter than 30 s or longer than 30 min")); continue }
            if !fm.fileExists(atPath: file.path) { skipped.append((name, "file missing on the iPod")); continue }
            usable += 1
            if !allowOverCap && usable > songCap { skipped.append((name, "over Phase's \(songCap)-song limit")); continue }
            let rel = PhaseLibrary.relativePath(dbid: t.dbid)
            let onIPod = ipod.phaseData.appendingPathComponent(rel)
            if let r = keep[t.dbid], let sz = (try? fm.attributesOfItem(atPath: onIPod.path))?[.size] as? Int, sz == Int(r.size) {
                continue                                        // already has data
            }
            keep[t.dbid] = nil
            todo.append(.init(track: t, file: file))
        }
        return SyncPlan(ipod: ipod, playlist: playlist, keep: keep, todo: todo, skipped: skipped,
                        usable: allowOverCap ? usable : min(usable, songCap), oldLibrary: old)
    }

    /// Decode with AudioToolbox, then run the iTunes analyzer helper. Returns the pha size.
    static func analyze(_ song: SyncPlan.Song, to out: URL) throws -> UInt32 {
        guard let helper = Paths.helper else { throw EngineError.message("The app is missing its analyzer helper.") }
        let fm = FileManager.default
        let wav = fm.temporaryDirectory.appendingPathComponent("playlistfixer-\(UUID().uuidString).wav")
        defer { try? fm.removeItem(at: wav) }
        do { try run("/usr/bin/afconvert", ["-f", "WAVE", "-d", "LEF32", song.file.path, wav.path]) }
        catch { throw EngineError.message("can't decode (protected or unsupported file)") }
        try fm.createDirectory(at: out.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = out.appendingPathExtension("part")
        try run(helper.path, [Paths.itunes.path, wav.path, part.path])
        _ = try? fm.removeItem(at: out)
        try fm.moveItem(at: part, to: out)
        return UInt32((try fm.attributesOfItem(atPath: out.path)[.size] as? Int) ?? 0)
    }

    /// Analyze everything in the plan (parallel), then write to the iPod with a Library backup.
    static func execute(_ plan: SyncPlan, progress: @escaping (Int, Int, String) -> Void) async throws -> (written: Int, failed: [(String, String)], backup: URL?) {
        let fm = FileManager.default
        let stage = Paths.staging(plan.ipod.key)
        try? fm.removeItem(at: stage)
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)

        var made: [(SyncPlan.Song, UInt32)] = [], failed: [(String, String)] = []
        let jobs = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
        var done = 0
        try await withThrowingTaskGroup(of: (SyncPlan.Song, Result<UInt32, Error>).self) { group in
            var it = plan.todo.makeIterator()
            func addNext() -> Bool {
                guard let s = it.next() else { return false }
                group.addTask {
                    let out = stage.appendingPathComponent(PhaseLibrary.relativePath(dbid: s.track.dbid))
                    return (s, Result { try analyze(s, to: out) })
                }
                return true
            }
            for _ in 0..<jobs { if !addNext() { break } }
            while let (song, r) = try await group.next() {
                done += 1
                switch r {
                case .success(let size): made.append((song, size))
                case .failure(let e): failed.append((song.display, e.localizedDescription))
                }
                progress(done, plan.todo.count, song.display)
                _ = addNext()
            }
        }

        // build the new Library
        var lib = PhaseLibrary(playlistID: plan.playlist.pid,
                               nextIndex: max(plan.oldLibrary?.nextIndex ?? 0, PhaseLibrary.firstIndex),
                               records: plan.keep)
        for r in lib.records.values { lib.nextIndex = max(lib.nextIndex, r.index + 1) }
        for (song, size) in made {
            lib.records[song.track.dbid] = .init(index: lib.nextIndex, dbid: song.track.dbid,
                                                 folder: PhaseLibrary.folder(for: song.track.dbid), size: size)
            lib.nextIndex += 1
        }

        // write: song files first, Library last (each via a temporary name)
        progress(done, plan.todo.count, "Writing to the iPod…")
        let dataDir = plan.ipod.phaseData
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        var backup: URL? = nil
        let libURL = dataDir.appendingPathComponent("Phase Library")
        if fm.fileExists(atPath: libURL.path) {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let b = Paths.backups(plan.ipod.key).appendingPathComponent(f.string(from: Date()))
            try fm.createDirectory(at: b, withIntermediateDirectories: true)
            try fm.copyItem(at: libURL, to: b.appendingPathComponent("Phase Library"))
            backup = b
        }
        for (song, _) in made {
            let rel = PhaseLibrary.relativePath(dbid: song.track.dbid)
            let dst = dataDir.appendingPathComponent(rel), tmp = dst.appendingPathExtension("part")
            try fm.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: tmp)
            try fm.copyItem(at: stage.appendingPathComponent(rel), to: tmp)
            _ = try? fm.removeItem(at: dst)
            try fm.moveItem(at: tmp, to: dst)
        }
        let tmpLib = libURL.appendingPathExtension("part")
        try lib.serialized().write(to: tmpLib)
        _ = try? fm.removeItem(at: libURL)
        try fm.moveItem(at: tmpLib, to: libURL)
        try? fm.removeItem(at: stage)
        return (made.count, failed, backup)
    }

    /// Delete generated song data only: Phase Data/F### folders and the Phase Library.
    /// Save files (save_1.dtb, default, GameStats_WO) are outside Phase Data and untouched.
    /// The Library is backed up first. Returns how many song files were removed.
    static func clearSongData(_ ipod: IPod) throws -> Int {
        let fm = FileManager.default
        let dir = ipod.phaseData
        guard fm.fileExists(atPath: dir.path) else { return 0 }
        let lib = dir.appendingPathComponent("Phase Library")
        if fm.fileExists(atPath: lib.path) {
            let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"
            let b = Paths.backups(ipod.key).appendingPathComponent(f.string(from: Date()))
            try fm.createDirectory(at: b, withIntermediateDirectories: true)
            try fm.copyItem(at: lib, to: b.appendingPathComponent("Phase Library"))
        }
        var removed = 0
        for name in try fm.contentsOfDirectory(atPath: dir.path) {
            let u = dir.appendingPathComponent(name)
            let isFolder = name.count == 4 && name.hasPrefix("F") && Int(name.dropFirst()) != nil
            if isFolder {
                removed += (try? fm.contentsOfDirectory(atPath: u.path).count) ?? 0
                try fm.removeItem(at: u)
            } else if name == "Phase Library" || name.hasSuffix(".part") {
                try fm.removeItem(at: u)
            }
        }
        return removed
    }

    /// Put back the most recent Library backup for this iPod.
    static func restoreLatestBackup(_ ipod: IPod) throws -> URL {
        let fm = FileManager.default
        let dir = Paths.backups(ipod.key)
        guard let last = (try? fm.contentsOfDirectory(atPath: dir.path))?.sorted().last else {
            throw EngineError.message("No backup for this iPod yet.")
        }
        let src = dir.appendingPathComponent(last).appendingPathComponent("Phase Library")
        let dst = ipod.phaseData.appendingPathComponent("Phase Library"), tmp = dst.appendingPathExtension("part")
        try? fm.removeItem(at: tmp)
        try fm.copyItem(at: src, to: tmp)
        _ = try? fm.removeItem(at: dst)
        try fm.moveItem(at: tmp, to: dst)
        try fm.removeItem(at: dir.appendingPathComponent(last))
        return src
    }
}
