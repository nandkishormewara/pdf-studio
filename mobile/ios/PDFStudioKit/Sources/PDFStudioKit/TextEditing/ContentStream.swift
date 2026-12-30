import Foundation

/// A value in a content stream.
enum Operand {
    case num(Double)
    case name(String)
    case str([UInt8])
    case arr([Operand])
    case dict(ContentDict)
    case other

    var number: Double? { if case .num(let v) = self { v } else { nil } }
    /// characters to show, also inside an array
    var isText: Bool { switch self { case .str(let b): !b.isEmpty; case .arr(let v): v.contains(where: \.isText); default: false } }
    var name: String? { if case .name(let v) = self { v } else { nil } }
}

final class ContentDict {
    var values: [String: Operand] = [:]
    /// where each entry (key and value) is
    var at: [String: Range<Int>] = [:]
}

struct ContentOp {
    let op: String
    let args: [Operand]
    /// from the first operand to the end of the operator
    let range: Range<Int>

    func num(_ i: Int) -> Double { i < args.count ? args[i].number ?? 0 : 0 }
}

/// A PDF content stream split into operators, each with its place in the bytes, so that one operator can be replaced
/// while everything else stays exactly as it was. Same as the web's contentStream.ts.
struct ContentParser {
    private enum Token { case operand(Operand), word(String), stray }

    private let b: [UInt8]
    private var p = 0

    static func parse(_ b: [UInt8]) -> [ContentOp] {
        var parser = ContentParser(b: b)
        return parser.ops()
    }

    private init(b: [UInt8]) { self.b = b }

    private static func isWhite(_ c: UInt8) -> Bool { c == 32 || c == 10 || c == 13 || c == 9 || c == 12 || c == 0 }
    private static func isDelimiter(_ c: UInt8) -> Bool {
        switch c { case 0x28, 0x29, 0x3C, 0x3E, 0x5B, 0x5D, 0x7B, 0x7D, 0x2F, 0x25: true; default: false }
    }
    private func at(_ i: Int) -> UInt8? { i >= 0 && i < b.count ? b[i] : nil }

    private mutating func skip() {
        while p < b.count {
            if Self.isWhite(b[p]) { p += 1 } else if b[p] == 0x25 { while p < b.count, b[p] != 10, b[p] != 13 { p += 1 } } else { return }
        }
    }

    private mutating func word() -> ArraySlice<UInt8> {
        let s = p
        while p < b.count, !Self.isWhite(b[p]), !Self.isDelimiter(b[p]) { p += 1 }
        return b[s..<p]
    }

    private mutating func literal() -> [UInt8] {
        var out: [UInt8] = [], depth = 1
        p += 1
        while p < b.count {
            var c = b[p]
            p += 1
            if c == 0x28 { depth += 1 } else if c == 0x29 {
                depth -= 1
                if depth == 0 { break }
            } else if c == 0x5C {
                guard p < b.count else { break }
                c = b[p]
                p += 1
                switch c {
                case 48...55:
                    var v = Int(c - 48)
                    for _ in 0..<2 { guard let d = at(p), (48...55).contains(d) else { break }; v = v * 8 + Int(d - 48); p += 1 }
                    out.append(UInt8(v & 255))
                    continue
                case 13: if at(p) == 10 { p += 1 }; continue
                case 10: continue
                case 0x6E: c = 10
                case 0x72: c = 13
                case 0x74: c = 9
                case 0x62: c = 8
                case 0x66: c = 12
                default: break
                }
            } else if c == 13 { if at(p) == 10 { p += 1 }; c = 10 }
            out.append(c)
        }
        return out
    }

    private mutating func hex() -> [UInt8] {
        var out: [UInt8] = [], high: UInt8?
        p += 1
        while p < b.count, b[p] != 0x3E {
            let c = b[p]
            p += 1
            let v: UInt8
            switch c { case 48...57: v = c - 48; case 65...70: v = c - 55; case 97...102: v = c - 87; default: continue }
            if let h = high { out.append(h * 16 + v); high = nil } else { high = v }
        }
        p += 1
        if let h = high { out.append(h * 16) }
        return out
    }

    private static func string(_ s: ArraySlice<UInt8>) -> String {
        var v = String.UnicodeScalarView()
        for c in s { v.append(Unicode.Scalar(c)) }
        return String(v)
    }

