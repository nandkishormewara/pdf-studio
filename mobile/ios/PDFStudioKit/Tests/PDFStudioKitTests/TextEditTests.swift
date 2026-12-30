import CoreGraphics
import PDFKit
import XCTest
@testable import PDFStudioKit

final class TextEditTests: XCTestCase {
    private struct Cases: Decodable {
        /// A line, or a paragraph with the ids of its lines.
        struct Text: Decodable { let text: String, lines: [Int]?, quad: [Double], size: Double, font: String, family: String, bold: Bool, italic: Bool, color: String, locked: String? }
        struct Look: Decodable { let size: Double?, color: String?, family: String?, bold: Bool?, italic: Bool? }
        struct Edit: Decodable { let line: Int?, block: Int?, now: String, look: Look?, content: [String: String]?, substitute: String?, narrowed: Double?, error: String? }
        struct Case: Decodable { let name: String, page: Int, lines: [Text]?, blocks: [Text]?, edits: [Edit], pdf: Data?, file: String? }
        let cases: [Case]
    }

    private static func contents(_ file: PDFFile, page: Int) -> [String: String] {
        let text = { (b: [UInt8]) in String(String.UnicodeScalarView(b.map { Unicode.Scalar($0) })) }
        var out: [String: String] = [:]
        let entry = file.object(file.pages[page])!.node["/Contents"]
        let list = file.resolve(entry)?.items ?? [entry!]
        out[""] = list.compactMap { $0.reference.flatMap(file.content).map(text) }.joined(separator: "\n")
        func forms(_ resources: PDFNode?, _ path: String, _ depth: Int) {
            guard depth <= 4 else { return }
            for (k, v) in file.resolve(resources?.entry(named: "XObject"))?.entries ?? [] {
                guard let n = v.reference, let o = file.object(n), file.resolve(o.node["/Subtype"])?.name == "Form", let b = file.content(n) else { continue }
                out[path + PDFNode.decodedName(k)] = text(b)
                forms(file.resolve(o.node["/Resources"]), path + PDFNode.decodedName(k) + "/", depth + 1)
            }
        }
        forms(file.inherited("/Resources", page: file.pages[page]), "", 0)
        return out
    }

    private struct Found {
        let text: String, lines: [Int]?, look: [String], numbers: [Double]
        init(_ l: EditableLine) {
            text = l.text; lines = nil
            look = [l.font, l.family.rawValue, "\(l.bold)", "\(l.italic)", l.color, l.locked?.rawValue ?? ""]
            numbers = l.quad.flatMap { [Double($0.x), Double($0.y)] } + [l.size]
        }
        init(_ b: EditableBlock) {
            text = b.text; lines = b.lines
            look = [b.font, b.family.rawValue, "\(b.bold)", "\(b.italic)", b.color, b.locked?.rawValue ?? ""]
            numbers = b.quad.flatMap { [Double($0.x), Double($0.y)] } + [b.size]
        }
    }

