import PDFKit
import XCTest
@testable import PDFStudioKit

/// Typed text in any script is saved as text with its fonts, not as a picture.
@MainActor
final class NonLatinTextTests: XCTestCase {
    static let samples = ["hi": "छात्र का उत्तर सही है", "ar": "إجابة الطالب صحيحة", "zh": "学生的答案是正确的", "ja": "正しい答えです", "ko": "정답입니다", "emoji": "Good 👍 work"]

    func testSavedTextCanBeReadBack() throws {
        for (name, text) in Self.samples {
            for kind in [AnnotationKind.freetext, .stamp] {
                let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 1), name: "t"))
                doc.add(Annotation(id: "t-1", page: 0, kind: kind, color: "#e5484d", strokeWidth: 1, rect: Box(x: 100, y: 100, w: 260, h: 40), text: text, fontSize: 16, author: "User 1"))
                for mode in [StudioDocument.SaveMode.editable, .flattened] {
                    let data = try XCTUnwrap(doc.pdfData(mode))
                    XCTAssertEqual(doc.annotation(id: "t-1")?.text, text)
                    if mode == .flattened, name != "emoji" { // PDFKit's flattening loses which character an emoji was
                        // compatibility forms: Apple's Chinese font names some characters by their radical
                        let read = try XCTUnwrap(PDFDocument(data: data)?.string).precomposedStringWithCompatibilityMapping
                        XCTAssertTrue(read.contains(text.precomposedStringWithCompatibilityMapping), "\(name) \(kind): \(read)")
                    }
                    if let dir = ProcessInfo.processInfo.environment["PDFSTUDIO_KEEP"] {
                        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(kind.rawValue)-\(mode == .editable ? "editable" : "flattened").pdf"))
                    }
                }
            }
        }
    }
}
