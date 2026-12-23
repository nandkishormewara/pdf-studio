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

/// What a change of text needed.
public struct TextEditResult: Equatable, Sendable {
    /// the font used for characters the line's own font lacks
    public let substitute: String?
    /// less than 1 when the line was narrowed to stay on the page or clear of the text next to it
    public let narrowed: Double
}

public enum EditTextError: Error, Equatable, LocalizedError {
    case tooLong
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

/// Editing the text that is already in a PDF, one line at a time. The same steps as the web's editText.ts, which explains
/// them; both write the same page content (mobile/shared/edit-text.json).
///
/// 1. A page's content stream (and the form XObjects it draws) is read into glyphs with their place on the page.
/// 2. Glyphs on one baseline that follow each other make a line, whatever pieces the file draws it in.
/// 3. An edit keeps the glyphs that stay the same at both ends of the line. Only what changed in between is written anew,
///    in the same font when it has the characters, otherwise as whole words in a standard font of the same kind. Words the
///    standard fonts can't write are drawn by `WordDrawing` with the system's fonts.
/// 4. Each text operator that is affected is replaced by one that draws its remaining glyphs where they belong now and
///    leaves the text position as it was, so nothing else on the page moves. All other bytes stay the same.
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
        let via: (op: ContentOp, form: Int)?
        init(bytes: [UInt8], resources: PDFNode?, base: Matrix, parent: Stream? = nil, via: (op: ContentOp, form: Int)? = nil) {
            self.bytes = bytes; self.resources = resources; self.base = base; self.parent = parent; self.via = via
            ops = ContentParser.parse(bytes)
        }
        var depth: Int { parent.map { $0.depth + 1 } ?? 0 }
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
        /// marked content around it that says with /ActualText how it reads
        let labels: [Label]
        init(stream: Stream, op: ContentOp, font: PDFFontInfo, fontName: String, size: Double, tc: Double, tw: Double, th: Double, rise: Double, m: Matrix, color: String, labels: [Label]) {
            self.stream = stream; self.op = op; self.font = font; self.fontName = fontName; self.size = size; self.tc = tc; self.tw = tw
            self.th = th; self.rise = rise; self.m = m; self.color = color; self.labels = labels
            unit = hypot(m[0], m[1]) * (size < 0 ? -1 : 1)
        }
        var height: Double { abs(size) * hypot(m[2], m[3]) }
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
    }

    private struct PageData { let shows: [Show]; let lines: [Line] }

    /// Text narrower than this share of its natural width is no longer accepted.
    private static let narrowest = 0.8

    private let file: PDFFile
    private var pages: [Int: PageData] = [:]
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

    fileprivate static func isWhite(_ c: UInt32) -> Bool {
        (9...13).contains(c) || c == 32 || c == 0xA0 || c == 0x1680 || (0x2000...0x200A).contains(c) || c == 0x2028 || c == 0x2029 || c == 0x202F || c == 0x205F || c == 0x3000 || c == 0xFEFF
    }
    fileprivate static func isSpace(_ s: String?) -> Bool {
        guard let s, !s.isEmpty else { return false }
        return s.unicodeScalars.allSatisfy { isWhite($0.value) }
    }
    /// Devanagari, or letters with marks: they join or move when drawn.
    fileprivate static func isComplex(_ s: String) -> Bool {
        s.unicodeScalars.contains { c in
            if (0x900...0x97F).contains(c.value) && c.value != 0x964 && c.value != 0x965 || (0xA8E0...0xA8FF).contains(c.value) || (0x11B00...0x11B09).contains(c.value) { return true }
            switch c.properties.generalCategory { case .nonspacingMark, .spacingMark, .enclosingMark: return true; default: return false }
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
        let shows = shows(of: index)
        let data = PageData(shows: shows, lines: Self.makeLines(shows))
        pages[index] = data
        return data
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

    private func shows(of page: Int) -> [Show] {
        var bytes: [UInt8] = []
        for n in contents(of: page) { bytes += file.content(n) ?? []; bytes.append(10) }
        var out: [Show] = []
        let identity: Matrix = [1, 0, 0, 1, 0, 0]
        walk(Stream(bytes: bytes, resources: file.inherited("/Resources", page: file.pages[page]), base: identity), "#000000", &out, 0, [])
        return out
    }

    private func walk(_ stream: Stream, _ color0: String, _ out: inout [Show], _ depth: Int, _ outer: [Label]) {
        struct State {
            var ctm: Matrix, font: PDFFontInfo? = nil, fontName = "", size = 0.0, tc = 0.0, tw = 0.0, th = 1.0, tl = 0.0, rise = 0.0, mode = 0.0, color: String
        }
        var s = State(ctm: stream.base, color: color0), stack: [State] = []
        var tm: Matrix = [1, 0, 0, 1, 0, 0], tlm = tm
        var marked: [Label] = []
        func move(_ x: Double, _ y: Double) { tlm = mul([1, 0, 0, 1, x, y], tlm); tm = tlm }
        func hex(_ r: Double, _ g: Double, _ b: Double) -> String {
            "#" + [r, g, b].map { c in let v = Int(jsRound(min(1, max(0, c)) * 255)); return (v < 16 ? "0" : "") + String(v, radix: 16) }.joined()
        }
        func show(_ op: ContentOp, _ items: some Sequence<Operand>) {
            guard let font = s.font else { return }
            let sh = Show(stream: stream, op: op, font: font, fontName: s.fontName, size: s.size, tc: s.tc, tw: s.tw, th: s.th, rise: s.rise,
                          m: mul(tm, s.ctm), color: s.color, labels: (outer + marked).filter { $0.dict != nil })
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
            case "g": s.color = hex(v(0), v(0), v(0))
            case "rg": s.color = hex(v(0), v(1), v(2))
            case "k": let k = 1 - v(3); s.color = hex((1 - v(0)) * k, (1 - v(1)) * k, (1 - v(2)) * k)
            case "cs": s.color = "#000000"
            case "sc", "scn":
                let c = op.args.filter { $0.number != nil }.count
                if c == 1 { s.color = hex(v(0), v(0), v(0)) } else if c == 3 { s.color = hex(v(0), v(1), v(2)) }
            case "BMC": marked.append(Label(stream: stream, dict: nil))
            case "BDC":
                var dict: ContentDict?
                if op.args.count > 1, case .dict(let d) = op.args[1], d.values["ActualText"] != nil { dict = d }
                marked.append(Label(stream: stream, dict: dict))
            case "EMC": _ = marked.popLast()
            case "Do":
                guard depth <= 8, let name = op.args.first?.name, let n = file.resolve(stream.resources?.entry(named: "XObject"))?.entry(named: name)?.reference,
                      let form = file.object(n), file.resolve(form.node["/Subtype"])?.name == "Form", let bytes = file.content(n) else { break }
                let matrix = file.resolve(form.node["/Matrix"])?.items?.map { file.resolve($0)?.number ?? 0 }
                let own = file.resolve(form.node["/Resources"])
                walk(Stream(bytes: bytes, resources: own ?? stream.resources, base: matrix.flatMap { $0.count == 6 ? mul($0, s.ctm) : nil } ?? s.ctm, parent: stream, via: (op, n)),
                     s.color, &out, depth + 1, outer + marked)
            default: break
            }
        }
    }

    // MARK: Lines

    private static func labelText(_ o: Operand?) -> String {
        guard case .str(let b)? = o else { return "" }
        if b.starts(with: [0xFE, 0xFF]) { return String(decoding: stride(from: 2, to: b.count - 1, by: 2).map { UInt16(b[$0]) << 8 | UInt16(b[$0 + 1]) }, as: UTF16.self) }
        return String(String.UnicodeScalarView(b.map { Unicode.Scalar($0) }))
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
            if label.unicodeScalars.contains(where: { isWhite($0.value) }) || glyphs.contains(where: { abs($0.base - first.base) > height * 0.6 }) { continue }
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
        func joins(dir q: (Double, Double), base qb: Double, height qh: Double, at pos: Double) -> Bool {
            let h = min(height, qh), gap = pos - glyphs[glyphs.count - 1].end
            return abs(dir.0 - q.0) < 0.01 && abs(dir.1 - q.1) < 0.01 && abs(base - qb) < h * 0.1 && max(height, qh) < h * 1.6 && gap > -h * 0.5 && gap < h * 1.2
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
        let text = String(decoding: items.flatMap(\.text), as: UTF16.self)
        let first = glyphs[0], last = glyphs[glyphs.count - 1], font = first.show.font
        let point = { (along: Double, up: Double) in CGPoint(x: along * dir.0 - (base + up) * dir.1, y: along * dir.1 + (base + up) * dir.0) }
        // text drawn upside down (a flipped page) has its upper side the other way
        let flip: Double = first.show.m[0] * first.show.m[3] - first.show.m[1] * first.show.m[2] < 0 ? -1 : 1
        let chars = Array(text.unicodeScalars)
        // such codes come from broken ToUnicode maps
        let strange = glyphs.filter { $0.text.map { $0.unicodeScalars.contains { $0.value == 0xFFFD || $0.value <= 8 } } ?? true }.count
        let plain = { chars.filter { c in
            switch c.properties.generalCategory {
            case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter, .decimalNumber, .letterNumber, .otherNumber: true
            default: isWhite(c.value)
            }
        }.count }
        let locked: EditableLine.Lock? = chars.contains(where: isRightToLeft) ? .rightToLeft
            : glyphs.contains { $0.show.font.unsupported && !$0.labelled } || Double(strange) > Double(glyphs.count) * 0.3 || (strange > 0 && isComplex(text))
                || (glyphs.contains { $0.show.font.guessed && !$0.labelled } && Double(plain()) < Double(chars.count) * 0.7) ? .unreadable : nil
        return Line(items: items, dir: dir, base: base, height: height, pub: EditableLine(
            id: id, text: text,
            quad: [point(first.pos, -0.22 * height * flip), point(last.end, -0.22 * height * flip), point(last.end, 0.85 * height * flip), point(first.pos, 0.85 * height * flip)],
            size: height, font: font.name, family: font.family, bold: font.bold, italic: font.italic, color: first.show.color, locked: locked))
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
        /// where it starts: user space along the line (from the start of the new text)
        var x: Double
        var hex: String
        /// natural advance in text space before horizontal scaling
        var advance: Double
        /// resource name, or nil for the operator's own font
        var font: String?
        var squeeze = true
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
        var clean = String.UnicodeScalarView()
        for c in now.precomposedStringWithCanonicalMapping.unicodeScalars {
            if c.value == 9 { clean.append(" ") } else if c.value >= 32, c.value != 127 { clean.append(c) }
        }
        if let c = clean.first(where: Self.isRightToLeft) { throw EditTextError.noFont(String(c)) }
        let text = Array(String(clean).utf16)
        used = true

        let items = line.items
        var from = 0, to = items.count, a = 0, b = text.count
        // a glyph that reads as nothing (a mark drawn apart from its letter) belongs to the glyph before it
        while from < to, a + items[from].text.count <= b, text[a..<a + items[from].text.count].elementsEqual(items[from].text) { a += items[from].text.count; from += 1 }
        while to > from, b - items[to - 1].text.count >= a, text[b - items[to - 1].text.count..<b].elementsEqual(items[to - 1].text) { to -= 1; b -= items[to].text.count }
        while to < items.count, items[to].text.isEmpty { to += 1 }

        // where the new characters go: into the operator of the first glyph they replace, or of the one before
        func findAnchor() -> Glyph {
            // not into a labelled word that stays: its label would no longer be true
            let free = { (i: Item) in i.g.map { $0.show.labels.isEmpty } ?? false }
            let hit = items[from..<to].first { $0.g != nil && !$0.isSpace } ?? items[..<from].last(where: free) ?? items[from...].first(where: free)
                ?? items[..<from].last { $0.g != nil } ?? items[from...].first { $0.g != nil }
            return hit!.g!
        }
        var anchor = findAnchor()
        func string(_ u: some Sequence<UInt16>) -> String { String(decoding: Array(u), as: UTF16.self) }
        let changed = string(text[a..<b])
        let inFont = changed.unicodeScalars.allSatisfy { $0 == " " || code(anchor.show.font, String($0)) != nil }
        if !inFont || Self.isComplex(changed) || Self.isComplex(string(items[from..<to].flatMap(\.text))) {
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
        let (draws, words, width) = try layOut(string(text[a..<b]), sh, space, added)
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
        var edits: [(stream: Stream, edits: [ContentParser.Edit])] = []
        func edit(_ s: Stream, _ e: ContentParser.Edit) {
            if let i = edits.firstIndex(where: { $0.stream === s }) { edits[i].edits.append(e) } else { edits.append((s, [e])) }
        }
        var stale = Set<ObjectIdentifier>()
        for show in affected {
            let starts = into[ObjectIdentifier(show)] ?? []
            let moved = show.glyphs.contains { g in target[ObjectIdentifier(g)].map { $0.map { abs($0 - g.pos) > 1e-6 } ?? true } ?? false }
            if !moved, narrow == 1, starts.isEmpty { continue }
            edit(show.stream, .init(range: show.op.range, text: Self.write(show, target, starts.map { (draws, $0) }, narrow)))
            // a label stays true when its glyphs only moved
            guard !starts.isEmpty || show.glyphs.contains(where: { target[ObjectIdentifier($0)].map { $0 == nil } ?? false }) else { continue }
            for label in show.labels {
                guard let dict = label.dict, stale.insert(ObjectIdentifier(dict)).inserted, let at = dict.at["ActualText"] else { continue }
                edit(label.stream, .init(range: at, text: ""))
            }
        }
        if !words.isEmpty {
            // words drawn with a system font are forms, which can't stand inside a text object: they follow the content
            guard let back = inverse(sh.stream.base) else { throw EditTextError.notEditable }
            let origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit
            var tail = "\nQ"
            for w in words {
                let z = sh.size / WordDrawing.size, x = (place(m0) + w.x * narrow - origin) / sh.unit
                let m = mul(mul([z * sh.th * narrow, 0, 0, z, x, sh.rise], sh.m), back)
                tail += "\nq \(m.map { decimal($0, places: 8) }.joined(separator: " ")) cm /Span <</ActualText \(Self.textHex(w.text))>> BDC /\(w.name) Do EMC Q"
            }
            edit(sh.stream, .init(range: 0..<0, text: "q"))
            edit(sh.stream, .init(range: sh.stream.bytes.count..<sh.stream.bytes.count, text: tail))
        }
        write(page, edits, added)
        guard let out = file.data() else { throw EditTextError.notEditable }
        return (out, TextEditResult(substitute: added.substitute, narrowed: narrow))
    }

    /// How far along its direction a line may reach: up to the text next to it, or a right margin like the left one.
    private func room(_ page: Int, _ data: PageData, _ id: Int) -> Double {
        let line = data.lines[id], n = file.pages[page]
        let box = (file.inherited("/CropBox", page: n) ?? file.inherited("/MediaBox", page: n))?.items?.map { file.resolve($0)?.number ?? 0 } ?? []
        let r = box.count == 4 ? box : [0, 0, 612, 792]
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

    fileprivate struct Word { let x: Double; let text: String; let name: String }

    /// Lays out new text from position 0 along the line, in user space.
    private func layOut(_ text: String, _ sh: Show, _ space: Double, _ added: AddedFonts) throws -> (draws: [Draw], words: [Word], width: Double) {
        var draws: [Draw] = [], words: [Word] = [], x = 0.0
        let k = sh.th * sh.unit
        let blank = text.contains(" ") ? code(sh.font, " ") : nil
        let hex = { (c: Int) -> String in
            let h = String(c, radix: 16), n = sh.font.bytesPerCode * 2
            return "<" + String(repeating: "0", count: max(0, n - h.count)) + h + ">"
        }
        // word by word: a word with a character the font lacks is written in the other font as a whole
        for (i, part) in text.unicodeScalars.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
            if i > 0 {
                let natural = blank.map { sh.font.width($0) * sh.size + sh.tc + (sh.font.bytesPerCode == 1 && $0 == 32 ? sh.tw : 0) } ?? 0.25 * sh.size
                if let blank { draws.append(Draw(x: x, hex: hex(blank), advance: natural)) }
                x += space > 0 ? space + sh.tc * k : natural * k
            }
            if part.isEmpty { continue }
            let word = String(part), codes = part.map { code(sh.font, String($0)) }
            if !Self.isComplex(word), !codes.contains(nil) {
                for case let c? in codes {
                    let advance = sh.font.width(c) * sh.size + sh.tc
                    draws.append(Draw(x: x, hex: hex(c), advance: advance))
                    x += advance * k
                }
            } else if !Self.isComplex(word), StandardFonts.covers(word) {
                let standard = StandardFonts.name(family: sh.font.family, bold: sh.font.bold, italic: sh.font.italic), name = added.standard(standard)
                for c in part {
                    let code = StandardFonts.glyphs[c.value]!.code
                    let advance = StandardFonts.width(String(c), in: standard) * abs(sh.size) * (sh.size < 0 ? -1 : 1) + sh.tc
                    draws.append(Draw(x: x, hex: "<" + (code < 16 ? "0" : "") + String(code, radix: 16, uppercase: true) + ">", advance: advance, font: name))
                    x += advance * k
                }
            } else {
                let (name, width) = try added.drawn(word, like: sh.font, color: sh.color)
                words.append(Word(x: x, text: word, name: name))
                x += (width / WordDrawing.size * sh.size + sh.tc) * k
            }
        }
        if !draws.isEmpty || !words.isEmpty, !(text.unicodeScalars.last.map { Self.isWhite($0.value) } ?? false) { x -= sh.tc * k } // spacing after the last character is not part of the line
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
        let origin = sh.glyphs[0].pos - sh.glyphs[0].x * sh.unit
        let local = { (pos: Double) in (pos - origin) / sh.unit }
        let digits = Array("0123456789abcdef".unicodeScalars)
        var all: [Draw] = []
        for g in sh.glyphs {
            let t = target[ObjectIdentifier(g)]
            if case .some(.none) = t { continue }
            var h = "<"
            for b in g.raw { h.unicodeScalars.append(digits[Int(b >> 4)]); h.unicodeScalars.append(digits[Int(b & 15)]) }
            all.append(Draw(x: local((t ?? nil) ?? g.pos), hex: h + ">", advance: g.w / sh.th, squeeze: t != nil))
        }
        for (draws, from) in added { for var d in draws { d.x = local(from + d.x * narrow); all.append(d) } }
        let sign: Double = sh.unit < 0 ? -1 : 1
        all = all.enumerated().sorted { ($0.element.x * sign, $0.offset) < ($1.element.x * sign, $1.offset) }.map(\.element)

        var out = "", arr = "", font: String?, th = sh.th, x = 0.0
        func flush() { if !arr.isEmpty { out += "[\(arr)] TJ "; arr = "" } }
        func gap(_ to: Double) {
            let n = -((to - x) * 1000) / (sh.size * th)
            if abs(n) > 0.05 { arr += decimal(n) + " "; x -= jsRound(n * 1e4) / 1e4 / 1000 * sh.size * th }
        }
        func state(_ nextFont: String?, _ nextTh: Double) {
            if nextFont != font { flush(); out += "/\(nextFont ?? escaped(sh.fontName)) \(decimal(sh.size)) Tf "; font = nextFont }
            if nextTh != th { flush(); out += "\(decimal(nextTh * 100)) Tz "; th = nextTh }
        }
        for d in all {
            state(d.font, d.squeeze ? sh.th * narrow : sh.th)
            gap(d.x)
            arr += d.hex
            x += d.advance * th
        }
        state(nil, sh.th)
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
            let bytes = PDFFilters.deflate(ContentParser.splice(stream.bytes, edits))
            let own = stream === added.stream
            let resources = extended(stream.resources, ["/Font": own ? added.fonts : [], "/XObject": (renames[ObjectIdentifier(stream)] ?? []) + (own ? added.forms : [])])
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
            var names = renames[ObjectIdentifier(parent)] ?? []
            let taken = file.resolve(parent.resources?.entry(named: "XObject"))
            var k = names.count
            while taken?.entry(named: "PSX\(k)") != nil { k += 1 }
            names.append(("/PSX\(k)", file.add(node, stream: bytes)))
            renames[ObjectIdentifier(parent)] = names
            let e = ContentParser.Edit(range: via.op.range, text: "/PSX\(k) Do")
            if let j = all.firstIndex(where: { $0.stream === parent }) { all[j].edits.append(e) } else { all.append((parent, [e])) }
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
        let stream: Stream
        private(set) var fonts: [(String, PDFNode)] = []
        private(set) var forms: [(String, PDFNode)] = []
        private var names: [String] = []
        private var standards: [String: String] = [:]
        private let file: PDFFile
        init(file: PDFFile, stream: Stream) { self.file = file; self.stream = stream }

        var substitute: String? { names.isEmpty ? nil : names.joined(separator: ", ") }

        private func free(_ prefix: String, _ kind: String, _ from: Int) -> String {
            let taken = file.resolve(stream.resources?.entry(named: kind))
            var i = from
            while taken?.entry(named: "\(prefix)\(i)") != nil { i += 1 }
            return "\(prefix)\(i)"
        }

        func standard(_ font: String) -> String {
            if let name = standards[font] { return name }
            let name = free("PSE", "Font", fonts.count)
            fonts.append(("/" + name, file.add(.dict([("/Type", .raw("/Font")), ("/Subtype", .raw("/Type1")), ("/BaseFont", .raw("/" + font)), ("/Encoding", .raw("/WinAnsiEncoding"))]))))
            standards[font] = name
            names.append(font)
            return name
        }

        func drawn(_ word: String, like font: PDFFontInfo, color: String) throws -> (name: String, width: Double) {
            let d = try WordDrawing(word, family: font.family, bold: font.bold, italic: font.italic, color: color)
            guard let form = d.add(to: file) else { throw EditTextError.noFont(word) }
            var i = forms.count
            var name = free("PSW", "XObject", i)
            while forms.contains(where: { $0.0 == "/" + name }) { i += 1; name = free("PSW", "XObject", i) }
            forms.append(("/" + name, form))
            for f in d.fonts where !names.contains(f) { names.append(f) }
            return (name, d.width)
        }
    }
}
