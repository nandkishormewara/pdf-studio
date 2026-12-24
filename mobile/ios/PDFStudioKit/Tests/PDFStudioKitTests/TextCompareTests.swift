import Foundation
import XCTest
@testable import PDFStudioKit

/// mobile/shared/compare/cases.json: the same cases the web and Android tests run.
final class TextCompareTests: XCTestCase {
    private struct Page: Decodable {
        struct Line: Decodable { let text: String, box: Box, words: [TextWord] }
        let width: Double, height: Double, lines: [Line]
    }
    private struct Case: Decodable {
        struct NoText: Decodable { let before: [Int], after: [Int] }
        let name: String, ignoreCase: Bool, before: [Page], after: [Page], expected: [[String]], noText: NoText
    }

    private func content(_ pages: [Page]) -> [PageTextContent] {
        pages.enumerated().map { i, p in
            PageTextContent(page: i + 1, width: p.width, height: p.height, lines: p.lines.map { TextLine(text: $0.text, box: $0.box, font: "", size: 0, words: $0.words) })
        }
    }

    private func page(_ lines: [String]) -> PageTextContent {
        PageTextContent(page: 1, width: 612, height: 792, lines: lines.enumerated().map { i, text in
            var x = 72.0
            let words = text.split(separator: " ").map { w -> TextWord in
                defer { x += Double(w.count + 1) * 6 }
                return TextWord(text: String(w), box: Box(x: x, y: 150 + Double(i) * 14, w: Double(w.count) * 6, h: 12))
            }
            return TextLine(text: text, box: Box(x: 72, y: 150 + Double(i) * 14, w: x - 78, h: 12), font: "", size: 0, words: words)
        })
    }

    func testSharedCases() throws {
        struct File: Decodable { let cases: [Case] }
        let cases = try JSONDecoder().decode(File.self, from: Fixtures.data("compare/cases.json")).cases
        XCTAssertEqual(cases.count, 19)
        for c in cases {
            let r = TextCompare.compare(content(c.before), content(c.after), ignoreCase: c.ignoreCase)
            XCTAssertEqual(r.changes.map { [$0.kind.rawValue, $0.before.text, $0.after.text] }, c.expected, c.name)
            XCTAssertEqual(r.noTextBefore, c.noText.before, c.name)
            XCTAssertEqual(r.noTextAfter, c.noText.after, c.name)
        }
    }

    func testMarksOneBoxPerLineAndSaysWhereAMissingWordWouldBe() {
        let r = TextCompare.compare([page(["one two", "three four"])], [page(["one", "four"])])
        XCTAssertEqual(r.changes, [.init(kind: .removed,
            before: .init(text: "two three", words: 2, marks: [.init(page: 0, box: Box(x: 96, y: 150, w: 18, h: 12)), .init(page: 0, box: Box(x: 72, y: 164, w: 30, h: 12))], page: 0, y: 150),
            after: .init(text: "", words: 0, marks: [], page: 0, y: 150))])
        XCTAssertEqual([r.added, r.removed], [0, 2])
    }

    func testLongDocumentsAreQuick() {
        let text = (0..<6000).map { "clause \($0) says that the parties agree on item \($0 * 7)" }
        let edited = text.enumerated().flatMap { i, l in i % 500 == 250 ? [l.replacingOccurrences(of: "agree", with: "disagree")] : i % 1000 == 3 ? [] : [l] }
        let start = clock() // processor time: a busy CI simulator can make the wall clock run on
        let r = TextCompare.compare([page(text)], [page(edited)])
        XCTAssertLessThan(Double(clock() - start) / Double(CLOCKS_PER_SEC), 10) // without optimisation
        XCTAssertEqual(r.changes.count, 18)
    }

    @MainActor func testComparesRealDocuments() throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 2), name: "a.pdf"))
        XCTAssertEqual(TextCompare.compare(doc.extractText(), doc.extractText()).changes, [])
        let short = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 1), name: "b.pdf"))
        let r = TextCompare.compare(doc.extractText(), short.extractText())
        XCTAssertGreaterThan(r.removed, 0)
        XCTAssertEqual(r.changes.last?.before.page, 1)
    }

    #if os(iOS)
    /// Marks are placed by page units, pages are drawn from PDF space: the ink must be inside the words' boxes.
    @MainActor func testDrawnPagesLineUpWithTheirMarks() async throws {
        for rotation in [0, 90, 180, 270] {
            let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 1, rotation: rotation, crop: CGRect(x: 20, y: 30, width: 560, height: 740)), name: "r.pdf"))
            let page = try XCTUnwrap(doc.extractText().first)
            let box = try XCTUnwrap(page.lines.first?.box)
            let drawn = await PageDrawing.image(doc, 0, width: Int(page.width))
            let image = try XCTUnwrap(drawn)
            XCTAssertEqual(Double(image.height), page.height, accuracy: 1.5, "\(rotation)")
            let ctx = try XCTUnwrap(CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
                                              space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let px = try XCTUnwrap(ctx.data).assumingMemoryBound(to: UInt8.self)
            var dark = 0
            for y in max(0, Int(box.y))..<min(image.height, Int(box.maxY)) { for x in max(0, Int(box.x))..<min(image.width, Int(box.maxX)) where px[y * image.width + x] < 128 { dark += 1 } }
            XCTAssertGreaterThan(dark, 20, "\(rotation)")
        }
    }

    @MainActor func testOverlayTellsWhetherPagesDiffer() async throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 2), name: "a.pdf"))
        let first = await PageDrawing.image(doc, 0, width: 600), second = await PageDrawing.image(doc, 1, width: 600)
        let a = try XCTUnwrap(first), b = try XCTUnwrap(second)
        XCTAssertEqual(PageDrawing.overlay(a, a)?.differs, false)
        XCTAssertEqual(PageDrawing.overlay(a, b)?.differs, true)
    }
    #endif
}
