#if canImport(UIKit)
import PDFKit
import UIKit
import XCTest
@testable import PDFStudioKit

/// Runs in the iOS Simulator only: PDFKit's layers for new marks, and where a document opens.
@MainActor
final class SharpMarksTests: XCTestCase {
    func testScaleOfMarkLayers() {
        XCTAssertEqual(StudioPDFView.markScale(area: 60_000, wanted: 2.7), 2.7)
        XCTAssertEqual(StudioPDFView.markScale(area: 0, wanted: 0.5), 1)
        let capped = StudioPDFView.markScale(area: 484_704, wanted: 20) // a stroke over a whole page, zoomed far in
        XCTAssertLessThanOrEqual(capped * capped * 484_704, 40_000_001)
        XCTAssertGreaterThan(capped, 8)
    }

    func testANewPenLineIsSharpAndThePageOpensAtItsTop() async throws {
        let doc = StudioDocument(data: Fixtures.pdf(), name: "a.pdf")!
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 600))
        let view = StudioPDFView(frame: window.bounds)
        window.addSubview(view)
        window.makeKeyAndVisible()
        view.setDocument(doc)
        try await Task.sleep(for: .seconds(1))
        let scroll = try XCTUnwrap(view.pdfView.firstSubview(of: UIScrollView.self))
        XCTAssertEqual(scroll.contentOffset.y, -scroll.adjustedContentInset.top, accuracy: 1)

        var ink = Annotation(page: 0, kind: .ink, color: "#E5484D", author: "A")
        ink.paths = [[Pt(x: 100, y: 100), Pt(x: 200, y: 180), Pt(x: 300, y: 120)]]
        doc.add(ink)
        try await Task.sleep(for: .seconds(1.5))
        var marks: [CALayer] = []
        func find(_ l: CALayer) {
            if String(describing: type(of: l)).hasSuffix("AnnotationEffect") { marks.append(l) }
            l.sublayers?.forEach(find)
        }
        find(view.layer)
        try XCTSkipIf(marks.isEmpty, "this PDFKit draws new marks with the page")
        for l in marks { XCTAssertGreaterThanOrEqual(l.contentsScale, view.pdfView.scaleFactor * view.traitCollection.displayScale * 0.9) }
    }
}
#endif
