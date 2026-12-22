import PDFKit
import XCTest
@testable import PDFStudioKit

/// Signed PDFs (mobile/shared/signed): marks and form entries go after the signed bytes. Set PDFSTUDIO_KEEP to a folder
/// to check the signatures themselves with server/tests/check_signed.py.
@MainActor
final class SignedPdfTests: XCTestCase {
    private func sample(_ name: String) throws -> Data { try Fixtures.data("signed/\(name).pdf") }
    private let box = Annotation(id: "box-1", page: 0, kind: .rect, color: "#e5484d", strokeWidth: 2, rect: Box(x: 100, y: 300, w: 80, h: 40),
                                 comment: "Checked", author: "User 1")

    private func keep(_ data: Data, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PDFSTUDIO_KEEP"] else { return }
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".pdf"))
    }

    private func field(_ doc: StudioDocument) -> PDFAnnotation? { doc.pdf.page(at: 0)?.annotations.first { $0.fieldName == "name" } }

    func testChangesAreAddedAfterTheSignature() throws {
        for kind in ["signed", "signed-streams"] {
            let data = try sample(kind)
            let doc = try XCTUnwrap(StudioDocument(data: data, name: kind))
            XCTAssertTrue(doc.isSigned && doc.keepsSignatures, kind)
            XCTAssertEqual(doc.pdfData(), data, "an unchanged copy is the file itself: \(kind)")

            doc.add(box)
            doc.update("mark-1") { $0.color = "#5ab0ff" }
            field(doc)?.widgetStringValue = "Ravi"
            let one = try XCTUnwrap(doc.pdfData())
            keep(one, "\(kind)-marks")
            XCTAssertEqual(one.prefix(data.count), data, kind)
            let again = try XCTUnwrap(StudioDocument(data: one, name: kind))
            XCTAssertTrue(again.isSigned, kind)
            XCTAssertEqual(again.annotations.map(\.id).sorted(), ["box-1", "mark-1"], kind)
            XCTAssertEqual(again.annotation(id: "mark-1")?.color, "#5ab0ff", kind)
            XCTAssertEqual(again.annotation(id: "box-1")?.comment, "Checked", kind)
            XCTAssertEqual(field(again)?.widgetStringValue, "Ravi", kind)

            again.remove("mark-1")
            again.add(Annotation(id: "note-1", page: 0, kind: .note, color: "#ffd84d", rect: Box(x: 300, y: 300, w: 22, h: 22), comment: "Größe", author: "User 1"))
            let two = try XCTUnwrap(again.pdfData())
            keep(two, "\(kind)-again")
            XCTAssertEqual(two.prefix(one.count), one, kind)
            let last = try XCTUnwrap(StudioDocument(data: two, name: kind))
            XCTAssertEqual(last.annotations.map(\.id).sorted(), ["box-1", "note-1"], kind)
            XCTAssertEqual(last.annotation(id: "note-1")?.comment, "Größe", kind)
            XCTAssertEqual(field(last)?.widgetStringValue, "Ravi", kind)
            XCTAssertEqual(last.pdf.page(at: 0)?.annotations.filter { $0.type == "Link" }.count, 1, kind)
        }
    }

    func testCertifiedDocumentsAndPageChanges() throws {
        let certified = try XCTUnwrap(StudioDocument(data: sample("certified"), name: "c"))
        field(certified)?.widgetStringValue = "Ravi"
        XCTAssertTrue(certified.keepsSignatures)
        keep(try XCTUnwrap(certified.pdfData()), "certified-form")
        certified.add(box)
        XCTAssertFalse(certified.keepsSignatures)
        let locked = try XCTUnwrap(StudioDocument(data: sample("locked"), name: "l"))
        XCTAssertTrue(locked.keepsSignatures)
        field(locked)?.widgetStringValue = "Ravi"
        XCTAssertFalse(locked.keepsSignatures)

        let doc = try XCTUnwrap(StudioDocument(data: sample("signed"), name: "s"))
        try doc.editPages([.rotate(page: 0)])
        XCTAssertFalse(doc.keepsSignatures)
        let rewritten = try XCTUnwrap(doc.pdfData())
        XCTAssertFalse(try XCTUnwrap(StudioDocument(data: rewritten, name: "s")).isSigned)
        doc.undo()
        XCTAssertTrue(doc.keepsSignatures)
        XCTAssertFalse(try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 1), name: "p")).isSigned)
    }
}
