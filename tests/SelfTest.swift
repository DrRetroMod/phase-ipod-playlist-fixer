// Tests against a made-up iPod in a temporary folder. Needs no real iPod and never touches one.
// Run with tests/run.sh. Analysis tests are skipped until iTunes 10.7 has been chosen in the app.
import Compression
import Foundation

func le(_ v: Int) -> Data { var d = Data(); put32(&d, UInt32(v)); return d }
func join(_ parts: [Data]) -> Data { parts.reduce(into: Data()) { $0.append($1) } }
func ints(_ v: [Int]) -> Data { join(v.map(le)) }
func pad(_ d: Data, _ n: Int) -> Data { d + Data(count: n - d.count) }
func mhod(_ type: Int, _ s: String) -> Data {
    let t = s.data(using: .utf16LittleEndian)!
    return join([Data("mhod".utf8), ints([24, 40 + t.count, type, 0, 0, 1, t.count, 1, 0]), t])
}
func section(_ type: Int, _ body: Data) -> Data { pad(Data("mhsd".utf8) + le(96) + le(96 + body.count) + le(type), 96) + body }

struct FakeTrack { let id: Int; let dbid: UInt64; let ms: Int; let file: String; let title: String }
struct FakeList { let pid: UInt64; let name: String; let items: [Int]; var library = false }

func database(_ tracks: [FakeTrack], _ lists: [FakeList]) -> Data {
    var mhlt = pad(Data("mhlt".utf8) + le(92) + le(tracks.count), 92)
    for t in tracks {
        let strings = mhod(1, t.title) + mhod(2, ":iPod_Control:Music:F00:\(t.file)") + mhod(4, "Tester")
        var h = pad(Data("mhit".utf8) + le(0x180) + le(0x180 + strings.count) + le(3) + le(t.id), 40) + le(t.ms)
        h = pad(h, 0x70); put64(&h, t.dbid)
        mhlt += pad(h, 0x180) + strings
    }
    func lp(_ extra: [Int]) -> Data {
        var d = pad(Data("mhlp".utf8) + le(92) + le(lists.count), 92)
        for l in lists {
            var items = Data()
            for i in l.items + extra { items += pad(pad(Data("mhip".utf8) + le(76) + le(76), 24) + le(i), 76) }
            let name = mhod(1, l.name)
            var h = join([Data("mhyp".utf8), ints([184, 184 + name.count + items.count, 1, l.items.count, l.library ? 1 : 0, 0])])
            put64(&h, l.pid)
            d += pad(h, 184) + name + items
        }
        return d
    }
    // same order as a real iPod: tracks, podcast-style lists (3), plain lists (2)
    let body = section(1, mhlt) + section(3, lp([0])) + section(2, lp([]))
    return join([pad(join([Data("mhbd".utf8), ints([244, 244 + body.count, 1, 0x75, 3])]), 244), body])
}

/// 35 s of clicks and tones, or silence, as a 16-bit mono WAV.
func wav(silent: Bool = false) -> Data {
    let rate = 44100, n = rate * 35
    var pcm = Data(capacity: n * 2)
    for i in 0..<n {
        let beat = i % (rate / 2), env = max(0, 1 - Double(beat) / 4000)
        let v = silent ? 0 : Int16(env * 20000 * sin(Double(i) * Double(220 + 110 * (i / (rate * 2) % 4)) * 2 * .pi / Double(rate)))
        withUnsafeBytes(of: v.littleEndian) { pcm.append(contentsOf: $0) }
    }
    func le16(_ v: Int) -> Data { Data([UInt8(v & 255), UInt8(v >> 8)]) }
    return join([Data("RIFF".utf8), le(36 + pcm.count), Data("WAVEfmt ".utf8), le(16), le16(1), le16(1), le(rate), le(rate * 2),
                 le16(2), le16(16), Data("data".utf8), le(pcm.count), pcm])
}

