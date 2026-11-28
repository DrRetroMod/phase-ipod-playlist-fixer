import Compression
import Foundation

/// Minimal little-endian reader over the iPod's iTunesDB (or iTunesCDB).
struct ITunesDB {
    struct Track { let id: UInt32; let dbid: UInt64; let ms: UInt32
                   var title = "", artist = "", location = "" }
    struct Playlist: Identifiable, Hashable {
        let pid: UInt64; let name: String; let items: [UInt32]; let isLibrary: Bool
        var id: UInt64 { pid }
    }

    var tracks: [UInt32: Track] = [:]
    var playlists: [Playlist] = []

    enum Failure: LocalizedError {
        case missing, notDB, decompress
        var errorDescription: String? {
            switch self {
            case .missing: return "No iTunesDB found on this iPod. Sync it once with Finder or Music."
            case .notDB: return "The iPod's database isn't in a format this app understands."
            case .decompress: return "Couldn't decompress the iPod's iTunesCDB."
            }
        }
    }

    /// Prefer iTunesCDB (compressed, nano 5G and later) when present.
    static func load(ipod: URL) throws -> ITunesDB {
        let dir = ipod.appendingPathComponent("iPod_Control/iTunes")
        let cdb = dir.appendingPathComponent("iTunesCDB"), db = dir.appendingPathComponent("iTunesDB")
        if let d = try? Data(contentsOf: cdb), d.count > 0 { return try ITunesDB(data: decompressCDB(d)) }
        guard let d = try? Data(contentsOf: db) else { throw Failure.missing }
        return try ITunesDB(data: d)
    }

    /// iTunesCDB = uncompressed mhbd header followed by a zlib stream.
    static func decompressCDB(_ d: Data) throws -> Data {
        let b = [UInt8](d)
        guard b.count > 8, b[0..<4] == [0x6d, 0x68, 0x62, 0x64] else { throw Failure.notDB }
        let hl = Int(le32(b, 4))
        var body = Array(b[hl...])
        if body.count > 2, body[0] == 0x78 { body.removeFirst(2) } // zlib header
        var out = Data(b[0..<hl])
        let dst = UnsafeMutablePointer<UInt8>.allocate(capacity: 1 << 20)
        defer { dst.deallocate() }
        let s = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { s.deallocate() }
        guard compression_stream_init(s, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK
        else { throw Failure.decompress }
        defer { compression_stream_destroy(s) }
        try body.withUnsafeBufferPointer { src in
            s.pointee.src_ptr = src.baseAddress!; s.pointee.src_size = src.count
            while true {
                s.pointee.dst_ptr = dst; s.pointee.dst_size = 1 << 20
                let st = compression_stream_process(s, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                out.append(dst, count: (1 << 20) - s.pointee.dst_size)
                if st == COMPRESSION_STATUS_END { break }
                if st != COMPRESSION_STATUS_OK { throw Failure.decompress }
            }
        }
        return out
    }

    init(data: Data) throws {
        let b = [UInt8](data)
        guard b.count > 8, b[0..<4] == [0x6d, 0x68, 0x62, 0x64] else { throw Failure.notDB }
        var seen = Set<UInt64>()
        var o = Int(le32(b, 4))
        while o + 16 <= b.count, tag(b, o) == "mhsd" {
            let shl = Int(le32(b, o + 4)), stot = Int(le32(b, o + 8)), typ = le32(b, o + 12)
            var p = o + shl
            if typ == 1, tag(b, p) == "mhlt" {
                let n = Int(le32(b, p + 8)); p += Int(le32(b, p + 4))
                for _ in 0..<n where p + 0x78 <= b.count {
                    let hl = Int(le32(b, p + 4)), tot = Int(le32(b, p + 8)), nm = Int(le32(b, p + 12))
                    var t = Track(id: le32(b, p + 16), dbid: le64(b, p + 0x70), ms: le32(b, p + 40))
                    for (mt, s) in ITunesDB.strings(b, p, hl, nm) {
                        switch mt { case 1: t.title = s; case 2: t.location = s; case 4: t.artist = s; default: break }
                    }
                    tracks[t.id] = t
                    p += tot
                }
            } else if typ == 2 || typ == 3, tag(b, p) == "mhlp" {
                let n = Int(le32(b, p + 8)); p += Int(le32(b, p + 4))
                for _ in 0..<n where p + 0x30 <= b.count {
                    let hl = Int(le32(b, p + 4)), tot = Int(le32(b, p + 8)), nm = Int(le32(b, p + 12))
                    let pid = le64(b, p + 28)
                    let titled = ITunesDB.strings(b, p, hl, nm).first(where: { $0.0 == 1 })
                    let name: String = titled?.1 ?? ""
                    var items: [UInt32] = [], q = p
                    let end = min(p + tot, b.count)
                    while let r = find(b, "mhip", from: q, to: end) { items.append(le32(b, r + 24)); q = r + 4 }
                    if !seen.contains(pid) {        // type 2 comes first and is preferred
                        seen.insert(pid)
                        playlists.append(Playlist(pid: pid, name: name, items: items, isLibrary: b[p + 20] == 1))
                    }
                    p += tot
                }
            }
            o += stot
        }
    }

    private static func strings(_ b: [UInt8], _ p: Int, _ hl: Int, _ count: Int) -> [(UInt32, String)] {
        var out: [(UInt32, String)] = [], q = p + hl
        for _ in 0..<count where q + 40 <= b.count && tag(b, q) == "mhod" {
            let t = le32(b, q + 12), total = Int(le32(b, q + 8))
            if t < 50 {
                let n = Int(le32(b, q + 28)), start = q + 40, end = min(start + n, b.count)
                let raw = Array(b[start..<end])
                if le32(b, q + 32) == 2 { out.append((t, String(decoding: raw, as: UTF8.self))) }
                else {
                    let u = stride(from: 0, to: raw.count - 1, by: 2).map { UInt16(raw[$0]) | UInt16(raw[$0 + 1]) << 8 }
                    out.append((t, String(decoding: u, as: UTF16.self)))
                }
            }
            q += max(total, 1)
        }
        return out
    }
}

// MARK: byte helpers
@inline(__always) func le32(_ b: [UInt8], _ o: Int) -> UInt32 {
    UInt32(b[o]) | UInt32(b[o + 1]) << 8 | UInt32(b[o + 2]) << 16 | UInt32(b[o + 3]) << 24
}
@inline(__always) func le64(_ b: [UInt8], _ o: Int) -> UInt64 { UInt64(le32(b, o)) | UInt64(le32(b, o + 4)) << 32 }
@inline(__always) func tag(_ b: [UInt8], _ o: Int) -> String {
    o + 4 <= b.count ? String(decoding: b[o..<o + 4], as: UTF8.self) : ""
}
func find(_ b: [UInt8], _ t: String, from: Int, to: Int) -> Int? {
    let k = Array(t.utf8)
    var i = from
    while i + 4 <= to {
        if b[i] == k[0] && b[i + 1] == k[1] && b[i + 2] == k[2] && b[i + 3] == k[3] { return i }
        i += 1
    }
    return nil
}
func put32(_ d: inout Data, _ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
func put64(_ d: inout Data, _ v: UInt64) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
