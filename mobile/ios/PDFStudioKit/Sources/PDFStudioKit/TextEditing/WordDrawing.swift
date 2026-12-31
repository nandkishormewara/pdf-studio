import CoreGraphics
import CoreText
import Foundation

/// A word in any script as PDF text: Core Text shapes it and picks the fonts, Core Graphics embeds the letters
/// it uses. The result is a form with the start of the baseline at (0, 0), drawn at `size` units.
struct WordDrawing {
    static let size = 100.0

    struct Style: Equatable { let family: FontFamilyKind; let bold: Bool; let italic: Bool }

    let text: String
    let style: Style
    let color: String
    /// the direction all of it goes, in lines with right-to-left text
    let rtl: Bool?
    let width: Double
    /// families of the fonts it is drawn in
    let fonts: [String]
    private let line: CTLine

    func looks(like o: WordDrawing) -> Bool { style == o.style && color == o.color && rtl == o.rtl }
    func isSame(as o: WordDrawing) -> Bool { looks(like: o) && text.utf16.elementsEqual(o.text.utf16) }

    init(_ word: String, _ style: Style, color: String, rtl: Bool? = nil) throws {
        text = word
        self.style = style
        self.color = color
        self.rtl = rtl
        let base = switch style.family { case .sans: "Helvetica"; case .serif: "Times New Roman"; case .mono: "Courier New" }
        var traits: CTFontSymbolicTraits = []
        if style.bold { traits.insert(.traitBold) }
        if style.italic { traits.insert(.traitItalic) }
        let plain = CTFontCreateWithName(base as CFString, Self.size, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(plain, Self.size, nil, traits, [.traitBold, .traitItalic]) ?? plain
        let c = RGB(hex: color)
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1),
        ]
        // the word doesn't know its line: without this a sign at its end could go to the wrong side
        if let rtl { attributes[.init(kCTWritingDirectionAttributeName as String)] = [(rtl ? 1 : 0) | kCTWritingDirectionOverride] }
        line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: attributes))
        var names: [String] = [], missing = ""
        let text = word as NSString
        for run in CTLineGetGlyphRuns(line) as! [CTRun] {
            let attributes = CTRunGetAttributes(run) as NSDictionary
            let used = attributes[kCTFontAttributeName as String] as! CTFont
            let range = CTRunGetStringRange(run)
            let name = CTFontCopyPostScriptName(used) as String
            // no font has the characters, or only as pictures, which could not be edited again
            if name.contains("LastResort") || name.contains("Emoji") { missing += text.substring(with: NSRange(location: range.location, length: range.length)); continue }
            let shown = CTFontCopyFamilyName(used) as String
            if !names.contains(shown) { names.append(shown) }
        }
        if !missing.isEmpty { throw EditTextError.noFont(missing) }
        fonts = names.map { $0.hasPrefix(".") ? trKey("the system font") : $0 }
        width = CTLineGetTypographicBounds(line, nil, nil, nil)
    }

    /// The word on a page of its own.
    private func drawn() -> Data? {
        let data = NSMutableData()
        var box = CGRect(x: -Self.size, y: -Self.size, width: width + 2 * Self.size, height: 3.5 * Self.size)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }
        ctx.beginPDFPage(nil)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        return data as Data
    }

    /// What a form made by `add(to:)` was drawn like: its fonts don't tell what was asked for.
    static func style(of form: PDFNode) -> Style? {
        guard let look = form["/PDFStudio"], let family = look["/Family"]?.name.flatMap(FontFamilyKind.init) else { return nil }
        return Style(family: family, bold: look["/Bold"]?.text == "true", italic: look["/Italic"]?.text == "true")
    }

    /// Bounds that cut nothing off, for a form whose letters are moved.
    static let everywhere = PDFNode.array([-32000, -32000, 32000, 32000].map { .raw(String($0)) })

    /// Adds the drawing to `file` as a form XObject.
    func add(to file: PDFFile) -> PDFNode? {
        guard let pdf = drawn(), let made = PDFObjects(pdf), let page = made.pages()?.first, let node = made.object(page)?.node,
              let content = node["/Contents"]?.reference, let (dict, stream) = made.object(content), let stream else { return nil }
        var numbers: [Int: PDFNode] = [:]
        let look = PDFNode.dict([("/Family", .raw("/\(style.family.rawValue)")), ("/Bold", .raw("\(style.bold)")), ("/Italic", .raw("\(style.italic)"))])
        var form: [(String, PDFNode)] = [("/Type", .raw("/XObject")), ("/Subtype", .raw("/Form")), ("/PDFStudio", look),
                                         ("/BBox", .array([-Self.size, -Self.size, width + Self.size, 2.5 * Self.size].map { .raw(String(Int($0.rounded(.up)))) }))]
        if let r = node["/Resources"] { form.append(("/Resources", file.take(r, from: made, &numbers))) }
        for key in ["/Filter", "/DecodeParms"] { if let v = dict[key] { form.append((key, file.take(v, from: made, &numbers))) } }
        return file.add(.dict(form), stream: stream)
    }
}
