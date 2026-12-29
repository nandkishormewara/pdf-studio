import Foundation

/// PDF values and their syntax, for the parts of a file that PDFKit and Core Graphics don't give access to.
enum PDFNode {
    /// names, numbers, references ("5 0 R") and keywords, as written
    case raw(String)
    case string([UInt8])
    case array([PDFNode])
    case dict([(String, PDFNode)])

    var text: String? { if case .raw(let s) = self { s } else { nil } }
    var int: Int? { text.flatMap { Int($0) } }
    /// A text string: UTF-16 or UTF-8 with a byte order mark, otherwise one byte per character.
    var string: String? {
        guard let b = bytes else { return nil }
        if b.starts(with: [0xFE, 0xFF]) { return String(bytes: b.dropFirst(2), encoding: .utf16BigEndian) }
        if b.starts(with: [0xEF, 0xBB, 0xBF]) { return String(bytes: b.dropFirst(3), encoding: .utf8) }
        return String(bytes: b, encoding: .isoLatin1)
    }
    var bytes: [UInt8]? { if case .string(let b) = self { b } else { nil } }
    var reference: Int? { text.flatMap { $0.hasSuffix(" R") ? Int($0.prefix { $0 != " " }) : nil } }
    subscript(_ key: String) -> PDFNode? { if case .dict(let d) = self { d.last { $0.0 == key }?.1 } else { nil } }

    mutating func set(_ key: String, _ value: PDFNode) {
        guard case .dict(var d) = self else { return }
        d.removeAll { $0.0 == key }
        d.append((key, value))
        self = .dict(d)
    }

    mutating func remove(_ key: String) {
        guard case .dict(let d) = self else { return }
        self = .dict(d.filter { $0.0 != key })
    }

    func write(to out: inout Data) {
        switch self {
        case .raw(let s): out.append(contentsOf: s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) })
        case .string(let b):
            let digits = [UInt8]("0123456789abcdef".utf8)
            out.append(0x3C)
            for x in b { out.append(digits[Int(x >> 4)]); out.append(digits[Int(x & 15)]) }
            out.append(0x3E)
        case .array(let items):
            out.append(0x5B)
            for (i, item) in items.enumerated() { if i > 0 { out.append(0x20) }; item.write(to: &out) }
            out.append(0x5D)
        case .dict(let entries):
            out.append(contentsOf: [0x3C, 0x3C])
            for (k, v) in entries { PDFNode.raw(k).write(to: &out); out.append(0x20); v.write(to: &out); out.append(0x0A) }
            out.append(contentsOf: [0x3E, 0x3E])
        }
    }
}

struct PDFParser {
    private let b: [UInt8]
    private(set) var at: Int
    init(_ b: [UInt8], at: Int) { self.b = b; self.at = at }

    static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || (0x09...0x0D).contains(c) && c != 0x0B || c == 0 }
    static func isRegular(_ c: UInt8) -> Bool { !isSpace(c) && ![0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25].contains(c) }

    private mutating func skip() {
        while at < b.count {
            if Self.isSpace(b[at]) { at += 1 } else if b[at] == 0x25 { while at < b.count, b[at] != 0x0A, b[at] != 0x0D { at += 1 } } else { return }
        }
    }

    private mutating func token() -> String {
        let from = at
        at += 1
        while at < b.count, Self.isRegular(b[at]) { at += 1 }
        return String(String.UnicodeScalarView(b[from..<at].map { Unicode.Scalar($0) }))
    }

    /// The next value, or nil at the end of the file or of an array or dictionary.
    mutating func node(depth: Int = 0) -> PDFNode? {
        skip()
        guard at < b.count, depth < 200 else { return nil }
        switch b[at] {
        case 0x28: return .string(literal())
        case 0x3C where at + 1 < b.count && b[at + 1] == 0x3C:
            at += 2
            var entries: [(String, PDFNode)] = []
            while true {
                skip()
                guard at < b.count else { return nil }
                if b[at] == 0x3E { at += 2; return .dict(entries) }
                guard b[at] == 0x2F else { return nil }
                let key = token()
                guard let value = node(depth: depth + 1) else { return nil }
                entries.append((key, value))
            }
        case 0x3C: return .string(hex())
        case 0x5B:
            at += 1
            var items: [PDFNode] = []
            while true {
                skip()
                guard at < b.count else { return nil }
                if b[at] == 0x5D { at += 1; return .array(items) }
                guard let item = node(depth: depth + 1) else { return nil }
                items.append(item)
            }
        case 0x29, 0x3E, 0x5D: return nil
        default:
            let t = token()
            // "5 0 R"
            if t.utf8.allSatisfy({ (0x30...0x39).contains($0) }) {
                var ahead = self
                ahead.skip()
                if ahead.at < b.count, (0x30...0x39).contains(b[ahead.at]) {
                    let g = ahead.token()
                    ahead.skip()
                    if Int(g) != nil, ahead.at < b.count, b[ahead.at] == 0x52, ahead.at + 1 >= b.count || !Self.isRegular(b[ahead.at + 1]) {
                        at = ahead.at + 1
                        // a number too large to be one refers to nothing
                        return .raw(Int(t) == nil ? "null" : "\(t) \(g) R")
                    }
                }
            }
            return .raw(t)
        }
    }

    /// Moves past "stream" and its line end, if that comes next.
    mutating func stream() -> Bool {
        skip()
        let word = [UInt8]("stream".utf8)
        guard at + word.count < b.count, b[at..<at + word.count].elementsEqual(word) else { return false }
        at += word.count
        if b[at] == 0x0D { at += 1 }
        if at < b.count, b[at] == 0x0A { at += 1 }
        return true
    }

    private mutating func hex() -> [UInt8] {
        at += 1
        var digits: [UInt8] = []
        while at < b.count, b[at] != 0x3E {
            if let d = Character(Unicode.Scalar(b[at])).hexDigitValue { digits.append(UInt8(d)) }
            at += 1
        }
        at += 1
        if digits.count % 2 == 1 { digits.append(0) }
        return stride(from: 0, to: digits.count, by: 2).map { digits[$0] << 4 | digits[$0 + 1] }
    }

    private mutating func literal() -> [UInt8] {
        at += 1
        var out: [UInt8] = []
        var depth = 1
        while at < b.count {
            let c = b[at]
            at += 1
            switch c {
            case 0x28: depth += 1; out.append(c)
            case 0x29:
                depth -= 1
                if depth == 0 { return out }
                out.append(c)
            case 0x0D:
                out.append(0x0A)
                if at < b.count, b[at] == 0x0A { at += 1 }
            case 0x5C:
                guard at < b.count else { return out }
                let e = b[at]
                at += 1
                switch e {
                case 0x6E: out.append(0x0A)
                case 0x72: out.append(0x0D)
                case 0x74: out.append(0x09)
                case 0x62: out.append(0x08)
                case 0x66: out.append(0x0C)
                case 0x0A: break
                case 0x0D: if at < b.count, b[at] == 0x0A { at += 1 }
                case 0x30...0x37:
                    var v = Int(e - 0x30)
                    for _ in 0..<2 where at < b.count && (0x30...0x37).contains(b[at]) { v = v * 8 + Int(b[at] - 0x30); at += 1 }
                    out.append(UInt8(v & 255))
                default: out.append(e)
                }
            default: out.append(c)
            }
        }
        return out
    }
}
