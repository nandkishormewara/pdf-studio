import PDFKit
import XCTest
@testable import PDFStudioKit

/// Password-protected PDFs (mobile/shared/encrypted): opened, changed and saved with the same protection.
@MainActor
final class ProtectedPdfTests: XCTestCase {
    private let kinds = ["rc4-40", "rc4-128", "aes-128", "aes-256-r5", "aes-256"]

    private func sample(_ name: String) throws -> Data { try Fixtures.data("encrypted/\(name).pdf") }

    private func box() -> Annotation {
        Annotation(id: "box-1", page: 0, kind: .rect, color: "#e5484d", strokeWidth: 2, rect: Box(x: 70, y: 70, w: 100, h: 40), comment: "Größe (ok)", author: "User 1")
    }

    private func keep(_ data: Data, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["PDFSTUDIO_KEEP"] else { return }
        try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent(name + ".pdf"))
    }

    func testCopiesKeepThePasswords() throws {
        for kind in kinds {
            let doc = try XCTUnwrap(StudioDocument(data: sample(kind), name: kind))
            XCTAssertTrue(doc.isLocked, kind)
            XCTAssertNil(doc.pdfData(), kind)
            XCTAssertFalse(doc.unlock(password: "nope"), kind)
            XCTAssertTrue(doc.unlock(password: "user"), kind)
            XCTAssertFalse(doc.isLocked, kind)
            XCTAssertEqual(doc.annotations.map(\.id), ["mark-1"], kind)
            doc.add(box())
            for mode in [StudioDocument.SaveMode.editable, .flattened] {
                if mode == .flattened, !doc.permissions.modify { XCTAssertNil(doc.pdfData(mode), kind); continue } // rc4-40 forbids it
                let out = try XCTUnwrap(doc.pdfData(mode), "\(kind) \(mode)")
                keep(out, "\(kind)-\(mode)")
                XCTAssertNil(out.range(of: Data("box-1".utf8)), kind)
                XCTAssertTrue(try XCTUnwrap(PDFDocument(data: out)).isLocked, kind)
                for (password, owner) in [("user", false), ("owner", true)] {
                    XCTAssertEqual(PDFProtection(data: out, password: password)?.isOwner, owner, kind)
                    let again = try XCTUnwrap(StudioDocument(data: out, name: kind, password: password))
                    XCTAssertFalse(again.isLocked, kind)
                    XCTAssertTrue(again.pdf.string?.contains("Secret page (one)") == true, kind)
                    if mode == .editable {
                        XCTAssertEqual(again.annotation(id: "box-1")?.comment, "Größe (ok)", kind)
                        XCTAssertEqual(again.annotation(id: "mark-1")?.comment, doc.annotation(id: "mark-1")?.comment, kind)
                    }
                }
            }
        }
    }

    func testPagesTakenOutStayProtected() throws {
        let doc = try XCTUnwrap(StudioDocument(data: sample("aes-256"), name: "a", password: "user"))
        try doc.insertBlankPage(at: 1)
        try doc.editPages([.rotate(page: 0)])
        let out = try doc.extractPages([0])
        XCTAssertTrue(try XCTUnwrap(PDFDocument(data: out)).isLocked)
        let again = try XCTUnwrap(StudioDocument(data: out, name: "b", password: "owner"))
        XCTAssertEqual(again.pageCount, 1)
        XCTAssertEqual(again.pdf.page(at: 0)?.rotation, 90)
        XCTAssertEqual(again.annotations.map(\.id), ["mark-1"])
    }

    func testRestrictionsNeedTheOwnerPassword() throws {
        for kind in ["restricted-aes-128", "restricted-aes-256"] {
            let doc = try XCTUnwrap(StudioDocument(data: sample(kind), name: kind))
            XCTAssertFalse(doc.isLocked, kind)
            XCTAssertEqual(doc.permissions, PDFPermissions(modify: false, annotate: false, fillForms: false, assemble: false, copy: false), kind)
            doc.add(box())
            XCTAssertNil(doc.annotation(id: "box-1"), kind)
            XCTAssertThrowsError(try doc.editPages([.rotate(page: 0)])) { XCTAssertEqual($0 as? PageEditError, .notAllowed) }
            XCTAssertNil(doc.pdfData(.flattened), kind)
            XCTAssertNotNil(doc.pdfData(), "an unchanged copy is fine: \(kind)")
            XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.first { $0.type == "Widget" }?.isReadOnly, true, kind)

            XCTAssertFalse(doc.unlock(password: "nope"), kind)
            XCTAssertTrue(doc.unlock(password: "owner"), kind)
            XCTAssertEqual(doc.permissions, PDFPermissions(), kind)
            XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.first { $0.type == "Widget" }?.isReadOnly, false, kind)
            doc.add(box())
            doc.update("mark-1") { $0.color = "#5ab0ff" }
            let out = try XCTUnwrap(doc.pdfData(), kind)
            XCTAssertNotNil(doc.pdfData(.flattened), kind)
            keep(out, "\(kind)-editable")
            let again = try XCTUnwrap(StudioDocument(data: out, name: kind))
            XCTAssertFalse(again.isLocked, kind) // still opens without a password
            XCTAssertFalse(again.permissions.annotate, kind) // and is still restricted
            XCTAssertEqual(again.annotations.map(\.id).sorted(), ["box-1", "mark-1"], kind)
            XCTAssertEqual(again.annotation(id: "mark-1")?.color, "#5ab0ff", kind)
        }
    }

    /// Reviewer markup laid over a restricted document shows, though the document itself can't be changed.
    func testMergedMarkupShowsOnARestrictedDocument() throws {
        let doc = try XCTUnwrap(StudioDocument(data: sample("restricted-aes-256"), name: "r"))
        let other = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 1), name: "o"))
        other.add(box())
        try doc.mergeXFDF(other.exportXFDF())
        XCTAssertNotNil(doc.annotation(id: "box-1"))
        XCTAssertEqual(doc.pdf.page(at: 0)?.annotations.filter { $0.type != "Widget" && $0.type != "Link" }.count, 2)
        XCTAssertNil(doc.pdfData())
    }
}
