import Compression
import Foundation

extension PDFNode {
    /// A name without its slash, with `#xx` decoded.
    var name: String? {
        guard let t = text, t.hasPrefix("/") else { return nil }
        return Self.decodedName(t)
    }

    var number: Double? {
        guard let t = text, let c = t.utf8.first, (0x30...0x39).contains(c) || c == 0x2B || c == 0x2D || c == 0x2E else { return nil }
        return Double(t) ?? Double(t.hasSuffix(".") ? t + "0" : t)
    }

    static func decodedName(_ raw: String) -> String {
        guard raw.contains("#") else { return String(raw.dropFirst()) }
        let u = Array(raw.unicodeScalars.dropFirst())
        var out = String.UnicodeScalarView()
        var i = 0
        while i < u.count {
            if u[i] == "#", i + 2 < u.count, let h = Character(u[i + 1]).hexDigitValue, let l = Character(u[i + 2]).hexDigitValue {
                out.append(Unicode.Scalar(UInt8(h * 16 + l)))
                i += 3
            } else { out.append(u[i]); i += 1 }
        }
        return String(out)
    }

    /// Dictionary entries, or none.
    var entries: [(String, PDFNode)] { if case .dict(let d) = self { d } else { [] } }
    var items: [PDFNode]? { if case .array(let a) = self { a } else { nil } }
    /// The entry whose name reads as `name` (without a slash).
    func entry(named name: String) -> PDFNode? { entries.last { $0.0 == "/" + name || ($0.0.contains("#") && Self.decodedName($0.0) == name) }?.1 }
}

/// A PDF that can be changed and written again as a whole. Only what the document still uses is written, so replaced
/// content does not stay behind in the file.
final class PDFFile {
    struct Object { var node: PDFNode; var stream: [UInt8]? }

    private let source: PDFObjects
    private var changed: [Int: Object] = [:]
    private var read: [Int: Object] = [:]
    private var next: Int
    let pages: [Int]

    /// Nil for a file that is encrypted (unless its `protection` is given), damaged, or uses something `PDFObjects` can't read.
    init?(_ data: Data, protection: PDFProtection? = nil) {
        guard let source = PDFObjects(data, protection: protection), source.trailer["/Encrypt"] == nil || protection != nil, let pages = source.pages() else { return nil }
        self.source = source
        self.pages = pages
        next = source.size
    }

    /// PDFKit leaves out the length of the fonts it adds, which other readers have to repair. `saved` with all of them.
    static func withLengths(_ saved: Data) -> Data {
        guard let source = PDFObjects(saved), source.lacksLengths else { return saved }
        return PDFFile(saved)?.data() ?? saved
    }

    func object(_ n: Int) -> Object? {
        if let o = changed[n] ?? read[n] { return o }
        guard let (node, stream) = source.object(n) else { return nil }
        let o = Object(node: node, stream: stream)
        read[n] = o
        return o
    }

    /// The value, after following references.
    func resolve(_ node: PDFNode?) -> PDFNode? {
        var node = node
        for _ in 0..<16 {
            guard let n = node?.reference else { break }
            node = object(n)?.node
        }
        return node?.text == "null" ? nil : node
    }

    func add(_ node: PDFNode, stream: [UInt8]? = nil) -> PDFNode {
        changed[next] = Object(node: node, stream: stream)
        next += 1
        return .raw("\(next - 1) 0 R")
    }

    /// The document catalog.
    var root: Int? { source.trailer["/Root"]?.reference }

    /// A reference to an object of this file.
    func reference(_ n: Int) -> PDFNode { .raw("\(n) \(source.generation(n)) R") }

    func set(_ n: Int, _ node: PDFNode) { changed[n] = Object(node: node, stream: object(n)?.stream) }

    /// The decoded data of a stream.
    func content(_ n: Int) -> [UInt8]? {
        guard let o = object(n), let data = o.stream else { return nil }
        return PDFFilters.decode(data, o.node, resolve)
    }

