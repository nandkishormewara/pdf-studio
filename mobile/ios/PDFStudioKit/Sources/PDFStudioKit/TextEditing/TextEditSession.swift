import CoreGraphics
import Foundation

/// A line of text on a page, as `StudioDocument.textLines(page:)` finds it.
public struct EditableLine: Identifiable, Equatable, Sendable {
    /// Why a line can be seen but not edited.
    public enum Lock: String, Sendable { case rightToLeft = "right-to-left", unreadable }

    public let id: Int
    public let text: String
    /// corners in PDF user space: start of the baseline side, end, end of the upper side, start
    public let quad: [CGPoint]
    /// height of the text in user space units
    public let size: Double
    public let font: String
    public let family: FontFamilyKind
    public let bold: Bool
    public let italic: Bool
    /// #rrggbb of the first character
    public let color: String
    /// set when the line can't be edited
    public let locked: Lock?
}

/// A paragraph, or a line that stands alone, as `StudioDocument.textBlocks(page:)` finds it. `font`, `size` and `color` are
/// those of its first line.
public struct EditableBlock: Identifiable, Equatable, Sendable {
    public let id: Int
    /// the lines read as one text
    public let text: String
    /// ids of its lines (see `EditableLine`), from top to bottom
    public let lines: [Int]
    /// corners in PDF user space, in the order of `EditableLine.quad`
    public let quad: [CGPoint]
    public let size: Double
    public let font: String
    public let family: FontFamilyKind
    public let bold: Bool
    public let italic: Bool
    public let color: String
    /// set when the paragraph can't be edited
    public let locked: EditableLine.Lock?
}

/// What to change about the look of a paragraph; what is nil stays as it is.
public struct TextLook: Equatable, Sendable {
    /// in user space units, like `EditableLine.size`
    public var size: Double?
    /// #rrggbb
    public var color: String?
    public var family: FontFamilyKind?
    public var bold: Bool?
    public var italic: Bool?

    public init(size: Double? = nil, color: String? = nil, family: FontFamilyKind? = nil, bold: Bool? = nil, italic: Bool? = nil) {
        self.size = size; self.color = color; self.family = family; self.bold = bold; self.italic = italic
    }

    public var isEmpty: Bool { self == TextLook() }
}

/// What a change of text needed.
public struct TextEditResult: Equatable, Sendable {
    /// the font used for characters the line's own font lacks
    public let substitute: String?
    /// less than 1 when the line was narrowed to stay on the page or clear of the text next to it
    public let narrowed: Double
}

public enum EditTextError: Error, Equatable, LocalizedError {
    case tooLong
    /// a paragraph would run into what is below it, or off the page
    case noRoom
    /// the characters no font can write
    case noFont(String)
    case lineBreak
    case notEditable
    /// the document is no longer what the line was read from
    case changed
    /// the owner of a protected file doesn't allow changes
    case notAllowed

    public var errorDescription: String? {
        switch self {
        case .tooLong: "This text is too long for the line. Shorten it, or put part of it on another line."
        case .noRoom: "There is no room for this much text here. Shorten it, or choose a smaller size."
        case .noFont(let c): "These characters can't be written into this PDF: \(c)"
        case .lineBreak: "A line can't contain a line break."
        case .notEditable: "This text can't be edited."
        case .changed: "The document has changed. Try again."
        case .notAllowed: "The owner of this PDF doesn't allow changes. The owner password is needed."
        }
    }
}

typealias Matrix = [Double]
private func mul(_ a: Matrix, _ b: Matrix) -> Matrix {
    [a[0] * b[0] + a[1] * b[2], a[0] * b[1] + a[1] * b[3], a[2] * b[0] + a[3] * b[2], a[2] * b[1] + a[3] * b[3],
     a[4] * b[0] + a[5] * b[2] + b[4], a[4] * b[1] + a[5] * b[3] + b[5]]
}
private func inverse(_ m: Matrix) -> Matrix? {
    let d = m[0] * m[3] - m[1] * m[2]
    guard abs(d) > 1e-12 else { return nil }
    return [m[3] / d, -m[1] / d, -m[2] / d, m[0] / d, (m[2] * m[5] - m[3] * m[4]) / d, (m[1] * m[4] - m[0] * m[5]) / d]
}
private func jsRound(_ x: Double) -> Double { (x + 0.5).rounded(.down) }
private func latin1(_ b: some Sequence<UInt8>) -> String { String(String.UnicodeScalarView(b.map { Unicode.Scalar($0) })) }

/// A number with at most `places` decimals.
private func decimal(_ x: Double, places: Int = 4) -> String {
    let scale = places == 4 ? 10_000 : 100_000_000.0
    let v = jsRound(x * scale)
    guard abs(v) < 9e15 else { return String(Int(x.isFinite ? max(-1e15, min(1e15, x)) : 0)) }
    let n = Int(abs(v)), whole = n / Int(scale)
    var part = String(n % Int(scale))
    part = String(repeating: "0", count: places - part.count) + part
    while part.hasSuffix("0") { part.removeLast() }
    return (v < 0 ? "-" : "") + String(whole) + (part.isEmpty ? "" : "." + part)
}

/// Editing the text that is already in a PDF: a line, or a paragraph whose words then go into lines anew. The same steps as
/// the web's editText.ts, which explains them; both write the same page content (mobile/shared/edit-text.json and
/// edit-paragraph.json).
///
/// 1. A page's content stream (and the form XObjects it draws) is read into glyphs with their place on the page.
/// 2. Glyphs on one baseline that follow each other make a line, whatever pieces the file draws it in.
/// 3. An edit keeps the glyphs that stay the same at both ends of the line. Only what changed in between is written anew,
///    in the same font when it has the characters, otherwise as whole words in a standard font of the same kind. Words the
///    standard fonts can't write are drawn by `WordDrawing` with the system's fonts.
/// 4. Each text operator that is affected is replaced by one that draws its remaining glyphs where they belong now and
///    leaves the text position as it was, so nothing else on the page moves. All other bytes stay the same.
///
/// In a paragraph the unit is a word. Words that stay the same keep their glyphs, wherever they go: a glyph moves to another
/// line with the text rise, so it never leaves its operator. Words drawn by `WordDrawing` are drawn anew instead.
/// `TextFlow` has what makes a paragraph and how it wraps.
final class TextEditSession {
    // MARK: What is read

    fileprivate final class Stream {
        let bytes: [UInt8]
        let ops: [ContentOp]
        let resources: PDFNode?
        /// its own space to user space
        let base: Matrix
        /// how the page gets here: the form and the operator that draws it
        let parent: Stream?
        let via: (op: ContentOp, name: String, form: Int)?
        init(bytes: [UInt8], resources: PDFNode?, base: Matrix, parent: Stream? = nil, via: (op: ContentOp, name: String, form: Int)? = nil) {
            self.bytes = bytes; self.resources = resources; self.base = base; self.parent = parent; self.via = via
            ops = ContentParser.parse(bytes)
        }
        var depth: Int { parent.map { $0.depth + 1 } ?? 0 }
        /// a word that `WordDrawing` made in an earlier edit
        var isDrawnWord: Bool { via?.name.hasPrefix(TextEditSession.wordPrefix) ?? false }
        /// what such a word was drawn like
        var style: WordDrawing.Style?
        /// where the text around such a word is
        var host: Stream { isDrawnWord ? parent?.host ?? self : self }
    }

    /// Marked content; `dict` is there when it has an /ActualText.
    fileprivate struct Label { let stream: Stream; let dict: ContentDict? }

    /// A text-showing operator.
    fileprivate final class Show {
        let stream: Stream, op: ContentOp, font: PDFFontInfo, fontName: String
        let size: Double, tc: Double, tw: Double
        /// horizontal scaling, 1 = 100%
        let th: Double
        let rise: Double
        var glyphs: [Glyph] = []
        /// total advance in text space
        var advance = 0.0
        /// text space to user space at the start of the operator
        let m: Matrix
        /// user space length of one unit of advance; negative with a negative font size, which writes the other way
        let unit: Double
        let color: String
        /// the operators that set its colour
        let paint: String
        /// marked content around it that says with /ActualText how it reads
        let labels: [Label]
        init(stream: Stream, op: ContentOp, font: PDFFontInfo, fontName: String, size: Double, tc: Double, tw: Double, th: Double, rise: Double, m: Matrix, color: String, paint: String, labels: [Label]) {
            self.stream = stream; self.op = op; self.font = font; self.fontName = fontName; self.size = size; self.tc = tc; self.tw = tw
            self.th = th; self.rise = rise; self.m = m; self.color = color; self.paint = paint; self.labels = labels
            unit = hypot(m[0], m[1]) * (size < 0 ? -1 : 1)
        }
        var height: Double { abs(size) * hypot(m[2], m[3]) }
        var style: WordDrawing.Style { stream.style ?? .init(family: font.family, bold: font.bold, italic: font.italic) }
        /// text space at the start of the operator, along the text direction
        var origin: Double { glyphs[0].pos - glyphs[0].x * unit }
        /// for measuring at another size
        func scaled(_ ratio: Double) -> Show {
            ratio == 1 ? self : Show(stream: stream, op: op, font: font, fontName: fontName, size: size * ratio, tc: tc, tw: tw, th: th, rise: rise, m: m, color: color, paint: paint, labels: labels)
        }
    }

