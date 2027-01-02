import PDFKit
import XCTest
@testable import PDFStudioKit

/// PDFKit draws a filled-in field with a small font of its own, and leaves the length of that font out of the file.
@MainActor final class StreamLengthTests: XCTestCase {
    /// A page with a line of text and two fields, with fonts that are not part of the file.
    private static func form() -> Data {
        let content = "BT /F 16 Tf 50 740 Td (Order form) Tj ET"
        func field(_ name: String, _ y: Int) -> String {
            "<< /Type /Annot /Subtype /Widget /FT /Tx /T (\(name)) /F 4 /Rect [180 \(y) 400 \(y + 24)] /DA (/Helv 12 Tf 0 g) /MK << /BC [0.4] >> /P 3 0 R >>"
        }
        let objects = [
            "<< /Type /Catalog /Pages 2 0 R /AcroForm << /Fields [5 0 R 6 0 R] /DA (/Helv 12 Tf 0 g) /DR << /Font << /Helv 7 0 R >> >> >> >>",
            "<< /Type /Pages /Kids [3 0 R] /Count 1 >>",
            "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 595 842] /Contents 4 0 R /Resources << /Font << /F 7 0 R >> >> /Annots [5 0 R 6 0 R] >>",
            "<< /Length \(content.utf8.count) >>\nstream\n\(content)\nendstream",
            field("quantity", 680), field("name", 630),
            "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica /Encoding /WinAnsiEncoding >>",
        ]
        var out = "%PDF-1.7\n", places: [Int] = []
        for (i, o) in objects.enumerated() { places.append(out.utf8.count); out += "\(i + 1) 0 obj\n\(o)\nendobj\n" }
        let start = out.utf8.count
        out += "xref\n0 \(objects.count + 1)\n0000000000 65535 f \n" + places.map { String(format: "%010d 00000 n \n", $0) }.joined()
        return Data((out + "trailer << /Size \(objects.count + 1) /Root 1 0 R >>\nstartxref\n\(start)\n%%EOF\n").utf8)
    }

    private func filled() throws -> StudioDocument {
        let doc = try XCTUnwrap(StudioDocument(data: Self.form(), name: "order.pdf"))
        doc.pdf.page(at: 0)!.annotations.first { $0.fieldName == "quantity" }!.widgetStringValue = "30"
        return doc
    }

    /// How many streams of a file say how long they are, and how many don't.
    private func streams(_ data: Data) -> (with: Int, without: Int) {
        let text = String(decoding: data.map { $0 < 0x80 ? $0 : 0x3F }, as: UTF8.self)
        var out = (with: 0, without: 0)
        for part in text.components(separatedBy: "endobj") {
            guard let end = part.range(of: "stream\n") ?? part.range(of: "stream\r\n"), let start = part.range(of: " obj") else { continue }
            if part[start.upperBound..<end.lowerBound].range(of: #"/Length\s"#, options: .regularExpression) != nil { out.with += 1 } else { out.without += 1 }
        }
        return out
    }

    func testEveryStreamSaysHowLongItIs() throws {
        let doc = try filled(), raw = try XCTUnwrap(doc.pdf.dataRepresentation()), saved = try XCTUnwrap(doc.pdfData())
        print("PDFKit alone leaves out \(streams(raw).without) lengths")
        XCTAssertEqual(streams(saved).without, 0)
        XCTAssertGreaterThan(streams(saved).with, 0)
        let back = try XCTUnwrap(StudioDocument(data: saved, name: "b.pdf"))
        XCTAssertEqual(back.pdf.page(at: 0)!.annotations.first { $0.fieldName == "quantity" }?.widgetStringValue, "30")
    }

    /// Files that were saved before this was put right, and those of other apps that use PDFKit.
    func testAFileWithoutTheLengthsCanBeChanged() async throws {
        for doc in [try filled(), try XCTUnwrap(StudioDocument(data: XCTUnwrap(filled().pdf.dataRepresentation()), name: "old.pdf"))] {
            try await doc.addField(.init(page: 0, rect: Box(x: 180, y: 300, w: 120, h: 24), type: .text, name: "new"))
            let fields = await doc.formFields()
            XCTAssertEqual(fields.map(\.name).sorted(), ["name", "new", "quantity"])
            let lines = await doc.textLines(page: 0), line = try XCTUnwrap(lines.first { $0.text == "Order form" })
            _ = try await doc.replaceText(page: 0, line: line, with: "Order")
            let saved = try XCTUnwrap(doc.pdfData())
            XCTAssertEqual(streams(saved).without, 0)
            let back = try XCTUnwrap(PDFDocument(data: saved))
            XCTAssertEqual(back.page(at: 0)!.annotations.first { $0.fieldName == "quantity" }?.widgetStringValue, "30")
            XCTAssertTrue(back.string?.contains("Order") == true && back.string?.contains("Order form") == false)
        }
    }

    func testFindsTheEndOfAStreamWithoutALength() throws {
        func object(_ head: String, _ body: String, _ tail: String = "\nendstream") -> [UInt8]? {
            let start = "%PDF-1.7\n", o = "1 0 obj\n<< \(head) >>\nstream\n\(body)\(tail)\nendobj\n"
            let text = start + o + "xref\n0 2\n0000000000 65535 f \n" + String(format: "%010d 00000 n \n", start.utf8.count) + "trailer << /Size 2 /Root 1 0 R >>\nstartxref\n\(start.utf8.count + o.utf8.count)\n%%EOF\n"
            return PDFObjects(Data(text.utf8))?.object(1)?.stream
        }
        XCTAssertEqual(object("/Length1 5", "a\nend"), Array("a\nend".utf8))
        XCTAssertEqual(object("/Length1 5", "a\nend", "endstream"), Array("a\nend".utf8))
        XCTAssertEqual(object("/Length1 9", "packed"), Array("packed".utf8), "the size before packing says nothing")
        XCTAssertEqual(object("/Kind /Other", "two\nlines", "\r\nendstream"), Array("two\nlines".utf8))
        XCTAssertEqual(object("/Length 3", "abc"), Array("abc".utf8))
        XCTAssertNil(object("/Kind /Other", "no end", ""))
    }
}