    /// An entry of a page, or of the page tree above it for those that are inherited.
    func inherited(_ key: String, page: Int) -> PDFNode? {
        var at: Int? = page
        for _ in 0..<64 {
            guard let n = at, let node = object(n)?.node else { return nil }
            if let v = resolve(node[key]) { return v }
            at = node["/Parent"]?.reference
        }
        return nil
    }

    /// Copies a value of another file, with everything it refers to.
    func take(_ node: PDFNode, from other: PDFObjects, _ numbers: inout [Int: PDFNode]) -> PDFNode {
        switch node {
        case .string: return node
        case .array(let items): return .array(items.map { take($0, from: other, &numbers) })
        case .dict(let entries): return .dict(entries.map { ($0.0, take($0.1, from: other, &numbers)) })
        case .raw:
            guard let n = node.reference else { return node }
            if let known = numbers[n] { return known }
            guard let (value, stream) = other.object(n), !["/Pages", "/Page", "/Catalog"].contains(value["/Type"]?.text ?? "") else { return .raw("null") }
            let ref = add(.raw("null"))
            numbers[n] = ref
            changed[ref.reference!] = Object(node: take(value, from: other, &numbers), stream: stream)
            return ref
        }
    }

    /// The whole file. Nil when something it needs can't be read.
    func data() -> Data? {
        var used = Set<Int>()
        var todo = [source.trailer["/Root"], source.trailer["/Info"]].compactMap { $0 }
        while let node = todo.popLast() {
            switch node {
            case .array(let items): todo += items
            case .dict(let entries): todo += entries.map(\.1)
            case .string: break
            case .raw:
                guard let n = node.reference, !used.contains(n) else { continue }
                guard let o = object(n) else {
                    if source.has(n) { return nil }
                    continue // a reference to nothing reads as null
                }
                used.insert(n)
                todo.append(o.node)
            }
        }
        var out = Data()
        let head = source.bytes[source.header...].prefix(8)
        let version = head.count == 8 && head.starts(with: "%PDF-1.".utf8) && head.last! >= 0x35 || head.starts(with: "%PDF-2".utf8) ? Array(head) : Array("%PDF-1.5".utf8)
        out.append(contentsOf: version)
        out.append(contentsOf: [0x0A, 0x25, 0xE2, 0xE3, 0xCF, 0xD3, 0x0A])
        var places: [(n: Int, g: Int, at: Int)] = []
        for n in used.sorted() {
            guard var o = object(n) else { return nil }
            let g = source.generation(n)
            places.append((n, g, out.count))
            out.append(contentsOf: "\(n) \(g) obj\n".utf8)
            if let s = o.stream { o.node.set("/Length", .raw("\(s.count)")) }
            o.node.write(to: &out)
            if let s = o.stream { out.append(contentsOf: "\nstream\n".utf8); out.append(contentsOf: s); out.append(contentsOf: "\nendstream".utf8) }
            out.append(contentsOf: "\nendobj\n".utf8)
        }
        let start = out.count
        out.append(contentsOf: "xref\n0 1\n0000000000 65535 f \n".utf8)
        var i = 0
        while i < places.count {
            var j = i + 1
            while j < places.count, places[j].n == places[j - 1].n + 1 { j += 1 }
            out.append(contentsOf: "\(places[i].n) \(j - i)\n".utf8)
            for p in places[i..<j] {
                let at = String(p.at), g = String(p.g)
                out.append(contentsOf: (String(repeating: "0", count: max(0, 10 - at.count)) + at + " " + String(repeating: "0", count: max(0, 5 - g.count)) + g + " n \n").utf8)
            }
            i = j
        }
        var trailer = PDFNode.dict([("/Size", .raw("\((places.last?.n ?? 0) + 1)")), ("/Root", source.trailer["/Root"]!)])
        if let info = source.trailer["/Info"] { trailer.set("/Info", info) }
        if let id = resolve(source.trailer["/ID"]) { trailer.set("/ID", id) }
        out.append(contentsOf: "trailer\n".utf8)
        trailer.write(to: &out)
        out.append(contentsOf: "\nstartxref\n\(start)\n%%EOF\n".utf8)
        return out
    }
}

