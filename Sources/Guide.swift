import SwiftUI

/// First-run checklist. Each step shows a live status; optional steps say so.
struct GuideView: View {
    @ObservedObject var m: Model
    @Environment(\.dismiss) private var dismiss

    enum State { case done, todo, optional }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Getting started").font(.headline)
            Text("Phase needs song data that only old iTunes made. This app makes it for you. A few things first:")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)

            step(1, "Install Phase on your iPod and open it once",
                 "Opening it creates the game's data folder on the iPod.",
                 m.ipod?.hasPhase == true ? .done : .todo,
                 note: m.ipod == nil ? "No iPod found. Connect it (in Finder, tick “Manually manage” or “Enable disk use” if it doesn't show up)." : nil)

            step(2, "Optional: make a “Phase Music” playlist",
                 "In the Music app choose File ▸ New ▸ Playlist, name it Phase Music, and add songs (30 s – 30 min each; MP3, AAC, Apple Lossless, WAV or AIFF). Any other playlist works too: you choose it in the app.\nLimit: Phase supports up to 1000 songs, so only the first 1000 are used. Going past that is possible from the ⋯ menu, but untested.",
                 m.playlists.contains { $0.name.caseInsensitiveCompare("Phase Music") == .orderedSame } ? .done : .optional)

            step(3, "Sync the iPod with Finder",
                 "Select the iPod in Finder's sidebar and sync as usual, so your songs and playlist are on it.",
                 m.playlists.isEmpty ? .todo : .done)

            step(4, "Get iTunes 10.7 (one time)",
                 "The app uses the song analyzer inside Apple's iTunes 10.7 installer. You don't install iTunes: just download the file and choose it here.",
                 m.itunesReady ? .done : .todo) {
                HStack {
                    Link("Download iTunes10.7.dmg", destination: ITunesSetup.downloadURL)
                    Button(m.itunesReady ? "Change…" : "Choose…") { m.chooseITunes() }.disabled(m.busy)
                }.font(.caption)
            }

            if Rosetta.needed {
                step(5, "Install Rosetta",
                     "Apple silicon Macs need Rosetta to run the analyzer. In Terminal run: softwareupdate --install-rosetta",
                     m.rosettaOK ? .done : .todo)
            }

            step(Rosetta.needed ? 6 : 5, "Click “Sync Phase songs”, then Eject",
                 "Pick the playlist and sync. Run it again whenever you add songs: only new ones get analyzed.",
                 .todo)

            HStack {
                Button("Check again") { m.refresh(); m.checkRosetta() }
                Spacer()
                Button("Done") { m.guideSeen(); dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16)
        .frame(width: 380)
    }

    @ViewBuilder
    private func step(_ n: Int, _ title: String, _ detail: String, _ state: State,
                      note: String? = nil, @ViewBuilder extra: () -> some View = { EmptyView() }) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Group {
                switch state {
                case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                case .todo: Image(systemName: "\(n).circle").foregroundStyle(.secondary)
                case .optional: Image(systemName: "\(n).circle").foregroundStyle(.tertiary)
                }
            }
            .font(.title3)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(title).font(.callout.weight(.semibold))
                    if state == .optional {
                        Text("optional").font(.caption2).padding(.horizontal, 5).padding(.vertical, 1)
                            .background(.quaternary, in: Capsule())
                    }
                }
                Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let note { Text(note).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                extra()
            }
        }
    }
}
