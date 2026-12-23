import CoreGraphics
import PDFKit
import XCTest
@testable import PDFStudioKit

final class TextEditTests: XCTestCase {
    private struct Cases: Decodable {
        struct Case: Decodable {
            struct Line: Decodable { let text: String, quad: [Double], size: Double, font: String, family: String, bold: Bool, italic: Bool, color: String, locked: String? }
            struct Edit: Decodable { let line: Int, now: String, content: [String: String]?, substitute: String?, narrowed: Double?, error: String? }
            let name: String, page: Int, lines: [Line], edits: [Edit], pdf: Data?, file: String?
        }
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

    /// Runs what the web engine recorded; returns how many edits were compared.
    private func compare(_ cases: Cases, folder: URL? = nil) throws -> Int {
        var count = 0
        for c in cases.cases {
            let pdf = try c.pdf ?? Data(contentsOf: folder!.appendingPathComponent(c.file!))
            guard let session = TextEditSession(pdf) else { XCTFail("\(c.name): not read"); continue }
            let lines = session.lines(page: c.page)
            XCTAssertEqual(lines.map(\.text), c.lines.map(\.text), c.name)
            guard lines.count == c.lines.count else { continue }
            for (l, w) in zip(lines, c.lines) {
                XCTAssertEqual([l.font, l.family.rawValue, "\(l.bold)", "\(l.italic)", l.color, l.locked?.rawValue ?? ""], [w.font, w.family, "\(w.bold)", "\(w.italic)", w.color, w.locked ?? ""], "\(c.name): \(w.text)")
                let have: [Double] = l.quad.flatMap { [Double($0.x), Double($0.y)] } + [l.size]
                for (a, b) in zip(have, w.quad + [w.size]) { assertClose(a, b, 0.002, "\(c.name): \(w.text)") }
            }
            for e in c.edits {
                count += 1
                let what = "\(c.name): \(c.lines[e.line].text) → \(e.now)"
                do {
                    let (data, result) = try TextEditSession(pdf)!.replace(page: c.page, id: e.line, was: c.lines[e.line].text, with: e.now)
                    guard e.error == nil else { if e.error != "no-font" { XCTFail("\(what): no error") }; continue } // the system has more fonts than the web
                    XCTAssertEqual(result.substitute, e.substitute, what)
                    assertClose(result.narrowed, e.narrowed!, 1e-9, what)
                    let file = try XCTUnwrap(PDFFile(data), what), now = Self.contents(file, page: c.page)
                    XCTAssertEqual(now.keys.sorted(), e.content!.keys.sorted(), what)
                    for (k, v) in e.content! { XCTAssertEqual(now[k], v, "\(what) in \"\(k)\"") }
                    XCTAssertEqual(PDFDocument(data: data)?.pageCount, file.pages.count, what)
                } catch let error as EditTextError {
                    if e.error == "no-font" { continue } // written with a system font, it can be too long
                    let name = switch error { case .tooLong: "too-long"; case .noFont: "no-font"; case .lineBreak: "line-break"; case .notEditable: "not-editable"; case .changed: "changed"; case .notAllowed: "not-allowed" }
                    XCTAssertEqual(name, e.error, what)
                }
            }
        }
        return count
    }

    func testWritesTheSamePageContentAsTheWeb() throws {
        XCTAssertGreaterThan(try compare(JSONDecoder().decode(Cases.self, from: Fixtures.data("edit-text.json"))), 30)
    }

    /// What the page says after an edit, as this engine and as PDFKit read it.
    private func edit(_ pdf: Data, line: Int = 0, to now: String) throws -> (lines: [EditableLine], shown: String, data: Data, result: TextEditResult) {
        let was = try XCTUnwrap(TextEditSession(pdf)).lines(page: 0)[line].text
        let (data, result) = try TextEditSession(pdf)!.replace(page: 0, id: line, was: was, with: now)
        return (try XCTUnwrap(TextEditSession(data)).lines(page: 0), PDFDocument(data: data)?.page(at: 0)?.string ?? "", data, result)
    }

    func testWritesOtherScriptsWithTheSystemFonts() throws {
        for word in ["नमस्ते", "日本語", "สวัสดี", "தமிழ்", "Привет", "Ελλάδα"] {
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
        }
    }

    func testRefusesWhatItCantWrite() throws {
        for text in ["Sample مرحبا", "Sample 😀", "Sample \u{10FFFD}"] {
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
    }

    /// See edit-text-fixtures.test.ts for making the file from your own PDFs.
    func testWritesTheSamePageContentAsTheWebForAFolder() throws {
        guard let path = ProcessInfo.processInfo.environment["EDIT_TEXT_CORPUS"] else { throw XCTSkip("EDIT_TEXT_CORPUS is not set") }
        let folder = URL(fileURLWithPath: path)
        let n = try compare(JSONDecoder().decode(Cases.self, from: Data(contentsOf: folder.appendingPathComponent("edit-text-corpus.json"))), folder: folder)
        print("compared \(n) edits")
    }
}
