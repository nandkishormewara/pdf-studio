import PDFKit
@testable import PDFStudioKit
import XCTest

/// Marks we draw ourselves must sit in the same place in small page thumbnails as on the page.
final class ThumbnailTests: XCTestCase {
    @MainActor func testMarksOnTurnedPagesInSmallThumbnails() throws {
        for rotation in [0, 90, 180, 270] {
            let doc = StudioDocument(data: Fixtures.pdf(pages: 1, rotation: rotation), name: "t.pdf")!
            let page = doc.pdf.page(at: 0)!
            let size = doc.geometry(page: 0).size
            // a signature: a red block well off the centre
            let box = Box(x: 60, y: 60, w: 200, h: 100)
            doc.add(Annotation(page: 0, kind: .signature, color: "#000000", rect: box, image: Self.red, author: "User 1"))
            for fit in [CGSize(width: 56, height: 76), CGSize(width: 192, height: 252), CGSize(width: 100, height: 100)] {
                let thumb = page.thumbnail(of: fit, for: .cropBox)
                #if canImport(UIKit)
                let image = try XCTUnwrap(thumb.cgImage)
                #else
                let image = try XCTUnwrap(thumb.cgImage(forProposedRect: nil, context: nil, hints: nil))
                #endif
                let found = try XCTUnwrap(Self.redBounds(image), "no mark at \(rotation)° \(fit)")
                let sx = Double(size.width) / Double(image.width), sy = Double(size.height) / Double(image.height)
                let tol = 2.5 * max(sx, sy)
                let what = "\(rotation)° in \(fit)"
                assertClose(Double(found.minX) * sx, box.x, tol, "x " + what)
                assertClose(Double(found.minY) * sy, box.y, tol, "y " + what)
                assertClose(Double(found.maxX) * sx, box.maxX, tol, "right " + what)
                assertClose(Double(found.maxY) * sy, box.maxY, tol, "bottom " + what)
            }
        }
    }

    private static let red: String = {
        let c = bitmap(8, 8)
        c.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        c.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        return pngDataURL(c.makeImage()!)!
    }()

    private static func bitmap(_ w: Int, _ h: Int) -> CGContext {
        CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    /// Bounds of the red pixels, top-left origin.
    private static func redBounds(_ image: CGImage) -> CGRect? {
        let w = image.width, h = image.height, c = bitmap(w, h)
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let px = c.data!.assumingMemoryBound(to: UInt8.self)
        var r: CGRect?
        for y in 0..<h {
            for x in 0..<w where px[(y * w + x) * 4] > 180 && px[(y * w + x) * 4 + 1] < 110 && px[(y * w + x) * 4 + 3] > 200 {
                let p = CGRect(x: x, y: y, width: 1, height: 1)
                r = r?.union(p) ?? p
            }
        }
        return r
    }
}
