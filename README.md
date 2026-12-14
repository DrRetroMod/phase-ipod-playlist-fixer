<h1><img src="Resources/AppIcon.png" width="56" height="56" align="absmiddle" alt=""> PhaseSync</h1>

**Phase (iPod Game) Playlist Fixer**

PhaseSync is an unofficial Mac app that lets you play your own music in **Phase**, the 2007 iPod click-wheel rhythm game by Harmonix, without old iTunes.

Phase needs per-song "playback information". Only iTunes 10.x and older made it, during sync. Finder and the Music app don't, so songs show up in Phase as "needs encoding" and never play. This app makes that data on a modern Mac, for any playlist.

<p align="center">
  <img src="docs/images/phase-title.jpg" width="45%" alt="Phase title screen with the slogan Your Music Is the Game">
  <img src="docs/images/phase-gameplay.jpg" width="45%" alt="Phase gameplay with notes approaching three targets and a 5× multiplier">
</p>

**[Download the latest release](../../releases/latest)**

- **macOS 13 or later** — Apple silicon and Intel Macs
- **OS X 10.10 through macOS 12** — older Intel Macs

The app checks for iPods at startup and refreshes automatically when an iPod mounts or disconnects. You can still refresh manually after syncing.

## What you need

- A Mac running macOS 13 or later (there is a separate version for Intel Macs with OS X 10.10 to macOS 12). Apple silicon Macs need [Rosetta](https://support.apple.com/en-us/102527).
- An iPod with Phase installed, launched at least once.
- **Your own copy of iTunes 10.7 for Mac** (`iTunes10.7.dmg`). It's still on Apple's servers: [iTunes10.7.dmg](https://secure-appldnld.apple.com/iTunes10/041-7195.20120912.d3uzQ/iTunes10.7.dmg). You don't install it. The app only reads the analyzer out of it.

## Compatibility

| Setup | Status |
|---|---|
| Mac-formatted iPod (HFS+), synced with Finder on a modern Mac | **Tested**, works |
| Windows-formatted iPod (FAT32), used on a Mac | **Untested**, but should work: the iTunesDB, track and playlist IDs, and Phase data are the same on both formats, and macOS reads and writes FAT32 natively |
| OS X 10.10 to macOS 12, Intel Macs | Separate download for older Intel Macs, tested by a community member |
| Windows PC | Not supported (Mac app only) |

If you try a Windows-formatted iPod, please open an issue and say whether it worked.

## How to use

1. Sync your music to the iPod with Finder as usual, including a playlist for Phase (any name, up to 1000 songs).
2. Open the app and click **Choose…** to select `iTunes10.7.dmg`. You only do this once.
3. Let Finder finish syncing. Then pick your iPod and the playlist, and click **Sync Phase songs**.
4. Click **Eject**, then play.

After later syncs, run it again. Only new songs get analyzed, at about 2 seconds per song.

The **⋯** menu has:
- **Clear Phase song data…**: deletes the generated song files and the Phase Library. Your saves and scores are kept.
- **Restore previous Phase Library**: every sync that changes the Library backs up the old one first.
- **Allow more than 1000 songs (untested)**: see below.

**Song limit:** Phase is documented (2007, iTunes 7.5) to support up to **1000 songs**, so only the first 1000 songs of a playlist are used. The limit can't be checked in code: the game is encrypted, and iTunes' Phase code has no explicit check. For the curious, **⋯ ▸ Allow more than 1000 songs (untested)** lifts the cap. Nobody knows yet whether Phase ignores the extra songs, slows down or crashes. If you try it, please report back.

Formats tested in Phase: MP3, AAC (M4A), Apple Lossless (16-bit), WAV and AIFF. Songs must be 30 s – 30 min long. DRM-protected songs can't be decoded and are skipped.

## How it works

Old iTunes analyzes each song in the Phase playlist and writes:

- `iPod_Control/GameData_RW/1D000/Phase Data/F###/<track id>`: one file per song. The file is an encrypted note chart (`pha` v2): an AES-128 key wrapped with a fixed RSA-512 public key, then the AES-encrypted notes.
- `Phase Data/Phase Library`: an index that names the playlist (by its persistent ID) and lists the songs that have data.

The playlist itself is ordinary. iTunes' "special attribute" is really this data.

The app:

1. Pulls the `iTunes` executable out of your iTunes 10.7 installer and checks its SHA-256. Nothing is decrypted; Apple's installer isn't encrypted.
2. Decodes each song with macOS's own AudioToolbox to 16-bit mono, which is what iTunes analyzed.
3. Runs iTunes' own Phase analyzer on it, in a small x86_64 helper (`helper/phase_analyze.c`). The helper loads the analyzer code from your iTunes copy and calls it. Compared with files old iTunes made for three songs, one came out byte-identical and two had the same size but different contents, probably because today's MP3 decoder differs slightly. Songs made this way play in Phase.
4. Writes the song files and a new Phase Library to the iPod, using iTunes' folder and numbering rules. The old Library is backed up in `~/Library/Application Support/Phase Playlist Fixer/backups`.

It reads the playlist and track IDs fresh from the iPod every time, so it keeps working when IDs change (a new computer or library). The data files aren't tied to a particular iPod.

## Building

```
./build.sh          # → build/PhaseSync.app (ad-hoc signed)
```

Needs the Xcode command-line tools. The app is universal. The icon is original artwork drawn by `tools/make_icon.swift`. The helper is x86_64 only, because it runs iTunes code.

## Download

Get the zip from [Releases](../../releases), unzip it, and move the app to Applications.

The app isn't notarized by Apple, so macOS blocks it the first time. To open it anyway:
- **macOS 15 or later:** open it once, close the warning, then go to **System Settings ▸ Privacy & Security** and click **Open Anyway**.
- **macOS 13–14:** right-click the app and choose **Open**.

For Intel Macs with OS X 10.10 or later: `legacy/build.sh`.

Tests: `tests/run.sh`. They use a made-up iPod in a temporary folder, so no real one is needed.

## Legal

This project contains **no Apple code or data**. Each user supplies their own copy of iTunes, downloaded from Apple, and the app uses only the analyzer from it, locally, to make files for the user's own iPod. The tool writes data in the format the game expects and doesn't decrypt or bypass anything.

Phase is a trademark of Harmonix, and iPod and iTunes are trademarks of Apple. This project isn't affiliated with or endorsed by either. Use at your own risk, and keep a backup of your iPod.

## License

MIT, see [LICENSE](LICENSE).