/// The filters text content uses.
enum PDFFilters {
    static func decode(_ data: [UInt8], _ dict: PDFNode, _ resolve: @escaping (PDFNode?) -> PDFNode?) -> [UInt8]? {
        func list(_ keys: String...) -> [PDFNode?] {
            guard let v = keys.lazy.compactMap({ resolve(dict[$0]) }).first else { return [] }
            return v.items.map { $0.map { resolve($0) } } ?? [v]
        }
        let filters = list("/Filter", "/F"), parms = list("/DecodeParms", "/DP")
        var b = data
        for (i, f) in filters.enumerated() {
            let p = i < parms.count ? parms[i] : nil
            let next: [UInt8]?
            switch f?.name {
            case "FlateDecode", "Fl": next = inflate(b).flatMap { unpredict($0, p, resolve) }
            case "LZWDecode", "LZW": next = unpredict(lzw(b, early: resolve(p?["/EarlyChange"])?.int != 0), p, resolve)
            case "ASCII85Decode", "A85": next = ascii85(b)
            case "ASCIIHexDecode", "AHx": next = asciiHex(b)
            case "RunLengthDecode", "RL": next = runLength(b)
            case "Crypt": next = b
            default: next = nil
            }
            guard let next else { return nil }
            b = next
        }
        return b
    }

