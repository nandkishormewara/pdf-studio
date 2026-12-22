import PDFKit
import XCTest
@testable import PDFStudioKit

@MainActor
final class OutlineTests: XCTestCase {
    /// Three Letter pages: a chapter with a section 200 down page 2, and a chapter on page 3.
    private func sample() throws -> StudioDocument {
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let data = NSMutableData()
        let ctx = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for _ in 0..<3 { ctx.beginPDFPage(nil); ctx.endPDFPage() }
        ctx.closePDF()
        // a new document: PDFKit doesn't write an outline set on a loaded one
        let loaded = try XCTUnwrap(PDFDocument(data: data as Data)), pdf = PDFDocument()
        for i in 0..<3 { pdf.insert(try XCTUnwrap(loaded.page(at: i)), at: i) }
        func entry(_ title: String, _ page: Int, _ y: CGFloat) throws -> PDFOutline {
            let o = PDFOutline(); o.label = title
            o.destination = PDFDestination(page: try XCTUnwrap(pdf.page(at: page)), at: CGPoint(x: 0, y: y))
            return o
        }
        let root = PDFOutline(), one = try entry("Chapter 1", 0, 792)
        one.insertChild(try entry("भाग 1.1", 1, 592), at: 0)
        root.insertChild(one, at: 0)
        root.insertChild(try entry("Chapter 2", 2, 692), at: 1)
        pdf.outlineRoot = root
        return try XCTUnwrap(StudioDocument(data: XCTUnwrap(pdf.dataRepresentation()), name: "outline.pdf"))
    }

    func testReadsNestedEntries() throws {
        XCTAssertEqual(try sample().outline, [
            OutlineEntry(title: "Chapter 1", level: 0, page: 0, y: 0),
            OutlineEntry(title: "भाग 1.1", level: 1, page: 1, y: 200),
            OutlineEntry(title: "Chapter 2", level: 0, page: 2, y: 100),
        ])
    }

    func testFollowsPageChangesAndSaves() throws {
        let doc = try sample()
        try doc.insertBlankPage(at: 0)
        XCTAssertEqual(doc.outline.map(\.page), [1, 2, 3])
        let saved = try XCTUnwrap(StudioDocument(data: XCTUnwrap(doc.pdfData(.editable)), name: "saved.pdf"))
        XCTAssertEqual(saved.outline.map(\.page), [1, 2, 3])
        XCTAssertEqual(saved.outline.map(\.title), ["Chapter 1", "भाग 1.1", "Chapter 2"])
    }

    func testNoOutline() throws {
        var box = CGRect(x: 0, y: 0, width: 100, height: 100)
        let data = NSMutableData()
        let ctx = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        ctx.beginPDFPage(nil); ctx.endPDFPage(); ctx.closePDF()
        XCTAssertEqual(try XCTUnwrap(StudioDocument(data: data as Data, name: "a.pdf")).outline, [])
    }
}
