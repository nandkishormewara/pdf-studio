import CoreText
import Foundation

/// The kind of typeface, for choosing a similar font.
public enum FontFamilyKind: String, Sendable, Equatable { case sans, serif, mono }

/// What a font in a PDF says about its character codes: what each reads as, how wide it is, and which code writes a given
/// character. Same as the web's pdfFonts.ts.
final class PDFFontInfo {
    /// without the subset tag
    let name: String
    let bytesPerCode: Int
    let bold: Bool, italic: Bool
    let family: FontFamilyKind
    /// text in this font can't be edited: the file doesn't say what it reads as
    let unsupported: Bool
    /// the file doesn't say what the codes mean; they are taken for plain letters
    let guessed: Bool
    /// every code of the encoding can be drawn; otherwise only codes the document already uses are certain
    let complete: Bool
    /// the codes that the pages read so far draw
    var seen = Set<Int>()

    private let texts: [Int: String]
    private let widths: [Int: Double]
    private let defaultWidth: Double
    private var reverse: [String: [Int]] = [:]

    /// what a code reads as; nil when the file doesn't say
    func text(_ code: Int) -> String? { texts[code] }
    /// advance in ems
    func width(_ code: Int) -> Double { widths[code] ?? defaultWidth }
    /// codes that write `ch`, the best first. The font may still lack the glyph: see `complete`.
    func codes(_ ch: String) -> [Int] { reverse[ch] ?? [] }