    /// Everything that can be read, also of data that is cut off.
    static func inflate(_ b: [UInt8]) -> [UInt8]? {
        guard b.count > 2 else { return b.isEmpty ? [] : nil }
        let zlib = b[0] & 15 == 8 && (Int(b[0]) * 256 + Int(b[1])) % 31 == 0
        let input = zlib ? Array(b[2...]) : b
        let size = 1 << 16
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
        defer { buffer.deallocate() }
        var stream = compression_stream(dst_ptr: buffer, dst_size: size, src_ptr: UnsafePointer(buffer), src_size: 0, state: nil)
        guard compression_stream_init(&stream, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else { return nil }
        defer { compression_stream_destroy(&stream) }
        var out: [UInt8] = []
        input.withUnsafeBufferPointer { src in
            stream.src_ptr = src.baseAddress!
            stream.src_size = src.count
            while true {
                stream.dst_ptr = buffer
                stream.dst_size = size
                let status = compression_stream_process(&stream, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let n = size - stream.dst_size
                out.append(contentsOf: UnsafeBufferPointer(start: buffer, count: n))
                if status != COMPRESSION_STATUS_OK || n == 0 { break }
            }
        }
        return out.isEmpty && input.count > 8 ? nil : out
    }

    static func deflate(_ b: [UInt8]) -> [UInt8] {
        guard !b.isEmpty, let z = try? (Data(b) as NSData).compressed(using: .zlib) as Data else { return [0x78, 0x9C, 0x03, 0x00, 0, 0, 0, 1] }
        var s1: UInt32 = 1, s2: UInt32 = 0
        for x in b { s1 = (s1 + UInt32(x)) % 65521; s2 = (s2 + s1) % 65521 }
        return [0x78, 0x9C] + z + [UInt8(s2 >> 8), UInt8(s2 & 255), UInt8(s1 >> 8), UInt8(s1 & 255)]
    }

    private static func unpredict(_ b: [UInt8], _ parms: PDFNode?, _ resolve: @escaping (PDFNode?) -> PDFNode?) -> [UInt8]? {
        let value = { (k: String, d: Int) in resolve(parms?[k])?.int ?? d }
        let predictor = value("/Predictor", 1)
        if predictor < 2 { return b }
        let bits = value("/BitsPerComponent", 8) * value("/Colors", 1), columns = value("/Columns", 1)
        guard bits > 0, columns > 0, bits < 1024, columns < 1 << 24 else { return nil }
        let step = max(1, bits / 8), width = (bits * columns + 7) / 8
        if predictor == 2 {
            guard value("/BitsPerComponent", 8) == 8 else { return nil }
            var out = b
            for i in out.indices where i % width >= step { out[i] &+= out[i - step] }
            return out
        }
        var out: [UInt8] = []
        out.reserveCapacity(b.count)
        var above = [UInt8](repeating: 0, count: width), at = 0
        while at + 1 < b.count {
            let kind = b[at]
            var line = Array(b[at + 1..<min(b.count, at + 1 + width)])
            for i in line.indices {
                let left = i >= step ? line[i - step] : 0, up = above[i], corner = i >= step ? above[i - step] : 0
                switch kind {
                case 1: line[i] &+= left
                case 2: line[i] &+= up
                case 3: line[i] &+= UInt8((Int(left) + Int(up)) / 2)
                case 4:
                    let p = Int(left) + Int(up) - Int(corner), a = abs(p - Int(left)), c = abs(p - Int(up)), d = abs(p - Int(corner))
                    line[i] &+= a <= c && a <= d ? left : c <= d ? up : corner
                default: break
                }
            }
            out += line
            for i in line.indices { above[i] = line[i] }
            at += width + 1
        }
        return out
    }

    private static func lzw(_ b: [UInt8], early: Bool) -> [UInt8] {
        var out: [UInt8] = [], table: [[UInt8]] = [], width = 9, bits = 0, held = 0, previous: [UInt8]?
        let reset = { table = (0..<258).map { $0 < 256 ? [UInt8($0)] : [] }; width = 9; previous = nil }
        reset()
        for x in b {
            held = held << 8 | Int(x)
            bits += 8
            guard bits >= width else { continue }
            let code = held >> (bits - width) & (1 << width - 1)
            bits -= width
            held &= 1 << bits - 1
            if code == 256 { reset(); continue }
            if code == 257 { break }
            guard let last = previous else {
                guard code < 256 else { break }
                previous = table[code]
                out += table[code]
                continue
            }
            guard code <= table.count else { break }
            let entry = code < table.count ? table[code] : last + [last[0]]
            guard !entry.isEmpty else { break }
            out += entry
            if table.count < 4096 { table.append(last + [entry[0]]) }
            previous = entry
            let n = table.count + (early ? 1 : 0)
            width = n >= 2048 ? 12 : n >= 1024 ? 11 : n >= 512 ? 10 : 9
        }
        return out
    }

    private static func ascii85(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], group: [UInt32] = []
        func flush(_ n: Int) {
            var v: UInt32 = 0
            for i in 0..<5 { v = v &* 85 &+ (i < group.count ? group[i] : 84) }
            for i in 0..<n { out.append(UInt8(v >> UInt32(24 - 8 * i) & 255)) }
            group = []
        }
        for c in b {
            if c == 0x7E { break }
            if c == 0x7A, group.isEmpty { out += [0, 0, 0, 0]; continue }
            guard (0x21...0x75).contains(c) else { continue }
            group.append(UInt32(c - 0x21))
            if group.count == 5 { flush(4) }
        }
        if group.count > 1 { flush(group.count - 1) }
        return out
    }

    private static func asciiHex(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], high: Int?
        for c in b {
            if c == 0x3E { break }
            guard let v = Character(Unicode.Scalar(c)).hexDigitValue else { continue }
            if let h = high { out.append(UInt8(h * 16 + v)); high = nil } else { high = v }
        }
        if let h = high { out.append(UInt8(h * 16)) }
        return out
    }

    private static func runLength(_ b: [UInt8]) -> [UInt8] {
        var out: [UInt8] = [], i = 0
        while i < b.count, b[i] != 128 {
            let n = Int(b[i])
            if n < 128 { out += b[min(b.count, i + 1)..<min(b.count, i + 2 + n)]; i += n + 2 } else {
                if i + 1 < b.count { out += [UInt8](repeating: b[i + 1], count: 257 - n) }
                i += 2
            }
        }
        return out
    }
}
