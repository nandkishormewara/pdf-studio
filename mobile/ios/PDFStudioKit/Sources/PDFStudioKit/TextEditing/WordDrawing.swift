import CoreGraphics
import CoreText
import Foundation

/// A word in any left-to-right script as PDF text: Core Text shapes it and picks the fonts, Core Graphics embeds the letters
/// it uses. The result is a form with the start of the baseline at (0, 0), drawn at `size` units.
struct WordDrawing {
    static let size = 100.0

    let width: Double
    /// families of the fonts it is drawn in
    let fonts: [String]
    private let pdf: Data

    init(_ word: String, family: FontFamilyKind, bold: Bool, italic: Bool, color: String) throws {
        let base = switch family { case .sans: "Helvetica"; case .serif: "Times New Roman"; case .mono: "Courier New" }
        var traits: CTFontSymbolicTraits = []
        if bold { traits.insert(.traitBold) }
        if italic { traits.insert(.traitItalic) }
        let plain = CTFontCreateWithName(base as CFString, Self.size, nil)
        let font = CTFontCreateCopyWithSymbolicTraits(plain, Self.size, nil, traits, [.traitBold, .traitItalic]) ?? plain
        let c = RGB(hex: color)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: word, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(srgbRed: c.r, green: c.g, blue: c.b, alpha: 1),
        ]))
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
        fonts = names.map { $0.hasPrefix(".") ? "the system font" : $0 }
        width = CTLineGetTypographicBounds(line, nil, nil, nil)

        let data = NSMutableData()
        var box = CGRect(x: -Self.size, y: -Self.size, width: width + 2 * Self.size, height: 3.5 * Self.size)
        guard let consumer = CGDataConsumer(data: data), let ctx = CGContext(consumer: consumer, mediaBox: &box, nil) else { throw EditTextError.noFont(word) }
        ctx.beginPDFPage(nil)
        ctx.textPosition = .zero
        CTLineDraw(line, ctx)
        ctx.endPDFPage()
        ctx.closePDF()
        pdf = data as Data
    }

    /// Adds the drawing to `file` as a form XObject.
    func add(to file: PDFFile) -> PDFNode? {
        guard let made = PDFObjects(pdf), let page = made.pages()?.first, let node = made.object(page)?.node,
              let content = node["/Contents"]?.reference, let (dict, stream) = made.object(content), let stream else { return nil }
        var numbers: [Int: PDFNode] = [:]
        var form: [(String, PDFNode)] = [("/Type", .raw("/XObject")), ("/Subtype", .raw("/Form")),
                                         ("/BBox", .array([-Self.size, -Self.size, width + Self.size, 2.5 * Self.size].map { .raw(String(Int($0.rounded(.up)))) }))]
        if let r = node["/Resources"] { form.append(("/Resources", file.take(r, from: made, &numbers))) }
        for key in ["/Filter", "/DecodeParms"] { if let v = dict[key] { form.append((key, file.take(v, from: made, &numbers))) } }
        return file.add(.dict(form), stream: stream)
    }
}
