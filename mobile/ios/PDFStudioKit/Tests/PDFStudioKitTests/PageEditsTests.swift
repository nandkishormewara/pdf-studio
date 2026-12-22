import PDFKit
@testable import PDFStudioKit
import XCTest

final class PageEditsTests: XCTestCase {
    private let letter = PageGeometry(crop: CGRect(x: 0, y: 0, width: 612, height: 792), rotation: 0)

    private func mark(_ page: Int, _ kind: AnnotationKind = .rect, _ rect: Box = Box(x: 100, y: 50, w: 40, h: 20)) -> Annotation {
        Annotation(id: "m\(page)-\(kind.rawValue)", page: page, kind: kind, color: "#e5484d", rect: rect, author: "User 1")
    }

    func testRotationFollowsThePdfPointsUnderTheMark() throws {
        for start in [0, 90, 180, 270] {
            for cw in [true, false] {
                let g = PageGeometry(crop: CGRect(x: 10, y: 20, width: 612, height: 792), rotation: start)
                let pdf = [CGPoint(x: 110, y: 700), CGPoint(x: 300, y: 21), CGPoint(x: 621, y: 400)]
                let ink = Annotation(page: 0, kind: .ink, color: "#000000", paths: [pdf.map(g.toPage)], author: "User 1")
                let r = try PageEdits.apply([.rotate(page: 0, clockwise: cw)], geometries: [g], annotations: [ink])
                XCTAssertEqual(r.pages[0].geometry.rotation, (start + (cw ? 90 : 270)) % 360)
                for (p, q) in zip(r.annotations[0].paths![0], pdf) {
                    let want = r.pages[0].geometry.toPage(q)
                    assertClose(p.x, want.x, 1e-6, "x \(start) \(cw)")
                    assertClose(p.y, want.y, 1e-6, "y \(start) \(cw)")
                }
            }
        }
    }

    func testShapesTurnAndTextStaysUpright() throws {
        let marks = [mark(0), mark(0, .redact), mark(0, .freetext, Box(x: 100, y: 50, w: 120, h: 30)),
                     mark(0, .note, Box(x: 300, y: 300, w: 22, h: 22))]
        let r = try PageEdits.apply([.rotate(page: 0)], geometries: [letter], annotations: marks).annotations
        XCTAssertEqual(r[0].rect, Box(x: 722, y: 100, w: 20, h: 40))
        XCTAssertEqual(r[1].rect, Box(x: 722, y: 100, w: 20, h: 40))
        XCTAssertEqual(r[2].rect, Box(x: 667, y: 145, w: 120, h: 30))
        XCTAssertEqual(r[3].rect, Box(x: 470, y: 300, w: 22, h: 22))
        let four = try PageEdits.apply(Array(repeating: .rotate(page: 0), count: 4), geometries: [letter], annotations: marks)
        XCTAssertEqual(four.annotations.map(\.rect), marks.map(\.rect))
    }

    func testCalloutLineStillMeetsTheBox() throws {
        let box = Box(x: 300, y: 100, w: 120, h: 40)
        let line = [Pt(x: 150, y: 300), Pt(x: 200, y: 200), Pt(x: 300, y: 120)]
        let outer = Box.union([box, Box.bounding(line)!])!
        let a = Annotation(page: 0, kind: .freetext, color: "#e5484d", rect: outer, text: "See here",
                           inset: [box.x - outer.x, box.y - outer.y, outer.maxX - box.maxX, outer.maxY - box.maxY],
                           callout: line, author: "User 1")
        let r = try PageEdits.apply([.rotate(page: 0)], geometries: [letter], annotations: [a]).annotations[0]
        let i = r.inset!, o = r.rect!
        let b = Box(x: o.x + i[0], y: o.y + i[1], w: o.w - i[0] - i[2], h: o.h - i[1] - i[3])
        assertClose(b.w, 120); assertClose(b.h, 40)
        XCTAssertEqual(r.callout![0], Pt(x: 492, y: 150))
        let e = r.callout![2]
        XCTAssertTrue(e.x == b.x || abs(e.x - b.maxX) < 1e-6 || e.y == b.y || abs(e.y - b.maxY) < 1e-6, "\(e) on \(b)")
    }

    func testDeleteMoveAndOrder() throws {
        let marks = (0..<4).map { mark($0) }
        let pages = Array(repeating: letter, count: 4)
        let del = try PageEdits.apply([.delete(page: 1)], geometries: pages, annotations: marks)
        XCTAssertEqual(del.pages.map(\.source), [0, 2, 3])
        XCTAssertEqual(del.annotations.map(\.page), [0, 1, 2])
        XCTAssertEqual(try PageEdits.apply([.move(from: 3, to: 0)], geometries: pages, annotations: marks).annotations.map(\.page), [1, 2, 3, 0])
        XCTAssertEqual(try PageEdits.apply([.move(from: 0, to: 2)], geometries: pages, annotations: marks).annotations.map(\.page), [2, 0, 1, 3])
        XCTAssertThrowsError(try PageEdits.apply([.delete(page: 0)], geometries: [letter], annotations: []))
        XCTAssertThrowsError(try PageEdits.apply([.rotate(page: 4)], geometries: pages, annotations: []))
    }

    // MARK: - On a real document

