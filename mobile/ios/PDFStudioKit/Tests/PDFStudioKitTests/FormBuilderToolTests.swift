import PDFKit
import XCTest
@testable import PDFStudioKit

/// The state behind the Build a form tool.
@MainActor final class FormBuilderToolTests: XCTestCase {
    private func open() async throws -> (StudioDocument, FormBuilder) {
        let doc = StudioDocument(data: try Fixtures.pdf(pages: 2), name: "form.pdf")!, builder = FormBuilder()
        builder.follow(doc)
        return (doc, builder)
    }

    private func wait(_ what: String, _ done: () -> Bool) async throws {
        for _ in 0..<200 where !done() { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(done(), what)
    }

    func testQuickChangesFollowEachOther() async throws {
        let (doc, b) = try await open()
        b.add(page: 0, rect: Box(x: 40, y: 100, w: 100, h: 20))
        try await wait("added") { b.selected != nil }
        for i in 1...20 {
            b.place(try XCTUnwrap(b.selected), at: Box(x: 40, y: 100 + Double(i) * 10, w: 100 + Double(i), h: 20))
            if i % 3 == 0 { try await Task.sleep(for: .milliseconds(15)) }
            XCTAssertEqual(b.fields[0].rect.y, 100 + Double(i) * 10, accuracy: 0.1, "it doesn't jump back while a move is waiting")
        }
        b.duplicate(try XCTUnwrap(b.selected))
        try await wait("copied") { b.fields.count == 2 }
        XCTAssertNil(b.problem)
        XCTAssertEqual(b.fields[0].rect.y, 300, accuracy: 0.1)
        XCTAssertEqual(b.selectedID, b.fields.first { $0.rect.y != b.fields[0].rect.y }?.id, "the copy is selected")
        b.remove(try XCTUnwrap(b.selected))
        try await wait("removed") { b.fields.count == 1 && b.selectedID == nil }
        doc.undo()
        b.follow(doc)
        try await wait("back again") { b.fields.count == 2 }
    }

    func testRadioButtonsJoinTheSelectedGroup() async throws {
        let (doc, b) = try await open()
        defer { withExtendedLifetime(doc) {} }
        b.kind = .radio
        for y in [100.0, 130] {
            b.add(page: 0, rect: Box(x: 400, y: y, w: 16, h: 16))
            try await wait("added") { b.selected.map { abs($0.rect.y - y) < 1 } == true }
        }
        XCTAssertEqual(Set(b.fields.map(\.name)).count, 1)
        b.selectedID = nil
        b.add(page: 0, rect: Box(x: 400, y: 160, w: 16, h: 16))
        try await wait("added") { b.fields.count == 3 }
        XCTAssertEqual(Set(b.fields.map(\.name)).count, 2, "nothing selected starts a group")
    }

    func testSettingsSaveOnlyWhatDiffers() async throws {
        let (doc, b) = try await open()
        defer { withExtendedLifetime(doc) {} }
        b.add(page: 0, rect: Box(x: 40, y: 100, w: 100, h: 20))
        try await wait("added") { b.selected != nil }
        let field = try XCTUnwrap(b.selected)
        XCTAssertEqual(FormFieldDraft(field).change, FormFieldChange())
        var draft = FormFieldDraft(field)
        draft.name = "Full name"; draft.isRequired = true; draft.maxLength = "30"; draft.fontSize = "200"
        XCTAssertEqual(draft.change, FormFieldChange(name: "Full name", isRequired: true, maxLength: 30, fontSize: 72))
        try await b.save(field, draft.change)
        XCTAssertEqual(b.selected?.name, "Full name")
        XCTAssertEqual(b.selected?.maxLength, 30)
        draft.name = ""
        do { try await b.save(field, draft.change); XCTFail("a field needs a name") } catch { XCTAssertEqual(error as? FormBuilderError, .emptyName) }
    }

    #if canImport(UIKit)
    func testATouchBeforeTheViewCaughtUpIsLeftOut() async throws {
        let (doc, _) = try await open()
        let view = StudioPDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 600))
        view.setDocument(doc)
        view.layoutIfNeeded()
        let middle = CGPoint(x: 200, y: 200)
        XCTAssertEqual(view.pageLocation(middle)?.0, 0)
        let old = try XCTUnwrap(doc.pdf.page(at: 0))
        _ = try await doc.addField(NewFormField(page: 0, rect: Box(x: 40, y: 100, w: 100, h: 20), type: .text, name: "Name"))
        XCTAssertNil(doc.pdf.position(of: old), "a page of the version before has no place in this one")
        // as PDFView does for a moment
        view.pdfView.document = old.document
        view.pdfView.layoutDocumentView()
        XCTAssertNil(view.pageLocation(middle), "no page, instead of one that doesn't exist")
    }
    #endif
}