    /// Runs what the web engine recorded; returns how many edits were compared.
    private func compare(_ cases: Cases, folder: URL? = nil) throws -> Int {
        var count = 0
        for c in cases.cases {
            let pdf = try c.pdf ?? Data(contentsOf: folder!.appendingPathComponent(c.file!))
            guard let session = TextEditSession(pdf) else { XCTFail("\(c.name): not read"); continue }
            let wanted = c.blocks ?? c.lines ?? []
            let found = c.blocks == nil ? session.lines(page: c.page).map(Found.init) : session.blocks(page: c.page).map(Found.init)
            XCTAssertEqual(found.map(\.text), wanted.map(\.text), c.name)
            guard found.count == wanted.count else { continue }
            for (l, w) in zip(found, wanted) {
                XCTAssertEqual(l.lines, w.lines, "\(c.name): \(w.text)")
                XCTAssertEqual(l.look, [w.font, w.family, "\(w.bold)", "\(w.italic)", w.color, w.locked ?? ""], "\(c.name): \(w.text)")
                for (a, b) in zip(l.numbers, w.quad + [w.size]) { assertClose(a, b, 0.002, "\(c.name): \(w.text)") }
            }
            for e in c.edits {
                count += 1
                let id = e.block ?? e.line!, was = wanted[id].text
                let what = "\(c.name): \(was) → \(e.now) \(e.look.map { "\($0)" } ?? "")"
                do {
                    let session = TextEditSession(pdf)!
                    let look = TextLook(size: e.look?.size, color: e.look?.color, family: e.look?.family.flatMap(FontFamilyKind.init), bold: e.look?.bold, italic: e.look?.italic)
                    let (data, result) = try e.block == nil ? session.replace(page: c.page, id: id, was: was, with: e.now) : session.replaceBlock(page: c.page, id: id, was: was, with: e.now, look: look)
                    guard e.error == nil else { if e.error != "no-font" { XCTFail("\(what): no error") }; continue } // the system has more fonts than the web
                    XCTAssertEqual(result.substitute, e.substitute, what)
                    assertClose(result.narrowed, e.narrowed!, 1e-9, what)
                    let file = try XCTUnwrap(PDFFile(data), what), now = Self.contents(file, page: c.page)
                    XCTAssertEqual(now.keys.sorted(), e.content!.keys.sorted(), what)
                    for (k, v) in e.content! { XCTAssertEqual(now[k], v, "\(what) in \"\(k)\"") }
                    XCTAssertEqual(PDFDocument(data: data)?.pageCount, file.pages.count, what)
                } catch let error as EditTextError {
                    if e.error == "no-font" { continue } // written with a system font, it can be too long
                    let name = switch error { case .tooLong: "too-long"; case .noRoom: "no-room"; case .noFont: "no-font"; case .lineBreak: "line-break"; case .notEditable: "not-editable"; case .changed: "changed"; case .notAllowed: "not-allowed" }
                    XCTAssertEqual(name, e.error, what)
                }
            }
        }
        return count
    }

    func testWritesTheSamePageContentAsTheWeb() throws {
        XCTAssertGreaterThan(try compare(JSONDecoder().decode(Cases.self, from: Fixtures.data("edit-text.json"))), 30)
    }

    func testWritesTheSameParagraphsAsTheWeb() throws {
        XCTAssertGreaterThan(try compare(JSONDecoder().decode(Cases.self, from: Fixtures.data("edit-paragraph.json"))), 55)
    }

    /// What the page says after an edit, as this engine and as PDFKit read it.
    private func edit(_ pdf: Data, line: Int = 0, to now: String) throws -> (lines: [EditableLine], shown: String, data: Data, result: TextEditResult) {
        let was = try XCTUnwrap(TextEditSession(pdf)).lines(page: 0)[line].text
        let (data, result) = try TextEditSession(pdf)!.replace(page: 0, id: line, was: was, with: now)
        return (try XCTUnwrap(TextEditSession(data)).lines(page: 0), PDFDocument(data: data)?.page(at: 0)?.string ?? "", data, result)
    }

    func testWritesOtherScriptsWithTheSystemFonts() throws {
        for word in ["नमस्ते", "日本語", "สวัสดี", "தமிழ்", "Привет", "Ελλάδα", "и"] {
            let e = try edit(Fixtures.pdf(pages: 1), to: "Sample \(word) page")
            XCTAssertEqual(e.lines.map(\.text), ["Sample \(word) page"], word)
            XCTAssertNil(e.lines.first?.locked, word)
            XCTAssertNotNil(e.result.substitute, word)
            // and once more: the word stays when text around it changes, and goes when it is replaced
            let more = try edit(e.data, to: "The sample \(word) page 2")
            XCTAssertEqual(more.lines.map(\.text), ["The sample \(word) page 2"], word)
            let gone = try edit(more.data, to: "The sample page 2")
            XCTAssertEqual(gone.lines.map(\.text), ["The sample page 2"], word)
            XCTAssertFalse(gone.shown.contains(word), word)
            // the word's drawing is not left behind in the file either
            XCTAssertEqual(try Self.contents(XCTUnwrap(PDFFile(gone.data)), page: 0).keys.sorted(), [""], word)
        }
    }

    func testRefusesWhatItCantWrite() throws {
        for text in ["Sample 😀", "مرحبا 😀", "Sample \u{10FFFD}"] {
            XCTAssertThrowsError(try edit(Fixtures.pdf(pages: 1), to: text), text) { if case EditTextError.noFont = $0 {} else { XCTFail("\($0)") } }
        }
    }