    fileprivate final class Glyph {
        unowned let show: Show
        let code: Int, raw: ArraySlice<UInt8>
        var text: String?
        /// `text` comes from an /ActualText instead of the font
        var labelled = false
        /// advance from the start of the operator, and of the glyph itself, in text space
        let x: Double, w: Double
        /// along and across the text direction in user space
        let pos: Double, end: Double, base: Double
        /// the same glyph drawn again on (nearly) the same place, as some programs do for bold or shadowed text
        var twins: [Glyph] = []
        init(show: Show, code: Int, raw: ArraySlice<UInt8>, text: String?, x: Double, w: Double, pos: Double, end: Double, base: Double) {
            self.show = show; self.code = code; self.raw = raw; self.text = text; self.x = x; self.w = w; self.pos = pos; self.end = end; self.base = base
        }
    }

    /// One unit of a line: a glyph, or a space that is only a gap.
    private struct Item {
        let g: Glyph?
        let text: [UInt16]
        let pos: Double, end: Double
        let isSpace: Bool
        init(_ g: Glyph) {
            self.g = g
            let s = g.text ?? "\u{FFFD}"
            text = Array(s.utf16); pos = g.pos; end = g.end; isSpace = TextEditSession.isSpace(s)
        }
        init(gap from: Double, to: Double) { g = nil; text = [32]; pos = from; end = to; isSpace = true }
    }

    private struct Line {
        let items: [Item]
        let dir: (Double, Double), base: Double, height: Double
        let pub: EditableLine
        var start: Double { items[0].pos }
        var end: Double { items[items.count - 1].end }
        var first: Glyph { items.lazy.compactMap(\.g).first! }
        /// -1 for text on a flipped page, whose lines go the other way
        var up: Double { let m = first.show.m; return m[0] * m[3] - m[1] * m[2] < 0 ? -1 : 1 }

        /// What a line like this one covers in user space.
        func area(_ start: Double, _ end: Double, base: Double, height: Double) -> Area {
            var out = Area.none
            for x in [start, end] { for y in [base - 0.2 * height * up, base + 0.75 * height * up] { out.add(x * dir.0 - y * dir.1, x * dir.1 + y * dir.0) } }
            return out
        }
        var area: Area { area(start, end, base: base, height: height) }
    }

    private struct Block { let pub: EditableBlock; let shape: TextFlow.Shape }

    fileprivate struct Area {
        var x0: Double, y0: Double, x1: Double, y1: Double
        static let none = Area(x0: .infinity, y0: .infinity, x1: -.infinity, y1: -.infinity)
        mutating func add(_ x: Double, _ y: Double) { x0 = min(x0, x); y0 = min(y0, y); x1 = max(x1, x); y1 = max(y1, y) }
        func isInside(_ b: Area) -> Bool { x0 >= b.x0 - 0.5 && y0 >= b.y0 - 0.5 && x1 <= b.x1 + 0.5 && y1 <= b.y1 + 0.5 }
        func overlaps(_ b: Area) -> Bool { x0 < b.x1 - 0.2 && b.x0 < x1 - 0.2 && y0 < b.y1 && b.y0 < y1 }
    }

    /// A word of a paragraph as it is on the page.
    private struct OldWord {
        var text: String, items: [Item]
        let line: Int, start: Double
        var end: Double
        /// spaces before it on its line
        let space: [Item]
        var glyphs: [Glyph] { items.compactMap(\.g) }
        var isDrawn: Bool { glyphs.contains { $0.show.stream.isDrawnWord } }
    }

    private struct PageData {
        /// keeps them alive: a glyph doesn't own its operator
        let shows: [Show]
        let lines: [Line]
        /// around each picture and drawing, in user space
        let drawn: [Area]
    }

    /// Text narrower than this share of its natural width is no longer accepted.
    private static let narrowest = 0.8
    /// how the forms of `WordDrawing` are named in a page's resources
    fileprivate static let wordPrefix = "PSW"

    private let file: PDFFile
    private var pages: [Int: PageData] = [:]
    private var paragraphs: [Int: [Block]] = [:]
    private var fonts: [String: PDFFontInfo] = [:]
    private var used = false

    /// Nil for a file this can't read: damaged, or still encrypted.
    init?(_ data: Data) {
        guard let file = PDFFile(data) else { return nil }
        self.file = file
    }

    var pageCount: Int { file.pages.count }

    /// The lines of text on a page (0-based) that can be seen, in the order the file draws them.
    func lines(page: Int) -> [EditableLine] {
        file.pages.indices.contains(page) ? read(page).lines.map(\.pub) : []
    }

    /// The paragraphs of a page, and the lines that belong to none.
    func blocks(page: Int) -> [EditableBlock] {
        file.pages.indices.contains(page) ? readBlocks(page).map(\.pub) : []
    }

    fileprivate static func isSpace(_ s: String?) -> Bool {
        guard let s, !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { TextFlow.isWhite($0) }
    }
    /// Devanagari, or letters with marks: they join or move when drawn.
    fileprivate static func isComplex(_ s: String) -> Bool {
        s.unicodeScalars.contains { c in
            if (0x900...0x97F).contains(c.value) && c.value != 0x964 && c.value != 0x965 || (0xA8E0...0xA8FF).contains(c.value) || (0x11B00...0x11B09).contains(c.value) { return true }
            return TextFlow.isMark(c)
        }
    }
    fileprivate static func isRightToLeft(_ c: Unicode.Scalar) -> Bool {
        switch c.value {
        case 0x660...0x669, 0x6F0...0x6F9: return false
        case 0x590...0x8FF, 0x200F, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x10FFF, 0x1E800...0x1EFFF:
            switch c.properties.generalCategory { case .uppercaseLetter, .lowercaseLetter, .otherLetter, .modifierLetter, .otherPunctuation, .format: return true; default: return false }
        default: return false
        }
    }

    private func read(_ index: Int) -> PageData {
        if let data = pages[index] { return data }
        var drawn: [Area] = []
        let shows = shows(of: index, &drawn)
        let data = PageData(shows: shows, lines: Self.makeLines(shows), drawn: drawn)
        pages[index] = data
        return data
    }

    private func readBlocks(_ index: Int) -> [Block] {
        if let known = paragraphs[index] { return known }
        let made = Self.makeBlocks(read(index).lines)
        paragraphs[index] = made
        return made
    }

    private func font(_ resources: PDFNode?, _ name: String) -> PDFFontInfo? {
        guard let entry = file.resolve(resources?.entry(named: "Font"))?.entry(named: name), let dict = file.resolve(entry), case .dict = dict else { return nil }
        let key: String
        if let n = entry.reference { key = String(n) } else { var d = Data(); dict.write(to: &d); key = String(decoding: d, as: UTF8.self) }
        if let known = fonts[key] { return known }
        let info = PDFFontInfo(dict, in: file)
        fonts[key] = info
        return info
    }

    /// The streams a page's content is made of.
    private func contents(of page: Int) -> [Int] {
        guard let entry = file.object(file.pages[page])?.node["/Contents"] else { return [] }
        if let list = file.resolve(entry)?.items { return list.compactMap(\.reference) }
        return entry.reference.map { [$0] } ?? []
    }

    private func shows(of page: Int, _ drawn: inout [Area]) -> [Show] {
        var bytes: [UInt8] = []
        for n in contents(of: page) { bytes += file.content(n) ?? []; bytes.append(10) }
        var out: [Show] = []
        let identity: Matrix = [1, 0, 0, 1, 0, 0]
        walk(Stream(bytes: bytes, resources: file.inherited("/Resources", page: file.pages[page]), base: identity), ("#000000", "0 g"), &out, 0, [], &drawn)
        return out
    }