    /// Like JavaScript's parseFloat, with extra signs left out.
    private static func number(_ w: ArraySlice<UInt8>) -> Double? {
        var i = w.startIndex
        while i < w.endIndex, w[i] == 43 || w[i] == 45 { i += 1 }
        let negative = i > w.startIndex && w[i - 1] == 45
        let from = i, digit = { (i: Int) in i < w.endIndex && (48...57).contains(w[i]) }
        guard digit(i) || (i < w.endIndex && w[i] == 46 && digit(i + 1)) else { return nil }
        while digit(i) { i += 1 }
        if i < w.endIndex, w[i] == 46 { i += 1; while digit(i) { i += 1 } }
        var s = string(w[from..<i])
        if s.hasPrefix(".") { s = "0" + s }
        if s.hasSuffix(".") { s += "0" }
        return (Double(s) ?? 0) * (negative ? -1 : 1)
    }

    private mutating func next() -> Token {
        let c = b[p]
        switch c {
        case 0x28: return .operand(.str(literal()))
        case 0x2F:
            p += 1
            let w = Self.string(word())
            return .operand(.name(w.contains("#") ? PDFNode.decodedName("/" + w) : w))
        case 0x5B:
            p += 1
            var v: [Operand] = []
            while true {
                skip()
                if p >= b.count { break }
                if b[p] == 0x5D { p += 1; break }
                if case .operand(let o) = next() { v.append(o) }
            }
            return .operand(.arr(v))
        case 0x3C:
            guard at(p + 1) == 0x3C else { return .operand(.str(hex())) }
            p += 2
            let d = ContentDict()
            while true {
                skip()
                if p >= b.count { break }
                if b[p] == 0x3E { p += 2; break }
                let s = p
                guard case .operand(.name(let k)) = next() else { continue }
                skip()
                if p >= b.count || b[p] == 0x3E { continue }
                if case .operand(let v) = next() { d.values[k] = v; d.at[k] = s..<p }
            }
            return .operand(.dict(d))
        default: break
        }
        if Self.isDelimiter(c) { p += 1; return .stray }
        let w = word()
        if let v = Self.number(w) { return .operand(.num(v)) }
        let s = Self.string(w)
        return s == "true" || s == "false" || s == "null" ? .operand(.other) : .word(s)
    }

    private mutating func ops() -> [ContentOp] {
        var out: [ContentOp] = [], args: [Operand] = [], start = -1
        while true {
            skip()
            if p >= b.count { break }
            let s = p
            switch next() {
            case .stray: continue
            case .operand(let o):
                if start < 0 { start = s }
                args.append(o)
            case .word(let w):
                if start < 0 { start = s }
                if w == "BI" { skipImage() }
                p = min(p, b.count)
                out.append(ContentOp(op: w, args: args, range: start..<p))
                args = []
                start = -1
            }
        }
        return out
    }

    /// Past an inline image's data, up to an EI that stands alone and is followed by something that reads as content.
    private mutating func skipImage() {
        while p < b.count, !(b[p] == 0x49 && at(p + 1) == 0x44 && Self.isWhite(b[p - 1]) && (at(p + 2).map(Self.isWhite) ?? true)) { p += 1 }
        p += 3
        while p < b.count {
            if b[p] == 0x45, at(p + 1) == 0x49, Self.isWhite(b[p - 1]), at(p + 2).map(Self.isWhite) ?? true,
               b[min(b.count, p + 2)..<min(b.count, p + 12)].allSatisfy({ Self.isWhite($0) || (32..<127).contains($0) }) { break }
            p += 1
        }
        p += 2
    }

    struct Edit { let range: Range<Int>; let text: String }

    /// The bytes with the given ranges replaced, set apart from their neighbours by spaces. Ranges must not overlap.
    static func splice(_ b: [UInt8], _ edits: [Edit]) -> [UInt8] {
        var out: [UInt8] = [], at = 0
        for (_, e) in edits.enumerated().sorted(by: { ($0.element.range.lowerBound, $0.offset) < ($1.element.range.lowerBound, $1.offset) }) {
            out += b[at..<e.range.lowerBound]
            out.append(32)
            out += e.text.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
            out.append(32)
            at = e.range.upperBound
        }
        return out + b[at...]
    }
}
