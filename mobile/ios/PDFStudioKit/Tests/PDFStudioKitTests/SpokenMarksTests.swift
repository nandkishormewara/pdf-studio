import XCTest
@testable import PDFStudioKit

final class SpokenMarksTests: XCTestCase {
    func testWhatVoiceOverSaysForAMark() {
        var a = Annotation(page: 0, kind: .rect, color: "#e5484d", author: "Asha")
        XCTAssertEqual(a.spokenDescription, "Rectangle by Asha")
        a.comment = " Please check \n"
        XCTAssertEqual(a.spokenDescription, "Rectangle by Asha. Please check")
        a.kind = .note; a.author = ""; a.comment = nil; a.text = ""
        XCTAssertEqual(a.spokenDescription, "Note")
    }
}
