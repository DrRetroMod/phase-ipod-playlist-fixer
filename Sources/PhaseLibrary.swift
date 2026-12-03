import Foundation

/// The "Phase Library" index that iTunes writes into GameData_RW/1D000/Phase Data.
/// Layout (little-endian), as written by iTunes 10.7:
///   mhfd (0x74): 1,1,1, total size, 0, next index, 1, playlist persistent ID
///   mhsd (0x64): total size, 0, 1
///   mhlr (0x5c): record count
///   mhrd (0x4c) each: index, track dbid (u64), folder number, pha size
struct PhaseLibrary {
    struct Record { var index: UInt32; let dbid: UInt64; let folder: UInt32; var size: UInt32 }
    var playlistID: UInt64
    var nextIndex: UInt32
    var records: [UInt64: Record]

    static let firstIndex: UInt32 = 100

    enum Failure: LocalizedError {
        case corrupt
        var errorDescription: String? { "The iPod's Phase Library file is damaged or unrecognised." }
    }

    static func read(_ url: URL) throws -> PhaseLibrary? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        let b = [UInt8](d)
        guard b.count >= 0x74, tag(b, 0) == "mhfd" else { throw Failure.corrupt }
        var lib = PhaseLibrary(playlistID: le64(b, 0x24), nextIndex: le32(b, 0x1c), records: [:])
        var o = Int(le32(b, 4))
        guard tag(b, o) == "mhsd" else { throw Failure.corrupt }
        o += Int(le32(b, o + 4))
        guard tag(b, o) == "mhlr" else { throw Failure.corrupt }
        let n = Int(le32(b, o + 8)); o += Int(le32(b, o + 4))
        for _ in 0..<n {
            guard o + 0x24 <= b.count, tag(b, o) == "mhrd", le32(b, o + 8) > 0 else { throw Failure.corrupt }
            let r = Record(index: le32(b, o + 16), dbid: le64(b, o + 20), folder: le32(b, o + 28), size: le32(b, o + 32))
            lib.records[r.dbid] = r
            o += Int(le32(b, o + 8))
        }
        return lib
    }

    func serialized() -> Data {
        var body = Data()
        for r in records.values.sorted(by: { $0.index < $1.index }) {
            body.append(contentsOf: Array("mhrd".utf8))
            put32(&body, 0x4c); put32(&body, 0x4c); put32(&body, 0)
            put32(&body, r.index); put64(&body, r.dbid); put32(&body, r.folder); put32(&body, r.size)
            body.append(Data(count: 0x4c - 0x24))
        }
        var mhlr = Data("mhlr".utf8); put32(&mhlr, 0x5c); put32(&mhlr, UInt32(records.count))
        mhlr.append(Data(count: 0x5c - 12))
        let mhsdLen = UInt32(0x64 + mhlr.count + body.count)
        var mhsd = Data("mhsd".utf8)
        for v: UInt32 in [0x64, mhsdLen, 0, 1] { put32(&mhsd, v) }
        mhsd.append(Data(count: 0x64 - 20))
        var mhfd = Data("mhfd".utf8)
        for v: UInt32 in [0x74, 1, 1, 1, 0x74 + mhsdLen, 0, nextIndex, 1] { put32(&mhfd, v) }
        put64(&mhfd, playlistID)
        mhfd.append(Data(count: 0x74 - 0x2c))
        return mhfd + mhsd + mhlr + body
    }

    /// iTunes' rule for which F### folder a song's file lives in.
    static func folder(for dbid: UInt64) -> UInt32 { UInt32(dbid % 100) + 1 }
    static func relativePath(dbid: UInt64) -> String {
        String(format: "F%03u/%016llX", folder(for: dbid), dbid)
    }
}