    init(_ dict: PDFNode, in file: PDFFile) {
        let get = { (d: PDFNode?, k: String) in file.resolve(d?.entry(named: k)) }
        let subtype = get(dict, "Subtype")?.name
        let base = get(dict, "BaseFont")?.name ?? ""
        var plain = base
        let u = Array(base.utf8)
        if u.count > 7, u[6] == 0x2B, u[0..<6].allSatisfy({ (65...90).contains($0) }) { plain = String(base.dropFirst(7)) }
        name = plain
        let kids = get(dict, "DescendantFonts")?.items
        let cid = subtype == "Type0" ? kids?.first.flatMap { file.resolve($0) } : nil
        let fd = get(cid ?? dict, "FontDescriptor")
        let flags = get(fd, "Flags")?.number.map { Int($0) } ?? 0
        let has = { (words: String) in let low = plain.lowercased(); return words.split(separator: "|").contains { low.contains($0) } }
        family = has("cour|mono|consol|menlo|typewriter") || flags & 1 != 0 ? .mono
            : has("arial|helv|sans|verdana|tahoma|calibri|roboto|segoe|inter|open") ? .sans
            : has("times|serif|roman|georgia|garamond|cambria|palat|book|minion|cmr|cmb|cmti|lmroman") || flags & 2 != 0 ? .serif : .sans
        // Apple's system font has its weight at the end of the name (24E0000 is 590)
        let weight = plain.range(of: "_wght").flatMap { Int(plain[$0.upperBound...].prefix { $0.isHexDigit }, radix: 16) } ?? 0
        bold = has("bold|black|heavy|semibold|demi|cmbx") || weight >= 0x2400000 || (get(fd, "StemV")?.number ?? 0) >= 140 || flags & 0x40000 != 0
        italic = has("ital|obli|cmti") || flags & 0x40 != 0
        var toUnicode = ToUnicode()
        if let n = dict.entry(named: "ToUnicode")?.reference, let data = file.content(n) { toUnicode = ToUnicode(data) }

        if let cid {
            var w: [Int: Double] = [:]
            if let list = get(cid, "W")?.items {
                var i = 0
                while i + 1 < list.count {
                    guard let first = file.resolve(list[i])?.number.map({ Int($0) }), let second = file.resolve(list[i + 1]) else { break }
                    if let each = second.items {
                        for (j, v) in each.enumerated() { w[first + j] = (file.resolve(v)?.number ?? 0) / 1000 }
                        i += 2
                    } else {
                        guard i + 2 < list.count, let last = second.number.map({ Int($0) }), let v = file.resolve(list[i + 2])?.number else { break }
                        if last >= first { for c in first...min(last, first + 0xFFFF) { w[c] = v / 1000 } }
                        i += 3
                    }
                }
            }
            bytesPerCode = 2
            complete = false
            guessed = false
            // Apple's systems leave out the names of the letters of their Japanese fonts: the codes are those of a known list
            let ordering = get(get(cid, "CIDSystemInfo"), "Ordering")?.string
            let known = toUnicode.order.isEmpty && ordering == "Japan1" ? JapaneseCodes.texts : [:]
            unsupported = get(dict, "Encoding")?.name != "Identity-H" || (toUnicode.order.isEmpty && known.isEmpty)
            widths = w
            defaultWidth = (get(cid, "DW")?.number ?? 1000) / 1000
            texts = known.isEmpty ? toUnicode.map.filter { !$0.value.isEmpty } : known
            for c in toUnicode.order { reverse[toUnicode.map[c]!, default: []].append(c) }
            return
        }

        // simple fonts: one byte per character
        let embedded = ["FontFile", "FontFile2", "FontFile3"].contains { fd?.entry(named: $0) != nil }
        let encoding = get(dict, "Encoding")
        let named = encoding?.name ?? get(encoding, "BaseEncoding")?.name
        let symbolic = ["symbol", "zapfdingbats", "wingdings", "webdings"].contains { plain.lowercased().hasPrefix($0) }
        // without /Encoding an embedded font uses its own. The codes are then taken for plain letters, unless it is a font
        // of symbols; a line that reads as nonsense is not offered for editing.
        let own = named == nil && (symbolic || subtype == "Type3" || (embedded && flags & 4 != 0))
        var table: StandardFonts.Table = symbolic || (own && subtype == "Type3") ? Array(repeating: nil, count: 256)
            : named == "WinAnsiEncoding" ? StandardFonts.winAnsi : named == "MacRomanEncoding" ? StandardFonts.macRoman
            : subtype == "TrueType" ? (own ? StandardFonts.macRoman : StandardFonts.winAnsi) : StandardFonts.standard
        if let list = get(encoding, "Differences")?.items {
            var c = 0
            for v in list {
                let x = file.resolve(v)
                if let n = x?.number { c = Int(n) } else if let n = x?.name { table[c & 255] = StandardFonts.text(ofGlyph: n); c += 1 }
            }
        }
        var t: [Int: String] = [:]
        for c in 0..<256 { if let s = toUnicode.map[c].flatMap({ $0.isEmpty ? nil : $0 }) ?? table[c] { t[c] = s } }
        var w: [Int: Double] = [:]
        if let list = get(dict, "Widths")?.items {
            let first = get(dict, "FirstChar")?.number.map { Int($0) } ?? 0
            let unit = subtype == "Type3" ? get(dict, "FontMatrix")?.items?.first.flatMap { file.resolve($0)?.number }.map { abs($0) } ?? 0.001 : 0.001
            defaultWidth = (get(fd, "MissingWidth")?.number ?? 0) * unit
            for (i, v) in list.enumerated() { if let n = file.resolve(v)?.number { w[first + i] = n * unit } }
        } else {
            defaultWidth = 0
            let standard = StandardFonts.name(family: family, bold: bold, italic: italic)
            for (c, s) in t { w[c] = StandardFonts.width(s, in: standard) }
        }
        bytesPerCode = 1
        guessed = own && toUnicode.order.isEmpty
        texts = t
        widths = w
        unsupported = t.isEmpty
        complete = subtype != "Type3" && base == plain && !own
        for c in 0..<256 { if let s = t[c] { reverse[s, default: []].append(c) } }
    }
}