    func testReplacedTextIsGoneFromTheFile() throws {
        let e = try edit(Fixtures.pdf(pages: 2), to: "Other words")
        XCTAssertTrue(e.shown.contains("Other words"), e.shown)
        let file = try XCTUnwrap(PDFFile(e.data))
        XCTAssertEqual(file.pages.count, 2)
        XCTAssertEqual(try XCTUnwrap(TextEditSession(e.data)).lines(page: 1).map(\.text), ["Sample page 2 for PDF Studio"])
    }

    func testReadsAReferenceWithAnImpossibleNumberAsNothing() {
        var p = PDFParser([UInt8]("<< /Pg 18446744073386459286 0 R /K 5 0 R >>".utf8), at: 0)
        let d = p.node()
        XCTAssertEqual(d?["/Pg"]?.text, "null")
        XCTAssertEqual(d?["/K"]?.reference, 5)
    }

    @MainActor func testEditsAnOpenDocumentAndUndoes() async throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 2), name: "a.pdf"))
        doc.add(Annotation(page: 0, kind: .rect, color: "#e5484d", opacity: 1, strokeWidth: 2, rect: Box(x: 50, y: 50, w: 40, h: 40), author: "Me"))
        let before = doc.pdf
        var lines = await doc.textLines(page: 1)
        XCTAssertEqual(lines.map(\.text), ["Sample page 2 for PDF Studio"])
        try await doc.replaceText(page: 1, line: lines[0], with: "Second page")
        XCTAssertFalse(doc.pdf === before)
        XCTAssertTrue(doc.pdf.page(at: 1)?.string?.contains("Second page") == true)
        XCTAssertEqual(doc.annotations.count, 1)
        XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.count, 1)
        lines = await doc.textLines(page: 1)
        XCTAssertEqual(lines.map(\.text), ["Second page"])
        let saved = try XCTUnwrap(doc.pdfData().flatMap { StudioDocument(data: $0, name: "b.pdf") })
        XCTAssertEqual(saved.annotations.count, 1)
        XCTAssertTrue(saved.pdf.page(at: 1)?.string?.contains("Second page") == true)

        try doc.editPages([.rotate(page: 0)])
        doc.undo()
        doc.undo()
        XCTAssertTrue(doc.pdf === before)
        XCTAssertTrue(doc.pdf.page(at: 1)?.string?.contains("Sample page 2") == true)
        XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.count, 1)
        doc.redo()
        XCTAssertTrue(doc.pdf.page(at: 1)?.string?.contains("Second page") == true)
        XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.count, 1)
    }

    /// The bytes of the file still have its marks when its text is edited.
    @MainActor func testKeepsTheMarksOfTheFileOnce() async throws {
        let first = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(), name: "a.pdf"))
        for x in [50.0, 150] { first.add(Annotation(page: 0, kind: .rect, color: "#e5484d", opacity: 1, strokeWidth: 2, rect: Box(x: x, y: 50, w: 40, h: 40), author: "Me")) }
        let doc = try XCTUnwrap(StudioDocument(data: XCTUnwrap(first.pdfData()), name: "b.pdf"))
        XCTAssertEqual(doc.annotations.count, 2)
        for (left, text) in [(2, "One"), (1, "Two")] {
            if left == 1 { doc.remove(doc.annotations[0].id) }
            let lines = await doc.textLines(page: 0)
            try await doc.replaceText(page: 0, line: lines[0], with: text)
            XCTAssertEqual(doc.annotations.count, left)
            XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.count, left)
            XCTAssertEqual(try XCTUnwrap(doc.pdfData().flatMap { StudioDocument(data: $0, name: "c.pdf") }).annotations.count, left)
        }
    }

    /// PDFKit opens files whose table of contents is damaged.
    @MainActor func testEditsADamagedFile() async throws {
        var data = Fixtures.pdf()
        let at = try XCTUnwrap(data.range(of: Data("startxref".utf8), options: .backwards))
        data.replaceSubrange(at.lowerBound..., with: Data("startxref\n7\n%%EOF".utf8))
        guard let doc = StudioDocument(data: data, name: "a.pdf") else { throw XCTSkip("PDFKit can't open it") }
        let lines = await doc.textLines(page: 0)
        try await doc.replaceText(page: 0, line: XCTUnwrap(lines.first), with: "Changed")
        let now = await doc.textLines(page: 0)
        XCTAssertEqual(now.map(\.text), ["Changed"])
    }

    /// The page of a case of edit-paragraph.json: four lines of Helvetica 12 in a column from 40 to 260, unless its name says otherwise.
    private func paragraph(_ name: String) throws -> Data {
        let cases = try JSONDecoder().decode(Cases.self, from: Fixtures.data("edit-paragraph.json")).cases
        return try XCTUnwrap(cases.first { $0.name == name }?.pdf)
    }

    @MainActor private func open(_ name: String) async throws -> (doc: StudioDocument, block: EditableBlock) {
        let doc = try XCTUnwrap(StudioDocument(data: paragraph(name), name: "p.pdf")), blocks = await doc.textBlocks(page: 0)
        return (doc, try XCTUnwrap(blocks.first))
    }

    @MainActor func testWrapsAParagraphAndUndoes() async throws {
        let (doc, block) = try await open("aligned left"), before = doc.pdf
        doc.add(Annotation(page: 0, kind: .rect, color: "#e5484d", opacity: 1, strokeWidth: 2, rect: Box(x: 5, y: 5, w: 20, h: 20), author: "Me"))
        XCTAssertEqual(block.lines.count, 4)
        XCTAssertNil(block.locked)
        let text = block.text.replacingOccurrences(of: "small cat", with: "small and very sleepy black and white cat from next door")
        let result = try await doc.replaceText(page: 0, block: block, with: text)
        XCTAssertEqual(result, TextEditResult(substitute: nil, narrowed: 1))
        let blocks = await doc.textBlocks(page: 0), lines = await doc.textLines(page: 0)
        XCTAssertEqual(blocks.map(\.text), [text])
        XCTAssertEqual(lines.count, 5)
        XCTAssertEqual(lines[0].text, "The quick brown fox jumps over the lazy") // before the change
        for l in lines { assertClose(l.quad[0].x, 40, 0.01, l.text); XCTAssertLessThan(l.quad[1].x, 260.1, l.text) }
        XCTAssertEqual(doc.annotations.count, 1)
        doc.undo()
        XCTAssertTrue(doc.pdf === before)
        let undone = await doc.textBlocks(page: 0)
        XCTAssertEqual(undone.map(\.text), [block.text])
        doc.redo()
        let redone = await doc.textBlocks(page: 0)
        XCTAssertEqual(redone.map(\.text), [text])
        XCTAssertEqual(doc.annotations.count, 1)
        // an old block no longer fits the page
        do { try await doc.replaceText(page: 0, block: block, with: "x"); XCTFail("replaced") } catch { XCTAssertEqual(error as? EditTextError, .changed) }
    }

    @MainActor func testKeepsTheAlignmentOfAParagraph() async throws {
        for (name, edge) in [("centred", { (l: EditableLine) in (l.quad[0].x + l.quad[1].x) / 2 }), ("aligned right", { $0.quad[1].x })] {
            let (doc, block) = try await open(name)
            let wanted = edge(await doc.textLines(page: 0)[0])
            try await doc.replaceText(page: 0, block: block, with: block.text.replacingOccurrences(of: "small", with: "small black and white"))
            for l in await doc.textLines(page: 0) { assertClose(edge(l), wanted, 0.1, "\(name): \(l.text)") }
        }
        let (doc, block) = try await open("justified")
        try await doc.replaceText(page: 0, block: block, with: block.text.replacingOccurrences(of: "small", with: "small black and white"))
        for l in await doc.textLines(page: 0).dropLast() { assertClose(l.quad[1].x, 260, 0.1, l.text) }
    }

    @MainActor func testChangesTheLookOfAParagraph() async throws {
        let (doc, block) = try await open("size, colour and font")
        try await doc.replaceText(page: 0, block: block, look: TextLook(size: 9, color: "#cc0000", family: .serif, bold: true, italic: true))
        let blocks = await doc.textBlocks(page: 0), now = try XCTUnwrap(blocks.first)
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(now.text, block.text)
        assertClose(now.size, 9, 0.001)
        XCTAssertEqual([now.color, now.font, now.family.rawValue, "\(now.bold)", "\(now.italic)"], ["#cc0000", "Times-BoldItalic", "serif", "true", "true"])
        XCTAssertLessThan(now.lines.count, block.lines.count)
        try await doc.replaceText(page: 0, block: now, look: TextLook(bold: false))
        let plain = await doc.textBlocks(page: 0)
        XCTAssertEqual(plain.map(\.font), ["Times-Italic"])
    }

    @MainActor func testSaysWhenAParagraphHasNoRoom() async throws {
        let (doc, block) = try await open("text below"), before = doc.pdf
        do { try await doc.replaceText(page: 0, block: block, with: block.text + String(repeating: " and on", count: 40)); XCTFail("replaced") } catch { XCTAssertEqual(error as? EditTextError, .noRoom) }
        XCTAssertTrue(doc.pdf === before)
        XCTAssertFalse(doc.canUndo)
    }

    /// Words in the system's fonts are part of the paragraph like all others, also in later edits.
    @MainActor func testKeepsOtherScriptsInAParagraph() async throws {
        for word in ["नमस्ते", "日本語", "สวัสดี", "தமிழ்", "Привет", "Ελλάδα", "и", "व", "日"] {
            let (doc, block) = try await open("aligned left")
            var text = block.text
            func change(_ from: String, _ to: String, _ look: TextLook = TextLook()) async throws {
                text = text.replacingOccurrences(of: from, with: to)
                let found = await doc.textBlocks(page: 0)
                try await doc.replaceText(page: 0, block: XCTUnwrap(found.first), with: text, look: look)
                let now = await doc.textBlocks(page: 0)
                XCTAssertEqual(now.map(\.text), [text], "\(word): \(from) → \(to)")
            }
            try await change("lazy dog", "lazy \(word) dog")
            try await change("The quick", "The very quick and clever")
            try await change("sleeps", "\(word) sleeps")
            try await change("", "", TextLook(size: 10, color: "#0000ff"))
            let lines = await doc.textLines(page: 0)
            XCTAssertEqual(Set(lines.map(\.color)), ["#0000ff"], word)
            for l in lines { assertClose(l.size, 10, 0.01, word) }
            try await change("", "", TextLook(family: .serif, bold: true))
            try await change(" \(word)", "")
            // a paragraph with no other words; those of Japanese are read as one where a line ends
            let space = word.hasPrefix("日") ? "" : " "
            let all = (0..<26).map { $0 % 7 == 3 ? word + word : word }.joined(separator: space)
            try await change(text, all)
            let font = await doc.textBlocks(page: 0)[0].font
            try await change(all, all + space + word + " end")
            let same = await doc.textBlocks(page: 0)[0]
            XCTAssertEqual([same.font, same.family.rawValue, "\(same.bold)"], [font, "serif", "true"], word)
        }
    }

    @MainActor func testBreaksJapaneseTextAnywhere() async throws {
        let (doc, block) = try await open("aligned left")
        let text = String(repeating: "吾輩は猫である。名前はまだ無い。", count: 4)
        try await doc.replaceText(page: 0, block: block, with: text)
        let blocks = await doc.textBlocks(page: 0), lines = await doc.textLines(page: 0)
        XCTAssertEqual(blocks.map(\.text), [text])
        XCTAssertGreaterThan(lines.count, 2)
        for l in lines { XCTAssertFalse(l.text.hasPrefix("。"), l.text); XCTAssertLessThan(l.quad[1].x, 261, l.text) }
    }

    /// As Apple's systems write Japanese text: a font with the numbers of Adobe-Japan1 and no names.
    func testReadsJapaneseFontsWithoutNames() throws {
        let objects = [
            "<</Type/Catalog/Pages 2 0 R>>", "<</Type/Pages/Kids[3 0 R]/Count 1>>",
            "<</Type/Page/Parent 2 0 R/MediaBox[0 0 400 300]/Contents 4 0 R/Resources<</Font<</C1 5 0 R>>>>>>",
            "<</Length 63>>stream\nBT /C1 12 Tf 40 250 Td <03780ce30370034b0394027b0eca0ab2> Tj ET\nendstream",
            "<</Type/Font/Subtype/Type0/BaseFont/AAAAAD+HiraginoSans-W3/Encoding/Identity-H/DescendantFonts[6 0 R]>>",
            "<</Type/Font/Subtype/CIDFontType0/BaseFont/AAAAAD+HiraginoSans-W3/CIDSystemInfo<</Registry(Adobe)/Ordering(Japan1)/Supplement 7>>/DW 1000>>",
        ]
        var file = "%PDF-1.4\n", table = "0000000000 65535 f \n"
        for (i, o) in objects.enumerated() {
            table += String(format: "%010d 00000 n \n", file.utf8.count)
            file += "\(i + 1) 0 obj\n\(o)\nendobj\n"
        }
        file += "xref\n0 7\n\(table)trailer\n<</Root 1 0 R/Size 7>>\nstartxref\n\(file.utf8.count)\n%%EOF\n"
        let pdf = Data(file.utf8)
        let line = try XCTUnwrap(TextEditSession(pdf)?.lines(page: 0).first)
        XCTAssertEqual(line.text, "は猫である。名前")
        XCTAssertNil(line.locked)
        XCTAssertEqual(try edit(pdf, to: "は犬である。名前").lines.map(\.text), ["は犬である。名前"])
    }

    /// A drawn word is a form with bounds of its own, which must not cut off letters that move.
    func testMovedWordsAreShownWhole() throws {
        let pdf = Fixtures.pdf(pages: 1), last = "A much longer sample नमस्ते दुनिया page"
        let direct = try edit(pdf, to: last), first = try edit(pdf, to: "A नमस्ते दुनिया page"), moved = try edit(first.data, to: last)
        XCTAssertEqual(moved.lines.map(\.text), [last])
        let a = try ink(direct.data), b = try ink(moved.data)
        XCTAssertGreaterThan(a, 500)
        XCTAssertEqual(Double(b), Double(a), accuracy: Double(a) * 0.02)
    }

    /// How many dark points the first page has.
    private func ink(_ pdf: Data) throws -> Int {
        let page = try XCTUnwrap(PDFDocument(data: pdf)?.page(at: 0)), w = 1224, h = 1584
        let ctx = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: 2, y: 2)
        page.draw(with: .mediaBox, to: ctx)
        let px = UnsafeBufferPointer(start: ctx.data!.assumingMemoryBound(to: UInt8.self), count: w * h)
        return px.filter { $0 < 128 }.count
    }

    // MARK: Right-to-left text

    /// mobile/shared/edit-rtl.json, written by edit-rtl.test.ts.
    private struct RightToLeft: Decodable {
        struct Text: Decodable { let text: String, rtl: Bool, quad: [Double], size: Double, lines: [Int]? }
        struct Look: Decodable { let size: Double?, color: String? }
        struct Edit: Decodable { let kind: String, id: Int, now: String, look: Look, narrowed: Double, text: [String], rtl: [Bool], lines: Int, content: String? }
        struct Case: Decodable { let name: String, pdf: Data, lines: [Text], blocks: [Text], edits: [Edit] }
        struct Order: Decodable { let shown: String, read: String?, rtl: Bool? }
        let cases: [Case], orders: [Order]
        static func load() throws -> RightToLeft { try JSONDecoder().decode(RightToLeft.self, from: Fixtures.data("edit-rtl.json")) }
        static func pdf(_ name: String) throws -> Data { try XCTUnwrap(load().cases.first { $0.name == name }?.pdf) }
    }

    func testReadsTheSameOrderAsTheWeb() throws {
        let orders = try RightToLeft.load().orders
        XCTAssertGreaterThan(orders.count, 250)
        for o in orders {
            let seen = o.shown.unicodeScalars.enumerated().map { TextDirection.Mark(text: String($1), pos: Double($0), end: Double($0 + 1)) }
            let found = TextDirection.readingOrder(seen)
            XCTAssertEqual(found?.text, o.read, o.shown)
            XCTAssertEqual(found?.rtl, o.rtl, o.shown)
        }
    }

    func testWritesRightToLeftTextLikeTheWeb() throws {
        var exact = 0
        for c in try RightToLeft.load().cases {
            let session = try XCTUnwrap(TextEditSession(c.pdf)), lines = session.lines(page: 0), blocks = session.blocks(page: 0)
            XCTAssertEqual(lines.map(\.text), c.lines.map(\.text), c.name)
            XCTAssertEqual(lines.map(\.isRightToLeft), c.lines.map(\.rtl), c.name)
            XCTAssertEqual(blocks.map(\.text), c.blocks.map(\.text), c.name)
            XCTAssertEqual(blocks.map(\.isRightToLeft), c.blocks.map(\.rtl), c.name)
            XCTAssertEqual(blocks.map(\.lines), c.blocks.map(\.lines), c.name)
            XCTAssertTrue(lines.allSatisfy { $0.locked == nil }, c.name)
            for (found, wanted) in zip(lines.map { ($0.quad, $0.size) } + blocks.map { ($0.quad, $0.size) }, c.lines + c.blocks) {
                for (a, b) in zip(found.0.flatMap { [Double($0.x), Double($0.y)] } + [found.1], wanted.quad + [wanted.size]) { assertClose(a, b, 0.002, "\(c.name): \(wanted.text)") }
            }
            for e in c.edits {
                let what = "\(c.name): \(e.now) \(e.look)", session = try XCTUnwrap(TextEditSession(c.pdf))
                let (data, result) = e.kind == "line" ? try session.replace(page: 0, id: e.id, was: c.lines[e.id].text, with: e.now)
                    : try session.replaceBlock(page: 0, id: e.id, was: c.blocks[e.id].text, with: e.now, look: TextLook(size: e.look.size, color: e.look.color))
                let after = try XCTUnwrap(TextEditSession(data)), now = after.blocks(page: 0)
                XCTAssertEqual(now.map(\.text), e.text, what)
                XCTAssertEqual(now.map(\.isRightToLeft), e.rtl, what)
                XCTAssertTrue(now.allSatisfy { $0.locked == nil }, what)
                // a word in another font is wider or narrower here than on the web, so the lines can end elsewhere
                guard let content = e.content else { XCTAssertNotNil(result.substitute, what); continue }
                XCTAssertNil(result.substitute, what)
                XCTAssertEqual(after.lines(page: 0).count, e.lines, what)
                assertClose(result.narrowed, e.narrowed, 1e-9, what)
                XCTAssertEqual(try Self.contents(XCTUnwrap(PDFFile(data)), page: 0)[""], content, what)
                exact += 1
            }
        }
        XCTAssertGreaterThan(exact, 20)
    }

    @MainActor private func openRightToLeft(_ name: String) throws -> StudioDocument {
        try XCTUnwrap(StudioDocument(data: RightToLeft.pdf(name), name: "r.pdf"))
    }

    /// Changes the first paragraph and checks that the page reads as it should.
    @MainActor @discardableResult private func change(_ doc: StudioDocument, _ from: String, _ to: String, look: TextLook = TextLook()) async throws -> [EditableLine] {
        let found = await doc.textBlocks(page: 0), block = try XCTUnwrap(found.first)
        let text = block.text.replacingOccurrences(of: from, with: to)
        try await doc.replaceText(page: 0, block: block, with: text, look: look)
        let now = await doc.textBlocks(page: 0)
        XCTAssertEqual(now.map(\.text), [text], "\(from) → \(to)")
        XCTAssertEqual(now.first?.isRightToLeft, block.isRightToLeft, "\(from) → \(to)")
        return await doc.textLines(page: 0)
    }

    @MainActor func testWrapsAnArabicParagraphFromItsRightEdgeAndUndoes() async throws {
        let doc = try openRightToLeft("Arabic paragraph"), before = doc.pdf
        let first = await doc.textBlocks(page: 0), block = try XCTUnwrap(first.first)
        XCTAssertTrue(block.isRightToLeft)
        XCTAssertNil(block.locked)
        let lines = try await change(doc, "طويل", "طويل جدا ومفيد (مع أمثلة كثيرة) والسلام عليكم")
        XCTAssertGreaterThan(lines.count, block.lines.count)
        for l in lines {
            XCTAssertTrue(l.isRightToLeft, l.text)
            assertClose(l.quad[1].x, 360, 0.6, l.text)
            XCTAssertGreaterThan(l.quad[0].x, 119, l.text)
        }
        doc.undo()
        XCTAssertTrue(doc.pdf === before)
        let undone = await doc.textBlocks(page: 0)
        XCTAssertEqual(undone.map(\.text), [block.text])
    }

    /// Words drawn with a system font keep their label when they move, and when their size and font change.
    @MainActor func testEditsRightToLeftTextAgain() async throws {
        let doc = try openRightToLeft("Arabic paragraph")
        try await change(doc, "طويل", "قصير جدا (PDF 15%)")
        try await change(doc, "نص عربي", "نص مُشَكَّل عربي والسلام")
        try await change(doc, "الفقرة،", "المقالة،")
        try await change(doc, "هذا نص", "نص")
        let lines = try await change(doc, "", "", look: TextLook(size: 10, color: "#0000cc", family: .serif, bold: true))
        XCTAssertEqual(Set(lines.map(\.color)), ["#0000cc"])
        try await change(doc, " والسلام", "")
    }

    /// The letters of a moved word can end up in the operator of another word.
    @MainActor func testKeepsAMovedWordInOnePiece() async throws {
        let doc = try openRightToLeft("Arabic paragraph")
        try await change(doc, "الكلمات من ", "الكلمات من 2026 ")
        try await change(doc, "جديدة", "جديدة سلام")
        try await change(doc, "يوضح", "والسلام")
    }

    @MainActor func testPutsBracketsAroundHebrewWords() async throws {
        let doc = try openRightToLeft("Hebrew paragraph")
        try await change(doc, "(כמו כאן)", "(ראו שם [עמוד 12], PDF)")
        try await change(doc, "איך", "שלום־עולם")
        try await change(doc, "[עמוד 12]", "(עמוד)")
    }

    @MainActor func testTypesArabicIntoAnEnglishParagraph() async throws {
        let (doc, _) = try await open("aligned left")
        var lines = try await change(doc, "small cat", "small قطة صغيرة (كتاب) cat")
        XCTAssertFalse(lines.contains(where: \.isRightToLeft))
        for l in lines { assertClose(l.quad[0].x, 40, 0.01, l.text) }
        try await change(doc, "The quick", "The very quick and clever")
        lines = try await change(doc, "قطة صغيرة", "قطة كبيرة")
        // one line of it on its own
        let i = try XCTUnwrap(lines.firstIndex { $0.text.contains("كبيرة") }), now = lines[i].text.replacingOccurrences(of: "كبيرة", with: "هنا")
        try await doc.replaceText(page: 0, line: lines[i], with: now)
        let after = await doc.textLines(page: 0)
        XCTAssertTrue(after.contains { $0.text == now }, "\(after.map(\.text))")
        do { try await doc.replaceText(page: 0, line: XCTUnwrap(after.first), with: String(repeating: "كتاب ", count: 60)); XCTFail("replaced") } catch { XCTAssertEqual(error as? EditTextError, .tooLong) }
    }

    @MainActor func testSignedAndRestrictedFiles() async throws {
        let signed = try XCTUnwrap(StudioDocument(data: Fixtures.data("signed/signed.pdf"), name: "s.pdf"))
        XCTAssertTrue(signed.keepsSignatures)
        let found = await signed.textLines(page: 0)
        let line = try XCTUnwrap(found.first { $0.locked == nil })
        try await signed.replaceText(page: 0, line: line, with: "")
        XCTAssertFalse(signed.keepsSignatures)
        signed.undo()
        XCTAssertTrue(signed.keepsSignatures)

        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.data("encrypted/restricted-aes-256.pdf"), name: "r.pdf"))
        let lines = await doc.textLines(page: 0)
        XCTAssertFalse(doc.permissions.modify)
        do { try await doc.replaceText(page: 0, line: XCTUnwrap(lines.first), with: "x"); XCTFail("allowed") } catch { XCTAssertEqual(error as? EditTextError, .notAllowed) }
        let blocks = await doc.textBlocks(page: 0)
        do { try await doc.replaceText(page: 0, block: XCTUnwrap(blocks.first), with: "x"); XCTFail("allowed") } catch { XCTAssertEqual(error as? EditTextError, .notAllowed) }
    }

    /// See edit-text-fixtures.test.ts for making the file from your own PDFs.
    func testWritesTheSamePageContentAsTheWebForAFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["EDIT_TEXT_CORPUS"] else { throw XCTSkip("EDIT_TEXT_CORPUS is not set") }
        let folder = URL(fileURLWithPath: path)
        for name in ["edit-text-corpus.json", "edit-paragraph-corpus.json"] {
            let n = try compare(JSONDecoder().decode(Cases.self, from: Data(contentsOf: folder.appendingPathComponent(name))), folder: folder)
            print("\(name): compared \(n) edits")
        }
    }
}