@main struct SelfTest {
    static func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { exit(1) } }
    static func fails(_ what: String, _ f: () async throws -> Void) async {
        do { try await f(); check(false, what) } catch { check(true, "\(what): \(error.localizedDescription)") }
    }

    static func main() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        let fm = FileManager.default, root = fm.temporaryDirectory.appendingPathComponent("fake-ipod-\(UUID().uuidString)")
        let ipod = IPod(url: root, name: "fake", key: "selftest-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root); try? fm.removeItem(at: Paths.backups(ipod.key)) }
        let music = root.appendingPathComponent("iPod_Control/Music/F00"), dbURL = root.appendingPathComponent("iPod_Control/iTunes/iTunesDB")
        for d in [music, dbURL.deletingLastPathComponent(), ipod.phaseData] { try fm.createDirectory(at: d, withIntermediateDirectories: true) }
        for f in ["A.wav", "B.wav"] { try wav().write(to: music.appendingPathComponent(f)) }
        try wav(silent: true).write(to: music.appendingPathComponent("S.wav"))
        let tracks = [FakeTrack(id: 1, dbid: 0xAAAA000000000001, ms: 35000, file: "A.wav", title: "Café ♪"),
                      FakeTrack(id: 2, dbid: 0xBBBB000000000002, ms: 35000, file: "B.wav", title: "Two"),
                      FakeTrack(id: 3, dbid: 0xCCCC000000000003, ms: 35000, file: "S.wav", title: "Silence"),
                      FakeTrack(id: 4, dbid: 0xDDDD000000000004, ms: 9000, file: "A.wav", title: "Too short"),
                      FakeTrack(id: 5, dbid: 0xEEEE000000000005, ms: 35000, file: "gone.mp3", title: "Missing")]
        let all = FakeList(pid: 1, name: "Library", items: [1, 2, 3, 4, 5], library: true)
        let mix = FakeList(pid: 0x1111, name: "Mix", items: [1, 2, 1, 3, 4, 5]), solo = FakeList(pid: 0x2222, name: "Phase Music", items: [2])
        let bytes = database(tracks, [all, mix, solo])
        try bytes.write(to: dbURL)

        // taking the Intel part out of a universal program, without Apple's developer tools
        func be(_ v: Int) -> Data { withUnsafeBytes(of: UInt32(v).bigEndian) { Data($0) } }
        let fat = join([be(0xcafebabe), be(2), be(7), be(3), be(48), be(3), be(0), be(0x01000007), be(3), be(51), be(4), be(0), Data("i38".utf8), Data("x64!".utf8)])
        check(ITunesSetup.intelPart(of: fat) == Data("x64!".utf8) && ITunesSetup.intelPart(of: Data("plain file".utf8)) == Data("plain file".utf8), "Intel part extracted")

        // database
        let db = try ITunesDB.load(ipod: root)
        check(db.tracks.count == 5 && db.tracks[1]?.title == "Café ♪" && db.tracks[2]?.dbid == 0xBBBB000000000002, "tracks read")
        check(db.playlists.map(\.pid) == [1, 0x1111, 0x2222] && db.playlists[1].items == [1, 2, 1, 3, 4, 5].map(UInt32.init), "playlists read, plain list preferred")
        var wrong = 0
        for cut in stride(from: 0, to: bytes.count, by: 7) where (try? ITunesDB(data: bytes.prefix(cut))) != nil { wrong += 1 }
        check(wrong == 0, "every half-written database is refused (\(bytes.count / 7) lengths)")
        var rng = SystemRandomNumberGenerator()
        for _ in 0..<3000 {
            var b = bytes
            for _ in 0..<8 { b[Int.random(in: 0..<b.count, using: &rng)] = UInt8.random(in: 0...255, using: &rng) }
            _ = try? ITunesDB(data: b)
        }
        check(true, "3000 corrupted databases: no crash or hang")
        let tail = [UInt8](bytes.dropFirst(244)); var z = [UInt8](repeating: 0, count: tail.count + 1000)
        let zn = compression_encode_buffer(&z, z.count, tail, tail.count, nil, COMPRESSION_ZLIB)
        let cdb = bytes.prefix(244) + Data([0x78, 0x9c]) + Data(z[0..<zn]) + Data(count: 4)
        check(try ITunesDB(data: ITunesDB.decompressCDB(Data(cdb))).tracks.count == 5, "compressed database (iTunesCDB layout)")

        // choosing a playlist
        let lists = db.playlists.filter { !$0.isLibrary }
        check(Sync.preferredPlaylist(lists, chosen: nil, inUse: 0x1111) == 0x1111, "preselects the playlist Phase uses")
        check(Sync.preferredPlaylist(lists, chosen: 9, inUse: 8) == 0x2222, "otherwise Phase Music")

        // planning
        let plan = try Sync.plan(ipod: ipod, db: db, playlist: lists[0])
        check(plan.todo.count == 3 && plan.skipped.count == 2, "repeated song planned once; short and missing songs skipped")
        guard ITunesSetup.isReady, Paths.helper != nil, Rosetta.installed else { print("SKIP analysis (choose iTunes 10.7 in the app first)"); return }

        // a real sync, onto the made-up iPod
        let lib = ipod.phaseData.appendingPathComponent("Phase Library")
        let r = try await Sync.execute(plan) { _, _, _ in }
        check(r.written == 2 && r.failed.count == 1, "two songs analyzed; silent one reported: \(r.failed.first?.1 ?? "")")
        let l = try PhaseLibrary.read(lib)!
        check(l.playlistID == 0x1111 && l.records.count == 2 && l.nextIndex == 102, "Phase Library written")
        for rec in l.records.values {
            let f = try Data(contentsOf: ipod.phaseData.appendingPathComponent(PhaseLibrary.relativePath(dbid: rec.dbid)))
            check(f.count == Int(rec.size) && f.prefix(4) == Data([0x70, 0x68, 0x61, 2]), "song file valid (\(f.count) bytes)")
        }
        check(try l.serialized() == Data(contentsOf: lib), "Library round trip")

        // switching, repeating, restoring
        let soloPlan = try Sync.plan(ipod: ipod, db: db, playlist: lists[1])
        check(soloPlan.todo.isEmpty, "known song isn't analyzed again")
        let s1 = try await Sync.execute(soloPlan) { _, _, _ in }
        check(try s1.backup != nil && PhaseLibrary.read(lib)!.playlistID == 0x2222, "switching playlists backs up first")
        let s2 = try await Sync.execute(try Sync.plan(ipod: ipod, db: db, playlist: lists[1])) { _, _, _ in }
        check(s2.backup == nil, "repeating a sync writes nothing")
        _ = try Sync.restoreLatestBackup(ipod)
        check(try PhaseLibrary.read(lib)!.playlistID == 0x1111, "restore puts the previous Library back")

        // Finder changes the iPod between planning and writing
        let before = try Data(contentsOf: lib)
        try database(tracks, [all, mix]).write(to: dbURL)
        await fails("deleted playlist refused") { _ = try await Sync.execute(soloPlan) { _, _, _ in } }
        try bytes.prefix(bytes.count / 2).write(to: dbURL)
        await fails("half-written database refused") { _ = try await Sync.execute(soloPlan) { _, _, _ in } }
        check(try Data(contentsOf: lib) == before, "Library untouched both times")

        // songs gone from the iPod, and clearing
        try database(Array(tracks[1...]), [all, FakeList(pid: 0x2222, name: "Phase Music", items: [2])]).write(to: dbURL)
        let db2 = try ITunesDB.load(ipod: root)
        check(try Sync.plan(ipod: ipod, db: db2, playlist: db2.playlists[1]).keep.count == 1, "records of removed songs dropped")
        let save = ipod.phaseData.deletingLastPathComponent().appendingPathComponent("save_1.dtb")
        try Data("save".utf8).write(to: save)
        check(try Sync.clearSongData(ipod) == 2 && !fm.fileExists(atPath: lib.path) && fm.fileExists(atPath: save.path), "clearing removes song data, keeps saves")
        let parts = fm.enumerator(atPath: root.path)!.compactMap { $0 as? String }.filter { $0.hasSuffix(".part") }
        check(parts.isEmpty, "no temporary files left behind")
        print("all tests passed")
    }
}
