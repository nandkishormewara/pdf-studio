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
        let back = try XCTUnwrap(StudioDocument(data: saved, name: "form.pdf"))
        XCTAssertEqual(fields(back, "Full name")[0].widgetStringValue, "Asha Rao")
        XCTAssertEqual(fields(back, "address.country")[0].widgetStringValue, "Oman")
        // stored on the field itself, where other readers look
        let catalog = try XCTUnwrap(back.pdf.documentRef?.catalog)
        // (older systems write the whole name into the field, and an empty value into the ones that were not filled in)
        let stored = values(catalog).filter { !$0.value.isEmpty }.map { ($0.key.components(separatedBy: ".").last!, $0.value) }
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: stored), ["Full name": "Asha Rao", "country": "Oman"])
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
