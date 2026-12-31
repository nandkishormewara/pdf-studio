#if canImport(UIKit)
import XCTest
@testable import PDFStudioKit

/// When a second touch means zooming, and when it is a resting hand.
@MainActor final class TwoFingerTests: XCTestCase {
    func testWhenASecondFingerZooms() {
        XCTAssertTrue(DrawingOverlay.startsZoom(pencil: false, moved: 0))
        XCTAssertTrue(DrawingOverlay.startsZoom(pencil: false, moved: 8), "the first finger of a pinch moves a little")
        XCTAssertFalse(DrawingOverlay.startsZoom(pencil: false, moved: 40), "a line that is being drawn goes on")
        XCTAssertFalse(DrawingOverlay.startsZoom(pencil: true, moved: 0), "a hand rests beside the pencil")
    }
}
#endif
