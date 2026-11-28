// Logic tests (no UI, never writes to the iPod). Usage: selftest <ipod> <iTunes10.7.dmg> <library-sample>
import Foundation
setvbuf(stdout, nil, _IONBF, 0)
let a = CommandLine.arguments
func check(_ ok: Bool, _ what: String) { print(ok ? "PASS" : "FAIL", what); if !ok { exit(1) } }

// 1. Library round trip
let sample = URL(fileURLWithPath: a[3])
let lib = try PhaseLibrary.read(sample)!
check(lib.serialized() == (try Data(contentsOf: sample)), "Phase Library round-trip is byte-identical (\(lib.records.count) records)")

// 2. iTunes extraction from the DMG
try ITunesSetup.install(from: URL(fileURLWithPath: a[2]))
check(ITunesSetup.isReady, "iTunes 10.7 extracted from DMG and verified")
let bad = FileManager.default.temporaryDirectory.appendingPathComponent("notitunes")
try Data("hello".utf8).write(to: bad)
check((try? ITunesSetup.install(from: bad)) == nil && ITunesSetup.isReady, "wrong file rejected, existing install kept")

// 3. iPod database
let found = IPod.all(); print("     found:", found.map { $0.url.path }); let ipod = found.first { $0.url.standardizedFileURL.path == URL(fileURLWithPath: a[1]).standardizedFileURL.path }!
let db = try ITunesDB.load(ipod: ipod.url)
print("     \(db.tracks.count) tracks, \(db.playlists.count) playlists")
check(db.tracks.count > 0 && db.playlists.contains { $0.isLibrary }, "iTunesDB parsed")

// 4. Plan for Phase Music: everything already has data
let pm = db.playlists.first { $0.name == "Phase Music" }!
let plan = try Sync.plan(ipod: ipod, db: db, playlist: pm)
print("     Phase Music: usable \(plan.usable), todo \(plan.todo.count), keep \(plan.keep.count), skipped \(plan.skipped.count)")
check(plan.todo.isEmpty && plan.usable == pm.items.count, "Phase Music needs no analysis")

// 5. Analyze one already-analyzed song into a temp folder; AES part must equal the iPod's file
let tid = pm.items[0], t = db.tracks[tid]!
let song = SyncPlan.Song(track: t, file: ipod.url.appendingPathComponent(t.location.split(separator: ":").joined(separator: "/")))
let out = FileManager.default.temporaryDirectory.appendingPathComponent("selftest.pha")
let size = try Sync.analyze(song, to: out)
let mine = try Data(contentsOf: out), theirs = try Data(contentsOf: ipod.phaseData.appendingPathComponent(PhaseLibrary.relativePath(dbid: t.dbid)))
check(Int(size) == theirs.count && mine.dropFirst(74) == theirs.dropFirst(74), "re-analysis of “\(t.title)” matches the iPod's file")

// 6. Plan for another playlist with orphan pruning
let rm = db.playlists.first { $0.name == "Reggae Music" }!
let p2 = try Sync.plan(ipod: ipod, db: db, playlist: rm)
let live = Set(db.tracks.values.map(\.dbid))
check(p2.keep.keys.allSatisfy { live.contains($0) }, "records for songs no longer on the iPod are dropped (\(p2.keep.count) kept, todo \(p2.todo.count))")
// 7. 1000-song cap, and the untested override
let big = db.playlists.first { $0.isLibrary }!
let capped = try Sync.plan(ipod: ipod, db: db, playlist: big)
let over = capped.skipped.filter { $0.1.hasPrefix("over Phase") }.count
check(capped.usable == Sync.songCap && over > 0 && capped.todo.count <= Sync.songCap, "cap: \(big.items.count)-song playlist uses \(capped.usable), \(over) over the limit")
let uncapped = try Sync.plan(ipod: ipod, db: db, playlist: big, allowOverCap: true)
check(uncapped.usable > Sync.songCap && !uncapped.skipped.contains { $0.1.hasPrefix("over Phase") }, "override: \(uncapped.usable) songs allowed")
print("all tests passed")