    private func texts(_ pdf: PDFDocument) -> [String] {
        (0..<pdf.pageCount).map { (pdf.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    private func sample(_ n: Int) -> String { "Sample page \(n) for PDF Studio" }

    @MainActor func testEditsUndoRedoAndSave() throws {
        let doc = StudioDocument(data: Fixtures.pdf(pages: 3), name: "a.pdf")!
        for p in 0..<3 { doc.add(mark(p)) }
        let before = doc.annotations
        try doc.editPages([.delete(page: 0), .move(from: 1, to: 0), .rotate(page: 0)])
        XCTAssertEqual(texts(doc.pdf), [sample(3), sample(2)])
        XCTAssertEqual(doc.pdf.page(at: 0)?.rotation, 90)
        XCTAssertEqual(doc.annotations.map(\.id), ["m1-rect", "m2-rect"])
        XCTAssertEqual(doc.annotations.map(\.page), [1, 0])

        // saved and opened again: same pages, same marks, same ids
        let again = StudioDocument(data: try XCTUnwrap(doc.pdfData()), name: "b.pdf")!
        XCTAssertEqual(texts(again.pdf), [sample(3), sample(2)])
        XCTAssertEqual(again.pdf.page(at: 0)?.rotation, 90)
        XCTAssertEqual(Set(again.annotations.map(\.id)), ["m1-rect", "m2-rect"])
        XCTAssertEqual(again.annotations.first { $0.id == "m2-rect" }?.page, 0)

        doc.undo()
        XCTAssertEqual(texts(doc.pdf), [sample(1), sample(2), sample(3)])
        XCTAssertEqual((0..<3).map { doc.pdf.page(at: $0)!.rotation }, [0, 0, 0])
        XCTAssertEqual(doc.annotations, before)
        for p in 0..<3 { XCTAssertEqual(doc.pdf.page(at: p)?.annotations.count, 1, "page \(p)") }
        let undone = StudioDocument(data: try XCTUnwrap(doc.pdfData()), name: "c.pdf")!
        XCTAssertEqual(texts(undone.pdf), [sample(1), sample(2), sample(3)])
        XCTAssertEqual(undone.annotations.count, 3)

        doc.redo()
        XCTAssertEqual(texts(doc.pdf), [sample(3), sample(2)])
        XCTAssertEqual(doc.annotations.map(\.page), [1, 0])
    }

    @MainActor func testARejectedEditChangesNothing() throws {
        let doc = StudioDocument(data: Fixtures.pdf(pages: 2), name: "a.pdf")!
        XCTAssertThrowsError(try doc.editPages([.delete(page: 0), .delete(page: 0)])) { XCTAssertEqual($0 as? PageEditError, .lastPage) }
        XCTAssertEqual(doc.pageCount, 2)
        XCTAssertFalse(doc.canUndo)
        try doc.editPages([.move(from: 1, to: 1)])
        XCTAssertFalse(doc.canUndo)
    }

    @MainActor func testInsertBlankAndAnotherPDF() throws {
        let doc = StudioDocument(data: Fixtures.pdf(pages: 2), name: "a.pdf")!
        doc.add(mark(1))
        try doc.insertBlankPage(at: 1)
        XCTAssertEqual(texts(doc.pdf), [sample(1), "", sample(2)])
        XCTAssertEqual(doc.geometry(page: 1).size, CGSize(width: 612, height: 792))
        XCTAssertEqual(doc.annotations[0].page, 2)

        let other = StudioDocument(data: Fixtures.pdf(pages: 1), name: "b.pdf")!
        other.add(mark(0, .ellipse))
        let bytes = try XCTUnwrap(other.pdfData())
        XCTAssertEqual(try doc.insertPages(from: bytes, at: 0), 1)
        XCTAssertEqual(try doc.insertPages(from: bytes, at: 5 - 1), 1)
        XCTAssertEqual(texts(doc.pdf), [sample(1), sample(1), "", sample(2), sample(1)])
        XCTAssertEqual(Set(doc.annotations.map(\.id)).count, 3, "the same file twice gets separate ids")
        XCTAssertEqual(doc.annotations.map(\.page).sorted(), [0, 3, 4])

        let again = StudioDocument(data: try XCTUnwrap(doc.pdfData()), name: "c.pdf")!
        XCTAssertEqual(texts(again.pdf), texts(doc.pdf))
        XCTAssertEqual(again.annotations.map(\.page).sorted(), [0, 3, 4])

        doc.undo(); doc.undo(); doc.undo()
        XCTAssertEqual(texts(doc.pdf), [sample(1), sample(2)])
        XCTAssertEqual(doc.annotations[0].page, 1)
        XCTAssertThrowsError(try doc.insertPages(from: Data("no".utf8), at: 0))
    }

    @MainActor func testExtractLeavesTheDocumentAlone() throws {
        let doc = StudioDocument(data: Fixtures.pdf(pages: 3), name: "a.pdf")!
        for p in 0..<3 { doc.add(mark(p)) }
        let out = StudioDocument(data: try doc.extractPages([2, 0]), name: "x.pdf")!
        XCTAssertEqual(texts(out.pdf), [sample(3), sample(1)])
        XCTAssertEqual(out.annotations.sorted { $0.page < $1.page }.map(\.id), ["m2-rect", "m0-rect"])
        XCTAssertEqual(doc.pageCount, 3)
        XCTAssertEqual(doc.annotations.count, 3)
        XCTAssertThrowsError(try doc.extractPages([]))
    }
}