/// Characters by their number in Adobe-Japan1, which is also their glyph number in the system's Japanese font.
enum JapaneseCodes {
    static let texts: [Int: String] = {
        let font = CTFontCreateWithName("HiraginoSans-W3" as CFString, 12, nil)
        guard CTFontCopyPostScriptName(font) as String == "HiraginoSans-W3" else { return [:] }
        var out: [Int: String] = [:]
        // the usual character first, then look-alikes from other blocks
        for range in [0x20...0x7E, 0x3000...0x30FF, 0x4E00...0x9FFF, 0xA0...0x2DFF, 0x3100...0x4DBF, 0xFF00...0xFFEF] as [ClosedRange<UInt16>] {
            let chars = Array(range)
            var glyphs = [CGGlyph](repeating: 0, count: chars.count)
            CTFontGetGlyphsForCharacters(font, chars, &glyphs, chars.count)
            for (c, g) in zip(chars, glyphs) where g != 0 && out[Int(g)] == nil { out[Int(g)] = String(utf16CodeUnits: [c], count: 1) }
        }
        return out
    }()
}

/// Code to text, from a ToUnicode CMap.
struct ToUnicode {
    private(set) var map: [Int: String] = [:]
    /// codes in the order the file gives them
    private(set) var order: [Int] = []

    init() {}

    init(_ b: [UInt8]) {
        enum Token { case hex([UInt8]), open, close, word(String) }
        var tokens: [Token] = []
        var i = 0
        let end = b.count
        while i < end {
            switch b[i] {
            case 0x3C:
                if i + 1 < end, b[i + 1] == 0x3C { i += 2; continue }
                let from = i + 1
                while i < end, b[i] != 0x3E { i += 1 }
                tokens.append(.hex(b[min(from, i)..<i].filter { !PDFParser.isSpace($0) }))
                i += 1
            case 0x5B: tokens.append(.open); i += 1
            case 0x5D: tokens.append(.close); i += 1
            case let c where PDFParser.isRegular(c):
                let from = i
                while i < end, PDFParser.isRegular(b[i]) { i += 1 }
                tokens.append(.word(String(decoding: b[from..<i], as: UTF8.self)))
            default: i += 1
            }
        }
        var section = "", held: [[UInt8]] = [], at = 0
        while at < tokens.count {
            defer { at += 1 }
            switch tokens[at] {
            case .word(let w):
                if w == "beginbfchar" || w == "beginbfrange" { section = w } else if w.hasPrefix("end") { section = "" }
                held = []
            case .hex(let h):
                held.append(h)
                if section == "beginbfchar", held.count == 2 {
                    if let c = Self.code(held[0]) { put(c, Self.utf16(held[1])) }
                    held = []
                } else if section == "beginbfrange", held.count == 3 {
                    defer { held = [] }
                    let first = Self.utf16(held[2])
                    guard let from = Self.code(held[0]), let to = Self.code(held[1]), to >= from, let last = first.last else { continue }
                    for c in from...min(to, from + 0xFFFF) { put(c, Array(first.dropLast()) + [last &+ UInt16(truncatingIfNeeded: c - from)]) }
                }
            case .open:
                guard section == "beginbfrange", held.count == 2, let from = Self.code(held[0]), let to = Self.code(held[1]) else { held = []; continue }
                var c = from
                while at + 1 < tokens.count, case .hex(let h) = tokens[at + 1] { if c <= to { put(c, Self.utf16(h)) }; c += 1; at += 1 }
                held = []
            case .close: held = []
            }
        }
    }

    private mutating func put(_ c: Int, _ s: [UInt16]) {
        if map.updateValue(String(decoding: s, as: UTF16.self), forKey: c) == nil { order.append(c) }
    }
    private static func string(_ h: [UInt8]) -> String { String(decoding: h, as: UTF8.self) }
    private static func code(_ h: [UInt8]) -> Int? { Int(string(h), radix: 16) }
    private static func utf16(_ h: [UInt8]) -> [UInt16] {
        if h.count == 2 { return [UInt16(string(h), radix: 16) ?? 0] }
        return stride(from: 0, to: h.count - 3, by: 4).map { UInt16(string(Array(h[$0..<$0 + 4])), radix: 16) ?? 0 }
    }
}