    private func walk(_ stream: Stream, _ color0: (shown: String, paint: String), _ out: inout [Show], _ depth: Int, _ outer: [Label], _ drawn: inout [Area]) {
        struct State {
            var ctm: Matrix, font: PDFFontInfo? = nil, fontName = "", size = 0.0, tc = 0.0, tw = 0.0, th = 1.0, tl = 0.0, rise = 0.0, mode = 0.0, color: String, paint: String, space = ""
        }
        var s = State(ctm: stream.base, color: color0.shown, paint: color0.paint), stack: [State] = []
        var tm: Matrix = [1, 0, 0, 1, 0, 0], tlm = tm
        var marked: [Label] = []
        var path = Area.none
        func reach(_ x: Double, _ y: Double) { path.add(s.ctm[0] * x + s.ctm[2] * y + s.ctm[4], s.ctm[1] * x + s.ctm[3] * y + s.ctm[5]) }
        func box(_ x: Double, _ y: Double, _ w: Double, _ h: Double) { reach(x, y); reach(x + w, y); reach(x, y + h); reach(x + w, y + h) }
        func finishPath(drawn shown: inout [Area]) { if path.x0 <= path.x1 { shown.append(path) }; path = .none }
        func picture(_ shown: inout [Area]) { let held = path; path = .none; box(0, 0, 1, 1); finishPath(drawn: &shown); path = held }
        func written(_ op: ContentOp) -> String { latin1(stream.bytes[op.range]) }
        func move(_ x: Double, _ y: Double) { tlm = mul([1, 0, 0, 1, x, y], tlm); tm = tlm }
        func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
            "#" + [r, g, b].map { c in let v = Int(jsRound(min(1, max(0, c)) * 255)); return (v < 16 ? "0" : "") + String(v, radix: 16) }.joined()
        }
        func show(_ op: ContentOp, _ items: some Sequence<Operand>) {
            guard let font = s.font else { return }
            let sh = Show(stream: stream, op: op, font: font, fontName: s.fontName, size: s.size, tc: s.tc, tw: s.tw, th: s.th, rise: s.rise,
                          m: mul(tm, s.ctm), color: s.color, paint: s.paint, labels: (outer + marked).filter { $0.dict != nil })
            let unit = sh.unit == 0 ? 1 : sh.unit
            let dir = (sh.m[0] / unit, sh.m[1] / unit)
            let p0 = (sh.m[2] * s.rise + sh.m[4], sh.m[3] * s.rise + sh.m[5])
            let along = p0.0 * dir.0 + p0.1 * dir.1, base = p0.1 * dir.0 - p0.0 * dir.1
            var x = 0.0
            let n = font.bytesPerCode
            for item in items {
                if let v = item.number { x -= v / 1000 * s.size * s.th }
                guard case .str(let b) = item else { continue }
                var i = 0
                while i + n <= b.count {
                    let code = n == 2 ? Int(b[i]) * 256 + Int(b[i + 1]) : Int(b[i])
                    font.seen.insert(code)
                    let w = (font.width(code) * s.size + s.tc + (n == 1 && code == 32 ? s.tw : 0)) * s.th
                    sh.glyphs.append(Glyph(show: sh, code: code, raw: b[i..<i + n], text: font.text(code), x: x, w: w,
                                           pos: along + x * sh.unit, end: along + (x + w - s.tc * s.th) * sh.unit, base: base))
                    x += w
                    i += n
                }
            }
            sh.advance = x
            tm = mul([1, 0, 0, 1, x, 0], tm)
            // invisible text (behind a scan) and clipping text are not what the reader sees
            if !sh.glyphs.isEmpty, sh.unit != 0, s.size != 0, s.th > 0, s.mode != 3, s.mode < 7 { out.append(sh) }
        }
        for op in stream.ops {
            let v = op.num
            switch op.op {
            case "q": stack.append(s)
            case "Q": s = stack.popLast() ?? s
            case "cm": s.ctm = mul((0..<6).map(v), s.ctm)
            case "BT": tm = [1, 0, 0, 1, 0, 0]; tlm = tm
            case "Tf":
                if let name = op.args.first?.name { s.fontName = name; s.font = font(stream.resources, name) }
                s.size = v(1)
            case "gs":
                // a font set through a graphics state has no resource name to come back to: leave such text alone
                if let name = op.args.first?.name, let gs = file.resolve(file.resolve(stream.resources?.entry(named: "ExtGState"))?.entry(named: name)),
                   gs.entry(named: "Font") != nil { s.font = nil }
            case "Tc": s.tc = v(0)
            case "Tw": s.tw = v(0)
            case "Tz": s.th = v(0) / 100
            case "TL": s.tl = v(0)
            case "Ts": s.rise = v(0)
            case "Tr": s.mode = v(0)
            case "Td": move(v(0), v(1))
            case "TD": s.tl = -v(1); move(v(0), v(1))
            case "T*": move(0, -s.tl)
            case "Tm": tm = (0..<6).map(v); tlm = tm
            case "Tj": show(op, op.args)
            case "TJ": if case .arr(let items)? = op.args.first { show(op, items) }
            case "'": move(0, -s.tl); show(op, op.args)
            case "\"": s.tw = v(0); s.tc = v(1); move(0, -s.tl); show(op, op.args.dropFirst(2))
            case "g": s.paint = written(op); s.color = hex(v(0), v(0), v(0))
            case "rg": s.paint = written(op); s.color = hex(v(0), v(1), v(2))
            case "k": s.paint = written(op); let k = 1 - v(3); s.color = hex((1 - v(0)) * k, (1 - v(1)) * k, (1 - v(2)) * k)
            case "cs": s.space = written(op); s.paint = s.space; s.color = "#000000"
            case "sc", "scn":
                s.paint = "\(s.space) \(written(op))"
                let c = op.args.filter { $0.number != nil }.count
                if c == 1 { s.color = hex(v(0), v(0), v(0)) } else if c == 3 { s.color = hex(v(0), v(1), v(2)) }
            case "m", "l": reach(v(0), v(1))
            case "c": reach(v(0), v(1)); reach(v(2), v(3)); reach(v(4), v(5))
            case "v", "y": reach(v(0), v(1)); reach(v(2), v(3))
            case "re": box(v(0), v(1), v(2), v(3))
            case "S", "s", "f", "F", "f*", "B", "B*", "b", "b*": finishPath(drawn: &drawn)
            case "n": path = .none
            case "BI", "EI": picture(&drawn)
            case "BMC": marked.append(Label(stream: stream, dict: nil))
            case "BDC":
                var dict: ContentDict?
                if op.args.count > 1, case .dict(let d) = op.args[1], d.values["ActualText"] != nil { dict = d }
                marked.append(Label(stream: stream, dict: dict))
            case "EMC": _ = marked.popLast()
            case "Do":
                guard let name = op.args.first?.name, let n = file.resolve(stream.resources?.entry(named: "XObject"))?.entry(named: name)?.reference, let form = file.object(n) else { break }
                let kind = file.resolve(form.node["/Subtype"])?.name
                if kind == "Image" { picture(&drawn) }
                guard depth <= 8, kind == "Form", let bytes = file.content(n) else { break }
                let matrix = file.resolve(form.node["/Matrix"])?.items?.map { file.resolve($0)?.number ?? 0 }
                let own = file.resolve(form.node["/Resources"])
                let inner = Stream(bytes: bytes, resources: own ?? stream.resources, base: matrix.flatMap { $0.count == 6 ? mul($0, s.ctm) : nil } ?? s.ctm, parent: stream, via: (op, name, n))
                if inner.isDrawnWord { inner.style = WordDrawing.style(of: form.node) }
                walk(inner, (s.color, ["g", "rg", "k"].contains(s.paint.unicodeScalars.split(whereSeparator: TextFlow.isWhite).last.map(String.init)) ? s.paint : Self.fill(s.color)),
                     &out, depth + 1, outer + marked, &drawn)
            default: break
            }
        }
    }

    // MARK: Lines

    private static func labelText(_ o: Operand?) -> String {
        guard case .str(let b)? = o else { return "" }
        if b.starts(with: [0xFE, 0xFF]) { return String(decoding: stride(from: 2, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }, as: UTF16.self) }
        return latin1(b)
    }

    /// See applyLabels in editText.ts: an /ActualText says how glyphs read that the font leaves unnamed.
    private static func applyLabels(_ shows: [Show]) {
        var order: [ContentDict] = [], within: [ObjectIdentifier: (text: String, glyphs: [Glyph])] = [:]
        for show in shows {
            for case let dict? in show.labels.map(\.dict) {
                let id = ObjectIdentifier(dict)
                if within[id] == nil { order.append(dict); within[id] = ("", []) }
                within[id]!.glyphs += show.glyphs
                within[id]!.text += show.glyphs.map { $0.text ?? "" }.joined()
            }
        }
        for dict in order {
            let (text, glyphs) = within[ObjectIdentifier(dict)]!
            let label = labelText(dict.values["ActualText"])
            let same = text.utf16.elementsEqual(label.utf16)
            // some programs name look-alikes (radicals) of Chinese characters instead of the character itself
            let radical = text.unicodeScalars.contains { (0x2E80...0x2FDF).contains($0.value) }
            // a label inside a label that was used already says nothing new
            guard !label.isEmpty, let first = glyphs.first, !glyphs.contains(where: \.labelled),
                  glyphs.contains(where: { $0.text == nil }) || (!same && (isComplex(label) || radical)) else { continue }
            if same { for g in glyphs where g.text == nil { g.text = "" }; continue }
            // one word at a time: a label that spans lines or words can't be told apart
            let height = first.show.height
            if label.unicodeScalars.contains(where: { TextFlow.isWhite($0) }) || glyphs.contains(where: { abs($0.base - first.base) > height * 0.6 }) { continue }
            for (i, g) in glyphs.enumerated() { g.text = i == 0 ? label : ""; g.labelled = true }
        }
    }

    private final class Piece {
        var glyphs: [Glyph]
        let dir: (Double, Double), base: Double, height: Double
        var order: Int
        init(glyphs: [Glyph], dir: (Double, Double), base: Double, height: Double, order: Int) {
            self.glyphs = glyphs; self.dir = dir; self.base = base; self.height = height; self.order = order
        }
        func fits(dir q: (Double, Double), base qb: Double, height qh: Double) -> Bool {
            let h = min(height, qh)
            return abs(dir.0 - q.0) < 0.01 && abs(dir.1 - q.1) < 0.01 && abs(base - qb) < h * 0.1 && max(height, qh) < h * 1.6
        }
        func joins(dir q: (Double, Double), base qb: Double, height qh: Double, at pos: Double) -> Bool {
            let h = min(height, qh), gap = pos - glyphs[glyphs.count - 1].end
            return fits(dir: q, base: qb, height: qh) && gap > -h * 0.5 && gap < h * 1.2
        }
    }

    private static func makeLines(_ shows: [Show]) -> [Line] {
        applyLabels(shows)
        struct Cell: Hashable { let x: Int, y: Int, code: Int }
        var pieces: [Piece] = [], grid: [Cell: [Glyph]] = [:]
        for s in shows {
            let dir = (s.m[0] / s.unit, s.m[1] / s.unit), height = s.height
            var current: Piece?
            let last = pieces.last
            for g in s.glyphs {
                // drawn again on the same spot?
                if !isSpace(g.text) {
                    let x = Int(max(-1e9, min(1e9, jsRound(g.pos / 2)))), y = Int(max(-1e9, min(1e9, jsRound(g.base / 2))))
                    var twin: Glyph?
                    search: for dx in -1...1 {
                        for dy in -1...1 {
                            twin = grid[Cell(x: x + dx, y: y + dy, code: g.code)]?.first {
                                $0.show !== s && $0.show.font === s.font && abs($0.pos - g.pos) < height * 0.1 && abs($0.base - g.base) < height * 0.1
                            }
                            if twin != nil { break search }
                        }
                    }
                    if let twin { twin.twins.append(g); continue }
                    grid[Cell(x: x, y: y, code: g.code), default: []].append(g)
                }
                if let prev = current ?? last, prev.joins(dir: dir, base: g.base, height: height, at: g.pos) {
                    current = prev
                    prev.glyphs.append(g)
                } else {
                    current = Piece(glyphs: [g], dir: dir, base: g.base, height: height, order: pieces.count)
                    pieces.append(current!)
                }
            }
        }
        // words drawn with a system font come after the text they stand in, which has only its spaces there
        let drawn = pieces.filter { $0.glyphs.allSatisfy { $0.show.stream.isDrawnWord } }
        if !drawn.isEmpty {
            // a mark at the end of a word can start where the space does
            func put(_ g: Glyph, into q: Piece) { q.glyphs.insert(g, at: q.glyphs.firstIndex { $0.pos > g.pos + q.height * 0.05 } ?? q.glyphs.count) }
            for s in pieces where s.glyphs.allSatisfy({ isSpace($0.text) }) {
                let words = drawn.filter { $0 !== s && $0.fits(dir: s.dir, base: s.base, height: s.height) }
                s.glyphs.removeAll { g in
                    guard let word = words.first(where: { $0.glyphs[0].pos < g.pos && g.pos < $0.glyphs.map(\.end).max()! + s.height * 0.3 }) else { return false }
                    put(g, into: word)
                    return true
                }
            }
            // a short word leaves a gap that reads as a space
            for p in drawn {
                let at = p.glyphs[0].pos
                if let around = pieces.first(where: { q in
                    q !== p && !q.glyphs.isEmpty && q.fits(dir: p.dir, base: p.base, height: p.height) && q.glyphs[0].pos < at && at < q.glyphs[q.glyphs.count - 1].pos
                }) {
                    for g in p.glyphs { put(g, into: around) }
                    p.glyphs = []
                }
            }
        }
        // pieces drawn out of order: join what follows on the same baseline
        func sorted(_ p: [Piece], _ less: (Piece, Piece) -> Bool) -> [Piece] { // stable
            p.enumerated().sorted { less($0.element, $1.element) || (!less($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
        }
        var rows = sorted(pieces.filter { $0.glyphs.contains { !isSpace($0.text) } }) { p, q in
            (jsRound(p.dir.0 * 100), jsRound(p.dir.1 * 100), p.base) < (jsRound(q.dir.0 * 100), jsRound(q.dir.1 * 100), q.base)
        }
        var i = 0
        while i < rows.count {
            var to = i + 1
            while to < rows.count, abs(rows[to].dir.0 - rows[i].dir.0) < 0.01, abs(rows[to].base - rows[to - 1].base) < 0.5 { to += 1 }
            rows.replaceSubrange(i..<to, with: sorted(Array(rows[i..<to])) { $0.glyphs[0].pos < $1.glyphs[0].pos })
            i = to
        }
        var joined: [Piece] = []
        for p in rows {
            if let prev = joined.last, prev.joins(dir: p.dir, base: p.base, height: p.height, at: p.glyphs[0].pos) {
                prev.glyphs += p.glyphs
                prev.order = min(prev.order, p.order)
            } else { joined.append(p) }
        }
        return joined.sorted { $0.order < $1.order }.enumerated().map { finish($0.element, id: $0.offset) }
    }

    private static func finish(_ p: Piece, id: Int) -> Line {
        var glyphs = p.glyphs
        while isSpace(glyphs.last?.text) { glyphs.removeLast() }
        while isSpace(glyphs.first?.text) { glyphs.removeFirst() }
        let dir = p.dir, base = p.base, height = p.height
        var items: [Item] = []
        for (i, g) in glyphs.enumerated() {
            if i > 0 {
                let q = glyphs[i - 1]
                if g.pos - q.end > height * 0.15, !isSpace(q.text), !isSpace(g.text), g.text != "" { items.append(Item(gap: q.end, to: g.pos)) }
            }
            items.append(Item(g))
        }
        let text = string(items.flatMap(\.text))
        let first = glyphs[0], last = glyphs[glyphs.count - 1], font = first.show.font, style = first.show.style
        let point = { (along: Double, up: Double) in CGPoint(x: along * dir.0 - (base + up) * dir.1, y: along * dir.1 + (base + up) * dir.0) }
        // text drawn upside down (a flipped page) has its upper side the other way
        let flip: Double = first.show.m[0] * first.show.m[3] - first.show.m[1] * first.show.m[2] < 0 ? -1 : 1
        let chars = Array(text.unicodeScalars)
        // such codes come from broken ToUnicode maps
        let strange = glyphs.filter { $0.text.map { $0.unicodeScalars.contains { $0.value == 0xFFFD || $0.value <= 8 } } ?? true }.count
        let plain = { chars.filter { c in
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
            default: TextFlow.isWhite(c)
            }
        }.count }
        let locked: EditableLine.Lock? = chars.contains(where: isRightToLeft) ? .rightToLeft
            : glyphs.contains { $0.show.font.unsupported && !$0.labelled } || Double(strange) > Double(glyphs.count) * 0.3 || (strange > 0 && isComplex(text))
                || (glyphs.contains { $0.show.font.guessed && !$0.labelled } && Double(plain()) < Double(chars.count) * 0.7) ? .unreadable : nil
        return Line(items: items, dir: dir, base: base, height: height, pub: EditableLine(
            id: id, text: text,
            quad: [point(first.pos, -0.22 * height * flip), point(last.end, -0.22 * height * flip), point(last.end, 0.85 * height * flip), point(first.pos, 0.85 * height * flip)],
            size: height, font: font.name, family: style.family, bold: style.bold, italic: style.italic, color: first.show.color, locked: locked))
    }

    // MARK: Paragraphs

    private static func flowLine(_ l: Line, _ id: Int) -> TextFlow.Line {
        let glyphs = l.items.filter { !$0.isSpace }.compactMap(\.g), written = glyphs.filter { !$0.show.stream.isDrawnWord }
        let n = l.items.firstIndex(where: \.isSpace) ?? 0
        let host = glyphs.first?.show.stream.host
        let alone = l.pub.locked != nil || glyphs.contains { $0.show.stream.host !== host }
        return TextFlow.Line(
            start: l.start, end: l.end, y: l.base * l.up, height: l.height, text: l.pub.text, first: l.items[n > 0 ? n - 1 : l.items.count - 1].end - l.start,
            direction: [Int(jsRound(l.dir.0 * 100)), Int(jsRound(l.dir.1 * 100)), Int(l.up)],
            // what the system's fonts say about their weight is no part of the paragraph's look
            kind: alone ? "alone\(id)" : "\((written.isEmpty ? glyphs : written).allSatisfy { $0.show.style.bold })")
    }

    private static func hyphenated(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.map { $0 == "\u{AD}" ? "-" : $0 }))
    }

    private static func makeBlocks(_ lines: [Line]) -> [Block] {
        let flow = lines.enumerated().map { flowLine($1, $0) }
        let groups = TextFlow.group(flow).flatMap { ids, right -> [(ids: [Int], right: Double)] in
            let host = lines[ids[0]].first.show.stream.host
            return ids.allSatisfy { lines[$0].first.show.stream.host === host } ? [(ids, right)] : ids.map { ([$0], right) }
        }
        return groups.sorted { $0.ids[0] < $1.ids[0] }.enumerated().map { id, group in
            let own = group.ids.map { lines[$0] }, first = own[0], last = own[own.count - 1], pub = first.pub, up = first.up
            let text = own.reduce("") { s, l in
                let t = hyphenated(l.pub.text)
                return s + (!s.isEmpty && TextFlow.needsSpace(s, t) ? " " : "") + t
            }
            let a = own.map(\.start).min()!, b = own.map(\.end).max()!
            let point = { (along: Double, base: Double) in CGPoint(x: along * first.dir.0 - base * first.dir.1, y: along * first.dir.1 + base * first.dir.0) }
            let low = last.base - 0.22 * last.height * up, high = first.base + 0.85 * first.height * up
            return Block(
                pub: EditableBlock(id: id, text: own.count > 1 ? text : pub.text, lines: group.ids, quad: [point(a, low), point(b, low), point(b, high), point(a, high)],
                                   size: pub.size, font: pub.font, family: pub.family, bold: pub.bold, italic: pub.italic, color: pub.color, locked: pub.locked),
                shape: TextFlow.shape(group.ids.map { flow[$0] }, right: own.count > 1 ? group.right : b))
        }
    }

    private static func oldWords(_ lines: [Line]) -> [OldWord] {
        var out: [OldWord] = []
        for (n, l) in lines.enumerated() {
            var open = false, space: [Item] = []
            for i in l.items {
                if i.isSpace { open = false; space.append(i); continue }
                let text = hyphenated(string(i.text)), k = out.count - 1
                if open, !(text.unicodeScalars.first.map { TextFlow.breaks(out[k].text, $0) } ?? false) {
                    out[k].text.unicodeScalars.append(contentsOf: text.unicodeScalars)
                    out[k].items.append(i)
                    out[k].end = max(out[k].end, i.end)
                    continue
                }
                out.append(OldWord(text: text, items: [i], line: n, start: i.pos, end: i.end, space: space))
                open = true
                space = []
            }
        }
        return out
    }

    // MARK: - Editing

    /// A code of `font` that writes `ch` and is certain to have a glyph.
    private func code(_ font: PDFFontInfo, _ ch: String) -> Int? {
        let codes = font.codes(ch)
        if codes.isEmpty { return nil }
        if let c = codes.first(where: font.seen.contains) { return c }
        if font.complete, let c = codes.first(where: { font.width($0) > 0 }) { return c }
        // a subset font has only the characters the document uses: look for this one on the other pages
        for i in 0..<min(pageCount, 300) where pages[i] == nil {
            _ = read(i)
            if let c = codes.first(where: font.seen.contains) { return c }
        }
        return nil
    }

    fileprivate struct Draw {
        /// where it starts: user space along the line (from the start of the new text), or text space once it has its place
        var x: Double
        var hex: String
        /// natural advance in text space before horizontal scaling
        var advance: Double
        /// resource name, or nil for the operator's own font
        var font: String?
        var rise = 0.0
        /// font size and colour, when they are not the operator's own
        var size: Double?
        var color: String?
        var squeeze = true
    }

    private static func string(_ u: some Sequence<UInt16>) -> String { String(decoding: Array(u), as: UTF16.self) }

    private static func hex(_ raw: some Sequence<UInt8>) -> String {
        "<" + raw.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined() + ">"
    }
    private static func hex(_ code: Int, in font: PDFFontInfo) -> String {
        let h = String(code, radix: 16)
        return "<" + String(repeating: "0", count: max(0, font.bytesPerCode * 2 - h.count)) + h + ">"
    }

    /// The operator that fills with a colour.
    private static func fill(_ color: String) -> String {
        let c = RGB(hex: color)
        return [c.r, c.g, c.b].map { decimal($0) }.joined(separator: " ") + " rg"
    }

    /// What was typed, as it can be drawn.
    private static func clean(_ now: String) throws -> String {
        var out = String.UnicodeScalarView(), last: UInt32 = 0
        for c in now.precomposedStringWithCanonicalMapping.unicodeScalars {
            switch c.value {
            case 9: out.append(" ")
            case 10: if last != 13 { out.append(c) }
            case 13, 0x2028, 0x2029: out.append("\n")
            case ..<32, 127: break
            default: out.append(c)
            }
            last = c.value
        }
        if let c = out.first(where: isRightToLeft) { throw EditTextError.noFont(String(c)) }
        return String(out)
    }

    /// The operators to rewrite, by stream.
    private struct Changes {
        var all: [(stream: Stream, edits: [ContentParser.Edit])] = []
        private var stale = Set<ObjectIdentifier>()

        mutating func add(_ s: Stream, _ range: Range<Int>, _ text: String) {
            let e = ContentParser.Edit(range: range, text: text)
            if let i = all.firstIndex(where: { $0.stream === s }) { all[i].edits.append(e) } else { all.append((s, [e])) }
        }
        /// Takes out what an /ActualText around the operator says, which is no longer true.
        mutating func dropLabels(_ show: Show) {
            for label in show.labels {
                guard let dict = label.dict, stale.insert(ObjectIdentifier(dict)).inserted, let at = dict.at["ActualText"] else { continue }
                add(label.stream, at, "")
            }
        }
        /// Words drawn with a system font are forms, which can't stand inside a text object: they follow the content.
        mutating func add(_ words: [(drawing: WordDrawing, matrix: Matrix)], _ added: AddedFonts) throws {
            if words.isEmpty { return }
            guard let back = inverse(added.host.base) else { throw EditTextError.notEditable }
            var tail = "\nQ"
            for w in words {
                let m = mul(w.matrix, back).map { decimal($0, places: 8) }.joined(separator: " ")
                tail += "\nq \(m) cm /Span <</ActualText \(TextEditSession.textHex(w.drawing.text))>> BDC /\(try added.name(of: w.drawing)) Do EMC Q"
            }
            let end = added.host.bytes.count
            add(added.host, 0..<0, "q")
            add(added.host, end..<end, tail)
        }
    }

    /// Where a drawn word goes in user space; `x` and `rise` as in a placed `Draw`.
    private static func matrix(_ sh: Show, size: Double, x: Double, rise: Double, narrow: Double) -> Matrix {
        let z = size / WordDrawing.size
        return mul([z * sh.th * narrow, 0, 0, z, x, sh.rise + rise], sh.m)
    }

    /// Replaces the text of line `id` (from `lines(page:)`) and returns the new file. `was` guards against editing another
    /// line than the one that was shown. An empty text removes the line. The session can't be used afterwards.
    func replace(page: Int, id: Int, was: String, with now: String) throws -> (data: Data, result: TextEditResult) {
        guard !used, file.pages.indices.contains(page) else { throw EditTextError.changed }
        let data = read(page)
        guard data.lines.indices.contains(id), data.lines[id].pub.text.utf16.elementsEqual(was.utf16) else { throw EditTextError.changed }
        let line = data.lines[id]
        guard line.pub.locked == nil else { throw EditTextError.notEditable }
        if now.unicodeScalars.contains(where: { [10, 13, 0x2028, 0x2029].contains($0.value) }) { throw EditTextError.lineBreak }
        let text = Array(try Self.clean(now).utf16)
        used = true

        let items = line.items
        var from = 0, to = items.count, a = 0, b = text.count
        // a glyph that reads as nothing (a mark drawn apart from its letter) belongs to the glyph before it
        while from < to, a + items[from].text.count <= b, text[a..<a + items[from].text.count].elementsEqual(items[from].text) { a += items[from].text.count; from += 1 }
        while to > from, b - items[to - 1].text.count >= a, text[b - items[to - 1].text.count..<b].elementsEqual(items[to - 1].text) { to -= 1; b -= items[to].text.count }
        while to < items.count, items[to].text.isEmpty { to += 1 }

        // where the new characters go: into the operator of the first glyph they replace, or of the one before
        func findAnchor() -> Glyph {
            // not into a labelled word that stays: its label would no longer be true; nor into a drawn word if there is other text
            let drawn = { (i: Item) in i.g?.show.stream.isDrawnWord ?? false }
            let free = { (i: Item) in i.g.map { $0.show.labels.isEmpty } ?? false && !drawn(i) }
            let old = items[from..<to].filter { $0.g != nil && !$0.isSpace }
            let hit = old.first { !drawn($0) } ?? items[..<from].last(where: free) ?? items[from...].first(where: free)
                ?? old.first ?? items[..<from].last { $0.g != nil } ?? items[from...].first { $0.g != nil }
            return hit!.g!
        }
        var anchor = findAnchor()
        let changed = Self.string(text[a..<b])
        let inFont = changed.unicodeScalars.allSatisfy { $0 == " " || code(anchor.show.font, String($0)) != nil }
        if !inFont || Self.isComplex(changed) || Self.isComplex(Self.string(items[from..<to].flatMap(\.text))) {
            // another font, or letters that join: replace whole words, so that no word is written in two fonts
            while from > 0, !items[from - 1].isSpace { from -= 1; a -= items[from].text.count }
            while to < items.count, !items[to].isSpace { b += items[to].text.count; to += 1 }
            anchor = findAnchor()
        }

        // measure
        let sh = anchor.show
        var spaces: [Double] = []
        for i in items.indices.dropFirst().dropLast() where items[i].isSpace {
            if let p = items[i - 1].g, let q = items[i + 1].g, !items[i - 1].isSpace, !items[i + 1].isSpace { spaces.append(q.pos - p.end) }
        }
        let space = spaces.isEmpty ? 0 : spaces.reduce(0, +) / Double(spaces.count)
        let added = AddedFonts(file: file, stream: sh.stream)
        let (draws, words, width) = try layOut(Self.string(text[a..<b]), sh, space, added)
        for w in words { added.note(w.drawing) }
        let lineStart = line.start, lineEnd = line.end
        let m0 = from < to ? items[from].pos : from > 0 ? items[from - 1].end : lineStart
        let oldEnd = from < to ? items[to - 1].end : m0
        let shift = m0 + width - oldEnd
        let newEnd = to < items.count ? lineEnd + shift : m0 + width
        let limit = max(lineEnd, room(page, data, id))
        var narrow = 1.0
        if newEnd > limit + 0.01 {
            narrow = (limit - lineStart) / (newEnd - lineStart)
            if narrow < Self.narrowest { throw EditTextError.tooLong }
        }
        let place = { (p: Double) in lineStart + (p - lineStart) * narrow }

        // the new place of every glyph of the line; nil: removed
        var target: [ObjectIdentifier: Double?] = [:]
        var affected: [Show] = [], known = Set<ObjectIdentifier>()
        func aim(_ g: Glyph, _ at: Double?) {
            target[ObjectIdentifier(g)] = .some(at)
            if known.insert(ObjectIdentifier(g.show)).inserted { affected.append(g.show) }
        }
        for (i, item) in items.enumerated() {
            guard let g = item.g else { continue }
            let at = i < from ? place(g.pos) : i < to ? nil : place(g.pos + shift)
            aim(g, at)
            for t in g.twins { aim(t, at.map { $0 + (t.pos - g.pos) }) }
        }
        var into: [ObjectIdentifier: [Double]] = [:]
        if !draws.isEmpty || !words.isEmpty {
            for g in [anchor] + anchor.twins.filter({ $0.show.stream === sh.stream && $0.show.font === sh.font && $0.show.size == sh.size }) {
                into[ObjectIdentifier(g.show), default: []].append(place(m0) + (g === anchor ? 0 : g.pos - anchor.pos))
            }
        }

        // rewrite the operators
        var changes = Changes()
        for show in affected {
            let starts = into[ObjectIdentifier(show)] ?? []
            let moved = show.glyphs.contains { g in target[ObjectIdentifier(g)].map { $0.map { abs($0 - g.pos) > 1e-6 } ?? true } ?? false }
            if !moved, narrow == 1, starts.isEmpty { continue }
            changes.add(show.stream, show.op.range, Self.write(show, target, starts.map { (draws, $0) }, narrow))
            // a label stays true when its glyphs only moved
            if !starts.isEmpty || show.glyphs.contains(where: { target[ObjectIdentifier($0)].map { $0 == nil } ?? false }) { changes.dropLabels(show) }
        }
        try changes.add(words.map { ($0.drawing, Self.matrix(sh, size: sh.size, x: (place(m0) + $0.x * narrow - sh.origin) / sh.unit, rise: 0, narrow: narrow)) }, added)
        return try finish(page, changes, added, narrow)
    }

    private func finish(_ page: Int, _ changes: Changes, _ added: AddedFonts, _ narrow: Double) throws -> (data: Data, result: TextEditResult) {
        write(page, changes.all, added)
        guard let out = file.data() else { throw EditTextError.notEditable }
        return (out, TextEditResult(substitute: added.substitute, narrowed: narrow))
    }

    /// Replaces the text of paragraph `id` (from `blocks(page:)`), its look, or both. The words go into lines anew from the
    /// change on; a line break in `now` stays one. The paragraph may grow into free space below it. Like `replace` otherwise.
    func replaceBlock(page: Int, id: Int, was: String, with now: String, look: TextLook = TextLook()) throws -> (data: Data, result: TextEditResult) {
        guard !used, file.pages.indices.contains(page) else { throw EditTextError.changed }
        let data = read(page), all = readBlocks(page)
        guard all.indices.contains(id), all[id].pub.text.utf16.elementsEqual(was.utf16) else { throw EditTextError.changed }
        let block = all[id]
        guard block.pub.locked == nil else { throw EditTextError.notEditable }
        let ids = block.pub.lines, lines = ids.map { data.lines[$0] }, main = lines[0], up = main.up
        let text = try Self.clean(now), restyled = !look.isEmpty
        if lines.count == 1, !restyled {
            let bare = text.unicodeScalars.drop(while: TextFlow.isWhite), empty = bare.isEmpty
            let end = bare.lastIndex { !TextFlow.isWhite($0) } ?? bare.startIndex
            if !bare[..<end].contains("\n") {
                do {
                    return try replace(page: page, id: ids[0], was: was, with: empty ? "" : String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "\n" })))
                } catch EditTextError.tooLong { used = false } // a longer text may take a second line
            }
        }
        let old = Self.oldWords(lines), next = TextFlow.tokens(text)
        let same = TextFlow.match(old.map(\.text), next.map(\.text))
        // a word that an earlier edit drew is drawn again where it goes now
        let kept = same.map { $0 >= 0 && old[$0].isDrawn ? -1 : $0 }
        let glyphs = old.flatMap(\.glyphs)
        let lead = glyphs.first { !$0.show.stream.isDrawnWord } ?? glyphs[0], stream = lead.show.stream
        let ratio = look.size.map { $0 > 0 && $0.isFinite ? $0 / main.height : 1 } ?? 1
        let newFont = look.family != nil || look.bold != nil || look.italic != nil
        let added = AddedFonts(file: file, stream: stream)
        // the few letters that a drawn word's font has are no font to write in
        let ownFont = !newFont && !stream.isDrawnWord
        func style(_ sh: Show, _ drawn: OldWord? = nil) -> WordDrawing.Style? {
            if ownFont, drawn == nil { return nil }
            let was = drawn?.glyphs[0].show.style ?? sh.style
            return .init(family: look.family ?? was.family, bold: look.bold ?? was.bold, italic: look.italic ?? was.italic)
        }

        // the operator each new word goes into: that of the word it replaces, or of one next to it
        func glyph(_ w: OldWord, free: Bool) -> Glyph? {
            w.items.first { i in i.g.map { !i.text.isEmpty && $0.show.stream === stream && !(free && !$0.show.labels.isEmpty) } ?? false }?.g
        }
        let anchors = next.indices.map { j -> Glyph in
            if kept[j] >= 0, let g = glyph(old[kept[j]], free: false) { return g }
            var p = j - 1, q = j + 1
            while p >= 0, kept[p] < 0 { p -= 1 }
            while q < next.count, kept[q] < 0 { q += 1 }
            let from = p < 0 ? 0 : kept[p] + 1, to = q < next.count ? kept[q] : old.count
            var near = from < to ? [old[min(from + (j - p - 1), to - 1)]] : [], d = 1
            while d <= old.count, near.count < 40 {
                for k in [from - d, to + d - 1] where old.indices.contains(k) { near.append(old[k]) }
                d += 1
            }
            return near.lazy.compactMap { glyph($0, free: true) }.first ?? near.lazy.compactMap { glyph($0, free: false) }.first ?? lead
        }

        // measure
        let justified = { (line: Int) in block.shape.align == .justify && line < lines.count - 1 }
        let gaps = old.filter { !$0.space.isEmpty && !justified($0.line) }.map { $0.start - $0.space[0].pos }.sorted()
        var words: [TextFlow.Word] = [], laid: [(draws: [Draw], drawing: WordDrawing?)?] = []
        for (j, w) in next.enumerated() {
            let o = same[j] >= 0 ? old[same[j]] : nil, before = j > 0 && same[j - 1] >= 0 ? old[same[j - 1]] : nil
            let sh = anchors[j].show.scaled(ratio), again = o.flatMap { $0.isDrawn ? $0 : nil }
            var width = o.map { ($0.end - $0.start) * ratio } ?? 0
            if kept[j] < 0 || newFont {
                let color = look.color ?? o?.glyphs.first?.show.color
                let made = try layOut(w.text, sh, 0, added, style: style(sh, again), color: color)
                laid.append((made.draws, made.words.first?.drawing))
                // drawn the same way it is as wide as it was, but for rounding, and that decides about the end of a line
                if again == nil || newFont || abs(width - made.width) > made.width * 0.01 { width = made.width }
                if again == nil || newFont { for w in made.words { added.note(w.drawing) } }
            } else { laid.append(nil) }
            var gap = 0.0
            if let o, let before, same[j] == same[j - 1] + 1, o.line == before.line, !newFont, !justified(o.line) { gap = (o.start - before.end) * ratio } else if !w.glue {
                gap = gaps.isEmpty ? try layOut(" ", sh, 0, added, style: style(sh)).width : gaps[gaps.count >> 1] * ratio
                if gaps.isEmpty, gap == 0 { gap = main.height * 0.25 * ratio }
            }
            words.append(.init(width: width, gap: gap, glue: w.glue, brk: w.brk))
        }

        // the lines before the change stay, and so do those after it once a line starts where one started
        var shape = block.shape
        shape.spacing *= ratio
        if lines.count == 1 { shape.right = max(shape.right, room(page, data, ids[0])) }
        let firsts = lines.indices.map { l in old.firstIndex { $0.line == l } ?? -1 }
        func keep(_ i: Int) -> TextFlow.Placed? {
            guard kept[i] >= 0, let l = firsts.firstIndex(of: kept[i]), ratio == 1, !newFont else { return nil }
            let end = l + 1 < firsts.count ? firsts[l + 1] : old.count, to = i + end - kept[i]
            guard to >= i, to <= next.count else { return nil }
            for j in i..<to where kept[j] != kept[i] + j - i || (j > i && next[j].brk) { return nil }
            let goesOn = to == next.count ? end == old.count : next[to].brk || (end < old.count && kept[to] == end)
            return goesOn ? .init(from: i, to: to, x: old[kept[i]..<end].map(\.start)) : nil
        }
        let h = main.height * ratio, y0 = main.base * up, edge = box(page)
        let taken = lines.map(\.area)
        var whole = Area.none
        for t in taken { whole.add(t.x0, t.y0); whole.add(t.x1, t.y1) }
        let texts = data.lines.indices.filter { !ids.contains($0) }.map { data.lines[$0].area }.filter { o in !taken.contains { $0.overlaps(o) } }
        // a frame or ground around the paragraph holds its new lines too; a rule or marking on it is no obstacle
        let drawings = data.drawn.map { o in (o, on: taken.contains { $0.overlaps(o) }, around: whole.isInside(o)) }
        func fits(_ placed: [TextFlow.Placed], _ s: Double) -> Bool {
            placed.enumerated().allSatisfy { n, l in
                let a = main.area(l.x[0], l.x[l.x.count - 1] + words[l.to - 1].width * s, base: (y0 - Double(n) * shape.spacing) * up, height: h)
                if taken.contains(where: a.isInside) { return true }
                if a.x0 < edge[0] - 0.5 || a.y0 < edge[1] + 6 || a.x1 > edge[2] + 0.5 || a.y1 > edge[3] + 0.5 { return false }
                return !texts.contains(where: a.overlaps) && !drawings.contains { o, on, around in a.overlaps(o) && (around ? !a.isInside(o) : !on) }
            }
        }
        var narrow = 1.0, placed: [TextFlow.Placed] = []
        while !words.isEmpty {
            if narrow < Self.narrowest { throw EditTextError.noRoom }
            let s = narrow
            placed = TextFlow.wrap(words.map { .init(width: $0.width * s, gap: $0.gap * s, glue: $0.glue, brk: $0.brk) }, shape, keep: s == 1 ? keep : { _ in nil })
            let wide = placed.contains { $0.to - $0.from == 1 && words[$0.from].width * s > shape.right - shape.left + 0.5 && !(s == 1 && keep($0.from) != nil) }
            if !wide, fits(placed, s) { break }
            narrow = jsRound((narrow - 0.02) * 100) / 100
        }
        used = true

        // what each operator draws now, in reading order
        var draws: [ObjectIdentifier: [Draw]] = [:], changed = Set<ObjectIdentifier>(), stays = Set<Int>()
        /// Where a place on the page is for an operator: along its text, and above its line.
        func local(_ sh: Show, _ pos: Double, _ base: Double) -> (x: Double, rise: Double) {
            let across = sh.m[3] * main.dir.0 - sh.m[2] * main.dir.1, rise = (base - sh.glyphs[0].base) / across
            let lean = rise * (sh.m[2] * main.dir.0 + sh.m[3] * main.dir.1)
            return ((pos - lean - sh.origin) / sh.unit, abs(rise) < 1e-6 ? 0 : rise)
        }
        func put(_ sh: Show, _ pos: Double, _ base: Double, _ d: Draw) {
            let at = local(sh, pos, base)
            var d = d
            d.x = at.x
            d.rise += at.rise
            d.size = ratio == 1 ? nil : sh.size * ratio
            d.color = look.color
            draws[ObjectIdentifier(sh), default: []].append(d)
        }
        func put(_ g: Glyph, _ pos: Double, _ base: Double) {
            for t in [g] + g.twins {
                let sh = t.show, w = sh.th == 0 ? 0 : t.w / sh.th, spacing = w - sh.font.width(t.code) * sh.size
                put(sh, pos + (t.pos - g.pos) * ratio, base + (t.base - g.base) * ratio, Draw(x: 0, hex: Self.hex(t.raw), advance: w + (ratio - 1) * (w - spacing)))
            }
        }
        func gone(_ w: OldWord) { for g in w.glyphs { for t in [g] + g.twins { changed.insert(ObjectIdentifier(t.show)) } } }
        /// Words for `WordDrawing`; those that follow each other without a space are drawn as one.
        var drawn: [(text: String, like: WordDrawing, sh: Show, x: Double, base: Double)] = []
        for (n, l) in placed.enumerated() {
            let base = (y0 - Double(n) * shape.spacing) * up
            for j in l.from..<l.to {
                let x = l.x[j - l.from], o = kept[j] >= 0 ? old[kept[j]] : nil, first = j == l.from
                // the space before it: the one that was there, or a new one
                if !first {
                    let end = l.x[j - 1 - l.from] + words[j - 1].width * narrow
                    let spaces = o != nil && kept[j - 1] == kept[j] - 1 && !newFont ? o!.space.filter { $0.g != nil } : []
                    if let o, !spaces.isEmpty {
                        let s0 = o.space[0].pos, k = (x - end) / max(1e-6, o.start - s0)
                        for i in spaces { put(i.g!, end + (i.pos - s0) * k, base) }
                    } else if !next[j].glue {
                        let sh = (laid[j - 1] == nil ? old[kept[j - 1]].glyphs.last : nil)?.show ?? anchors[j - 1].show, f = sh.font
                        if ownFont, let c = code(f, " ") {
                            put(sh, end, base, Draw(x: 0, hex: Self.hex(c, in: f), advance: f.width(c) * sh.size * ratio + sh.tc + (f.bytesPerCode == 1 && c == 32 ? sh.tw : 0)))
                        }
                    }
                }
                guard let made = laid[j] else {
                    for g in o!.glyphs { put(g, x + (g.pos - o!.start) * ratio * narrow, base) }
                    stays.insert(kept[j])
                    continue
                }
                let g = anchors[j]
                if let d = made.drawing {
                    if !first, next[j].glue, let last = drawn.last, laid[j - 1]?.drawing != nil, last.sh === g.show, last.like.looks(like: d) {
                        drawn[drawn.count - 1].text += d.text
                    } else { drawn.append((d.text, d, g.show, x, base)) }
                    continue
                }
                for t in [g] + g.twins.filter({ $0.show.stream === stream && $0.show.font === g.show.font && $0.show.size == g.show.size }) {
                    changed.insert(ObjectIdentifier(t.show))
                    for d in made.draws { put(t.show, x + d.x * narrow + (t.pos - g.pos), base + (t.base - g.base), d) }
                }
            }
        }
        for (i, w) in old.enumerated() where !stays.contains(i) { gone(w) }

        // rewrite the operators
        var changes = Changes(), mine = Set<ObjectIdentifier>(), shows: [Show] = [], known = Set<ObjectIdentifier>()
        for g in lines.flatMap({ $0.items.compactMap(\.g) }).flatMap({ [$0] + $0.twins }) {
            mine.insert(ObjectIdentifier(g))
            if known.insert(ObjectIdentifier(g.show)).inserted { shows.append(g.show) }
        }
        for sh in shows {
            let l = draws[ObjectIdentifier(sh)] ?? [], own = sh.glyphs.filter { mine.contains(ObjectIdentifier($0)) }
            let local = { (g: Glyph) in (g.pos - sh.origin) / sh.unit }
            let isChanged = changed.contains(ObjectIdentifier(sh))
            if !restyled, narrow == 1, !isChanged, l.count == own.count, zip(own, l).allSatisfy({ $1.rise == 0 && abs($1.x - local($0)) < 1e-4 }) { continue }
            // glyphs of the operator that are not part of the paragraph stay; spaces at the end of a line go
            let rest = sh.glyphs.filter { !mine.contains(ObjectIdentifier($0)) && !Self.isSpace($0.text) }
                .map { Draw(x: local($0), hex: Self.hex($0.raw), advance: $0.w / sh.th, squeeze: false) }
            let isBefore = { (d: Draw) in (d.x - local(own[0])) * (sh.unit < 0 ? -1 : 1) < 0 }
            changes.add(sh.stream, sh.op.range, Self.emit(sh, rest.filter(isBefore) + l + rest.filter { !isBefore($0) }, narrow))
            if isChanged { changes.dropLabels(sh) }
        }
        try changes.add(drawn.map { w in
            let at = local(w.sh, w.x, w.base)
            return (try WordDrawing(w.text, w.like.style, color: w.like.color), Self.matrix(w.sh, size: w.sh.size * ratio, x: at.x, rise: at.rise, narrow: narrow))
        }, added)
        return try finish(page, changes, added, narrow)
    }

    /// The visible part of a page: left, bottom, right, top.
    private func box(_ page: Int) -> [Double] {
        let n = file.pages[page]
        let box = (file.inherited("/CropBox", page: n) ?? file.inherited("/MediaBox", page: n))?.items?.map { file.resolve($0)?.number ?? 0 } ?? []
        return box.count == 4 ? box : [0, 0, 612, 792]
    }

    /// How far along its direction a line may reach: up to the text next to it, or a right margin like the left one.
    private func room(_ page: Int, _ data: PageData, _ id: Int) -> Double {
        let line = data.lines[id], r = box(page)
        let side = [(r[0], r[1]), (r[2], r[1]), (r[0], r[3]), (r[2], r[3])].map { $0.0 * line.dir.0 + $0.1 * line.dir.1 }
        let low = side.min()!, high = side.max()!
        let same = data.lines.indices.filter { abs(data.lines[$0].dir.0 - line.dir.0) < 0.01 && abs(data.lines[$0].dir.1 - line.dir.1) < 0.01 }
        let margin = max(0, same.map { data.lines[$0].start }.min()! - low)
        var limit = max(high - margin, same.map { data.lines[$0].end }.filter { $0 <= high }.max() ?? -.infinity)
        for i in same where i != id {
            let l = data.lines[i]
            if l.start >= line.end - 0.01, l.base < line.base + line.height * 0.9, l.base + l.height * 0.9 > line.base { limit = min(limit, l.start - line.height * 0.5) }
        }
        return limit
    }

    fileprivate struct Word { let x: Double; let drawing: WordDrawing }

    /// Lays out new text from position 0 along the line, in user space. With a `style` it is not written in the operator's
    /// own font.
    private func layOut(_ text: String, _ sh: Show, _ space: Double, _ added: AddedFonts, style: WordDrawing.Style? = nil, color: String? = nil) throws -> (draws: [Draw], words: [Word], width: Double) {
        var draws: [Draw] = [], words: [Word] = [], x = 0.0
        let k = sh.th * sh.unit
        let own = style == nil, look = style ?? sh.style
        let blank = own && text.contains(" ") ? code(sh.font, " ") : nil
        // word by word: a word with a character the font lacks is written in the other font as a whole
        for (i, part) in text.unicodeScalars.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if i > 0 {
                let natural = blank.map { sh.font.width($0) * sh.size + sh.tc + (sh.font.bytesPerCode == 1 && $0 == 32 ? sh.tw : 0) } ?? 0.25 * sh.size
                if let blank { draws.append(Draw(x: x, hex: Self.hex(blank, in: sh.font), advance: natural)) }
                x += space > 0 ? space + sh.tc * k : natural * k
            }
            if part.isEmpty { continue }
            let word = String(part), codes = part.map { own ? code(sh.font, String($0)) : nil }
            if !Self.isComplex(word), !codes.contains(nil) {
                for case let c? in codes {
                    let advance = sh.font.width(c) * sh.size + sh.tc
                    draws.append(Draw(x: x, hex: Self.hex(c, in: sh.font), advance: advance))
                    x += advance * k
                }
            } else if !Self.isComplex(word), StandardFonts.covers(word) {
                let standard = StandardFonts.name(family: look.family, bold: look.bold, italic: look.italic), name = added.standard(standard)
                for c in part {
                    let code = StandardFonts.glyphs[c.value]!.code
                    let advance = StandardFonts.width(String(c), in: standard) * abs(sh.size) * (sh.size < 0 ? -1 : 1) + sh.tc
                    draws.append(Draw(x: x, hex: "<" + (code < 16 ? "0" : "") + String(code, radix: 16, uppercase: true) + ">", advance: advance, font: name))
                    x += advance * k
                }
            } else {
                let drawing = try WordDrawing(word, look, color: color ?? sh.color)
                words.append(Word(x: x, drawing: drawing))
                x += (drawing.width / WordDrawing.size * sh.size + sh.tc) * k
            }
        }
        if !draws.isEmpty || !words.isEmpty, !(text.unicodeScalars.last.map { TextFlow.isWhite($0) } ?? false) { x -= sh.tc * k } // spacing after the last character is not part of the line
        return (draws, words, x)
    }

    // MARK: Writing

    private static func textHex(_ s: String) -> String {
        "<FEFF" + s.utf16.map { let h = String($0, radix: 16, uppercase: true); return String(repeating: "0", count: 4 - h.count) + h }.joined() + ">"
    }

    private static func escaped(_ name: String) -> String {
        name.unicodeScalars.map { c in
            let v = c.value
            if (48...57).contains(v) || (65...90).contains(v) || (97...122).contains(v) || "_.+-*".unicodeScalars.contains(c) { return String(c) }
            return "#" + (v < 16 ? "0" : "") + String(v, radix: 16)
        }.joined()
    }

    /// The operator with its glyphs at their new places. It ends where the original ended.
    private static func write(_ sh: Show, _ target: [ObjectIdentifier: Double?], _ added: [(draws: [Draw], from: Double)], _ narrow: Double) -> String {
        let origin = sh.origin
        let local = { (pos: Double) in (pos - origin) / sh.unit }
        var all: [Draw] = []
        for g in sh.glyphs {
            let t = target[ObjectIdentifier(g)]
            if case .some(.none) = t { continue }
            all.append(Draw(x: local((t ?? nil) ?? g.pos), hex: hex(g.raw), advance: g.w / sh.th, squeeze: t != nil))
        }
        for (draws, from) in added { for var d in draws { d.x = local(from + d.x * narrow); all.append(d) } }
        let sign: Double = sh.unit < 0 ? -1 : 1
        return emit(sh, all.enumerated().sorted { ($0.element.x * sign, $0.offset) < ($1.element.x * sign, $1.offset) }.map(\.element), narrow)
    }

    /// An operator that draws `all`, each at its `x` in text space, and ends where `sh` ended.
    private static func emit(_ sh: Show, _ all: [Draw], _ narrow: Double) -> String {
        var out = "", arr = "", font: String?, rise = 0.0, th = sh.th, x = 0.0, size = sh.size, color: String?
        func flush() { if !arr.isEmpty { out += "[\(arr)] TJ "; arr = "" } }
        func gap(_ to: Double) {
            let n = -((to - x) * 1000) / (size * th)
            if abs(n) > 0.05 { arr += decimal(n) + " "; x -= jsRound(n * 1e4) / 1e4 / 1000 * size * th }
        }
        func state(_ nextFont: String?, _ nextRise: Double, _ nextTh: Double, _ nextSize: Double, _ nextColor: String?) {
            if nextFont != font || nextSize != size { flush(); out += "/\(nextFont ?? escaped(sh.fontName)) \(decimal(nextSize)) Tf "; font = nextFont; size = nextSize }
            if nextColor != color { flush(); out += "\(nextColor.map(fill) ?? sh.paint) "; color = nextColor }
            if nextRise != rise { flush(); out += "\(decimal(sh.rise + nextRise)) Ts "; rise = nextRise }
            if nextTh != th { flush(); out += "\(decimal(nextTh * 100)) Tz "; th = nextTh }
        }
        for d in all {
            state(d.font, d.rise, d.squeeze ? sh.th * narrow : sh.th, d.size ?? sh.size, d.color)
            gap(d.x)
            arr += d.hex
            x += d.advance * th
        }
        state(nil, 0, sh.th, sh.size, nil)
        gap(sh.advance)
        flush()
        while out.hasSuffix(" ") { out.removeLast() }
        let before = sh.op.op == "'" ? "T* " : sh.op.op == "\"" ? "\(decimal(sh.op.num(0))) Tw \(decimal(sh.op.num(1))) Tc T* " : ""
        return before + (out.isEmpty ? "[] TJ" : out)
    }

    private func write(_ page: Int, _ all: [(stream: Stream, edits: [ContentParser.Edit])], _ added: AddedFonts) {
        // deepest forms first: a changed form is written as a copy, which its parent then draws instead of the original
        var all = all, renames: [ObjectIdentifier: [(String, PDFNode)]] = [:]
        while let i = all.indices.max(by: { (all[$0].stream.depth, -$0) < (all[$1].stream.depth, -$1) }) {
            let (stream, edits) = all.remove(at: i)
            let content = ContentParser.splice(stream.bytes, edits), ops = ContentParser.parse(content), bytes = PDFFilters.deflate(content)
            func draw(_ via: ContentOp, in parent: Stream, _ text: String) {
                let e = ContentParser.Edit(range: via.range, text: text)
                if let j = all.firstIndex(where: { $0.stream === parent }) { all[j].edits.append(e) } else { all.append((parent, [e])) }
            }
            if stream.isDrawnWord, let parent = stream.parent, let via = stream.via, !ops.contains(where: { $0.args.contains(where: \.isText) }) {
                draw(via.op, in: parent, "")
                continue
            }
            var resources = extended(stream.resources, ["/Font": stream === added.stream ? added.fonts : [],
                                                        "/XObject": (renames[ObjectIdentifier(stream)] ?? []) + (stream === added.host ? added.forms : [])])
            // words that are drawn no more must not stay behind in the file
            let shown = Set(ops.filter { $0.op == "Do" }.compactMap { $0.args.first?.name })
            if let known = resources ?? stream.resources, let list = file.resolve(known["/XObject"])?.entries {
                let rest = list.filter { !$0.0.hasPrefix("/" + Self.wordPrefix) || shown.contains(String($0.0.dropFirst())) }
                if rest.count < list.count {
                    var node = PDFNode.dict(known.entries ?? [])
                    node.set("/XObject", .dict(rest))
                    resources = node
                }
            }
            guard let parent = stream.parent, let via = stream.via else {
                let n = file.pages[page]
                guard var node = file.object(n)?.node else { continue }
                node.set("/Contents", file.add(.dict([("/Filter", .raw("/FlateDecode"))]), stream: bytes))
                if let resources { node.set("/Resources", resources) }
                file.set(n, node)
                continue
            }
            var node = PDFNode.dict([("/Filter", .raw("/FlateDecode"))] + (file.object(via.form)?.node.entries ?? []).filter { !["/Filter", "/DecodeParms", "/Length"].contains($0.0) })
            if let resources { node.set("/Resources", resources) }
            // a drawn word is cut off around its letters, which may have moved now
            if stream.isDrawnWord { node.set("/BBox", WordDrawing.everywhere) }
            var names = renames[ObjectIdentifier(parent)] ?? []
            let taken = file.resolve(parent.resources?.entry(named: "XObject"))
            var k = names.count
            let prefix = stream.isDrawnWord ? Self.wordPrefix : "PSX"
            while taken?.entry(named: "\(prefix)\(k)") != nil || (added.forms + names).contains(where: { $0.0 == "/\(prefix)\(k)" }) { k += 1 }
            names.append(("/\(prefix)\(k)", file.add(node, stream: bytes)))
            renames[ObjectIdentifier(parent)] = names
            draw(via.op, in: parent, "/\(prefix)\(k) Do")
        }
    }

    /// The resources with entries added, as a copy: the original may be shared with other pages.
    private func extended(_ resources: PDFNode?, _ extra: [String: [(String, PDFNode)]]) -> PDFNode? {
        if extra.values.allSatisfy(\.isEmpty) { return nil }
        var out = PDFNode.dict(resources?.entries ?? [])
        for (kind, add) in extra where !add.isEmpty {
            out.set(kind, .dict((file.resolve(out[kind])?.entries ?? []) + add))
        }
        return out
    }

    /// Fonts and drawn words added for characters the line's own font lacks.
    private final class AddedFonts {
        /// where the operators are that use the fonts, and where the drawn words go
        let stream: Stream, host: Stream
        private(set) var fonts: [(String, PDFNode)] = []
        private(set) var forms: [(String, PDFNode)] = []
        private var drawn: [(word: WordDrawing, name: String)] = []
        private var names: [String] = []
        private var standards: [String: String] = [:]
        private let file: PDFFile
        init(file: PDFFile, stream: Stream) { self.file = file; self.stream = stream; host = stream.host }

        var substitute: String? { names.isEmpty ? nil : names.joined(separator: ", ") }

        private func free(_ prefix: String, _ kind: String, _ from: Int, in stream: Stream) -> String {
            let taken = file.resolve(stream.resources?.entry(named: kind))
            var i = from
            while taken?.entry(named: "\(prefix)\(i)") != nil { i += 1 }
            return "\(prefix)\(i)"
        }

        func standard(_ font: String) -> String {
            if let name = standards[font] { return name }
            let name = free("PSE", "Font", fonts.count, in: stream)
            fonts.append(("/" + name, file.add(.dict([("/Type", .raw("/Font")), ("/Subtype", .raw("/Type1")), ("/BaseFont", .raw("/" + font)), ("/Encoding", .raw("/WinAnsiEncoding"))]))))
            standards[font] = name
            names.append(font)
            return name
        }

        /// Counts the fonts of a new word among those that were added.
        func note(_ d: WordDrawing) { for f in d.fonts where !names.contains(f) { names.append(f) } }

        func name(of d: WordDrawing) throws -> String {
            if let known = drawn.first(where: { $0.word.isSame(as: d) }) { return known.name }
            guard let form = d.add(to: file) else { throw EditTextError.noFont(d.text) }
            var i = forms.count
            var name = free(TextEditSession.wordPrefix, "XObject", i, in: host)
            while forms.contains(where: { $0.0 == "/" + name }) { i += 1; name = free(TextEditSession.wordPrefix, "XObject", i, in: host) }
            forms.append(("/" + name, form))
            drawn.append((d, name))
            return name
        }
    }
}
