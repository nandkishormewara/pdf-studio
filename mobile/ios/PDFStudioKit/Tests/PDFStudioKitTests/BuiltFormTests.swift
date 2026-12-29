import PDFKit
import XCTest
@testable import PDFStudioKit

/// A form made with the web app's form builder.
@MainActor final class BuiltFormTests: XCTestCase {
    private func fields(_ doc: StudioDocument, _ name: String) -> [PDFAnnotation] {
        doc.pdf.page(at: 0)!.annotations.filter { $0.fieldName == name }
    }

    func testFillsAFormMadeOnTheWeb() throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.data("built-form.pdf"), name: "form.pdf"))
        XCTAssertEqual(fields(doc, "address.country")[0].choices, ["India", "Oman", "भारत"])
        XCTAssertEqual(fields(doc, "Choice").map(\.buttonWidgetStateString), ["Online", "Classroom"])
        fields(doc, "Full name")[0].widgetStringValue = "Asha Rao"
        fields(doc, "address.country")[0].widgetStringValue = "Oman"
        fields(doc, "Choice")[1].buttonWidgetState = .onState
        fields(doc, "I agree to the terms")[0].buttonWidgetState = .onState

        let saved = try XCTUnwrap(doc.pdfData())
        if let to = ProcessInfo.processInfo.environment["BUILT_FORM_OUT"] { try saved.write(to: URL(fileURLWithPath: to)) }
        let back = try XCTUnwrap(StudioDocument(data: saved, name: "form.pdf"))
        XCTAssertEqual(fields(back, "Full name")[0].widgetStringValue, "Asha Rao")
        XCTAssertEqual(fields(back, "address.country")[0].widgetStringValue, "Oman")
        // stored on the field itself, where other readers look
        let catalog = try XCTUnwrap(back.pdf.documentRef?.catalog)
        // (older systems write the whole name into the field, and an empty value into the ones that were not filled in)
        let stored = values(catalog).filter { !$0.value.isEmpty }.map { ($0.key.components(separatedBy: ".").last!, $0.value) }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: stored), ["Full name": "Asha Rao", "country": "Oman"])
    }

    /// Ticks are stored the way every reader understands, not PDFKit's way.
    func testTicksAreSavedForOtherReaders() throws {
        for (file, box, radio, on) in [("built-form.pdf", "I agree to the terms", "Choice", "/Classroom"), ("form.pdf", "agree", "mode", "/1")] {
            let doc = try XCTUnwrap(StudioDocument(data: Fixtures.data(file), name: file))
            fields(doc, box)[0].buttonWidgetState = .onState
            fields(doc, radio)[1].buttonWidgetState = .onState
            var saved = try XCTUnwrap(doc.pdfData())
            XCTAssertEqual(try states(saved, box), ["/Yes", "/Yes"], file)
            XCTAssertEqual(try states(saved, radio), [on, "/Off", on], file)

            // again from the saved copy: another choice, and the box cleared
            let again = try XCTUnwrap(StudioDocument(data: saved, name: file))
            XCTAssertEqual(fields(again, box)[0].buttonWidgetState, .onState, file)
            XCTAssertEqual(fields(again, radio).map(\.buttonWidgetState), [.offState, .onState], file)
            fields(again, box)[0].buttonWidgetState = .offState
            fields(again, radio)[1].buttonWidgetState = .offState // PDFKit clears the group with it, so first
            fields(again, radio)[0].buttonWidgetState = .onState
            saved = try XCTUnwrap(again.pdfData())
            XCTAssertEqual(try states(saved, box), ["/Off", "/Off"], file)
            let first = try states(saved, radio)
            XCTAssertEqual(first, [first[1], first[1], "/Off"], file)
            XCTAssertNotEqual(first[0], "/Off", file)
        }
    }

    /// Saving a form nobody touched leaves its buttons as they are.
    func testUntouchedButtonsStay() throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.data("form.pdf"), name: "form.pdf"))
        let saved = try XCTUnwrap(doc.pdfData())
        XCTAssertEqual(try states(saved, "mode").dropFirst(), ["/Off", "/Off"])
        XCTAssertEqual(saved.range(of: Data("startxref".utf8), options: .backwards), saved.range(of: Data("startxref".utf8)))
    }

    /// A button field's value, then the state of each of its boxes. Every box must have a drawing for on and for off.
    private func states(_ data: Data, _ name: String) throws -> [String] {
        let file = try XCTUnwrap(PDFObjects(data))
        let form = try XCTUnwrap(file.resolve(file.resolve(file.trailer["/Root"])?["/AcroForm"]))
        guard case .array(let list)? = file.resolve(form["/Fields"]) else { return [] }
        let field = try XCTUnwrap(list.compactMap { file.resolve($0) }.first { file.resolve($0["/T"])?.string == name })
        var boxes = [field]
        if case .array(let kids)? = file.resolve(field["/Kids"]) { boxes = kids.compactMap { file.resolve($0) } }
        for box in boxes {
            guard case .dict(let looks)? = file.resolve(file.resolve(box["/AP"])?["/N"]) else { XCTFail("no drawings"); continue }
            XCTAssertEqual(looks.count, 2)
            XCTAssertTrue(looks.contains { $0.0 == "/Off" })
            XCTAssertTrue(looks.allSatisfy { file.resolve($0.1)?["/BBox"] != nil })
        }
        return [field["/V"].map { $0.text ?? "not a name" } ?? "/Off"] + boxes.map { $0["/AS"]?.text ?? "none" }
    }

    /// The text and choice fields that have a value, by the last part of their name.
    private func values(_ catalog: CGPDFDictionaryRef) -> [String: String] {
        var out: [String: String] = [:]
        func string(_ d: CGPDFDictionaryRef, _ key: String) -> String? {
            var s: CGPDFStringRef?
            return CGPDFDictionaryGetString(d, key, &s) ? s.flatMap { CGPDFStringCopyTextString($0) as String? } : nil
        }
        func walk(_ list: CGPDFArrayRef) {
            for i in 0..<CGPDFArrayGetCount(list) {
                var d: CGPDFDictionaryRef?, kids: CGPDFArrayRef?, type: UnsafePointer<Int8>?
                guard CGPDFArrayGetDictionary(list, i, &d), let d else { continue }
                if CGPDFDictionaryGetName(d, "FT", &type), let type, ["Tx", "Ch"].contains(String(cString: type)) {
                    if let name = string(d, "T"), let v = string(d, "V") { out[name] = v }
                } else if CGPDFDictionaryGetArray(d, "Kids", &kids), let kids { walk(kids) }
            }
        }
        var form: CGPDFDictionaryRef?, list: CGPDFArrayRef?
        if CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form, CGPDFDictionaryGetArray(form, "Fields", &list), let list { walk(list) }
        return out
    }
}
