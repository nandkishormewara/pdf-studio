import PDFKit
import XCTest
@testable import PDFStudioKit

@MainActor final class ServerSigningTests: XCTestCase {
    private let server = PDFStudioServer(string: "https://pdf.example.test", session: StubProtocol.session())!

    override func setUp() {
        StubProtocol.reply = .init()
        StubProtocol.requests = []
    }

    private func sent() throws -> [String: (filename: String?, data: Data)] {
        let (request, body) = try XCTUnwrap(StubProtocol.requests.last)
        return formParts(body, contentType: request.value(forHTTPHeaderField: "Content-Type")!)
    }
    private func text(_ part: (filename: String?, data: Data)?) -> String? { part.map { String(decoding: $0.data, as: UTF8.self) } }

    func testSignsTheDocumentWithItsMarks() async throws {
        let signed = try Fixtures.data("signed/signed.pdf")
        StubProtocol.reply = .init(headers: ["X-PDFStudio-Report": Data(#"{"signer":"CN=Test","development":true}"#.utf8).base64EncodedString()], body: signed)
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 2), name: "Report.PDF"))
        doc.add(Annotation(page: 0, kind: .rect, color: "#1f6feb", rect: Box(x: 30, y: 30, w: 50, h: 50), author: "User 1"))
        let box = doc.signatureBox(page: 1)
        let (copy, report) = try await doc.sign(using: server, options: .init(signerName: "Asha राव", reason: "", page: 1, box: box, image: Data([1, 2]), certify: true))
        XCTAssertEqual(report, .init(signer: "CN=Test", development: true))
        XCTAssertEqual(copy.name, "Report-signed.pdf")
        XCTAssertTrue(copy.isSigned)
        XCTAssertEqual(copy.pdfData(), signed, "saved as it came")

        XCTAssertEqual(StubProtocol.requests.last?.0.url?.path, "/sign")
        let parts = try sent()
        XCTAssertEqual(Set(parts.keys), ["file", "signer_name", "page", "box", "certify", "image"])
        XCTAssertEqual(text(parts["signer_name"]), "Asha राव")
        XCTAssertEqual(text(parts["page"]), "1")
        XCTAssertEqual(try JSONDecoder().decode([Double].self, from: parts["box"]!.data), box)
        XCTAssertEqual(StudioDocument(data: parts["file"]!.data, name: "x.pdf")?.annotations.count, 1)
    }

    func testTheBoxIsAtTheBottomRightOfThePageAsShown() throws {
        for rotation in [0, 90, 180, 270] {
            let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 1, rotation: rotation, crop: CGRect(x: 20, y: 30, width: 500, height: 700)), name: "x.pdf"))
            let b = doc.signatureBox(page: 0), g = doc.geometry(page: 0)
            let corner = [g.toPage(CGPoint(x: b[0], y: b[1])), g.toPage(CGPoint(x: b[2], y: b[3]))]
            XCTAssertEqual(corner.map(\.x).max()!, Double(g.size.width) - 36, accuracy: 0.01)
            XCTAssertEqual(corner.map(\.y).max()!, Double(g.size.height) - 32, accuracy: 0.01)
        }
    }

    func testFindsEmptySignatureFields() throws {
        XCTAssertEqual(try XCTUnwrap(StudioDocument(data: Fixtures.data("built-form.pdf"), name: "x.pdf")).emptySignatureFields, ["Signature"])
        XCTAssertEqual(try XCTUnwrap(StudioDocument(data: Fixtures.data("signed/signed.pdf"), name: "x.pdf")).emptySignatureFields, [])
    }

    func testReadsWhatTheServerFound() async throws {
        let base = #""field":"S1","signer":"CN=Test","signed_at":"2026-12-29T10:00:00+00:00""#
        func check(_ more: String) async throws -> SignatureCheck {
            StubProtocol.reply = .init(body: Data("{\"signatures\":[{\(base),\(more)}]}".utf8))
            let file = try Fixtures.data("signed/signed.pdf")
            let found = try await XCTUnwrap(StudioDocument(data: file, name: "x.pdf")).verifySignatures(using: server)
            XCTAssertEqual(try sent()["file"]?.data, file, "the file itself, not a copy")
            return try XCTUnwrap(found.first)
        }
        let good = try await check(#""intact":true,"valid":true,"trusted":true,"coverage":"ENTIRE_FILE""#)
        XCTAssertEqual(good.state, .good)
        XCTAssertEqual(good.date, ISO8601DateFormatter().date(from: "2026-12-29T10:00:00Z"))
        XCTAssertNil(good.laterChanges)
        let commented = try await check(#""intact":true,"valid":true,"trusted":true,"coverage":"ENTIRE_REVISION","modification_level":"ANNOTATIONS","docmdp_ok":true"#)
        XCTAssertEqual(commented.state, .warning)
        XCTAssertEqual(commented.laterChanges, "Comments or markup")
        let altered = try await check(#""intact":true,"valid":true,"trusted":true,"coverage":"ENTIRE_REVISION","modification_level":"OTHER","docmdp_ok":false"#)
        XCTAssertEqual(altered.state, .bad)
        let untrusted = try await check(#""intact":true,"valid":true,"trusted":false,"coverage":"ENTIRE_FILE""#)
        XCTAssertEqual(untrusted.state, .warning)
        let broken = try await check(#""intact":false,"valid":false,"trusted":false,"error":"bad digest""#)
        XCTAssertEqual(broken.state, .bad)
        XCTAssertEqual(broken.headline, "The document was altered after signing. The signature is broken.")
    }

    func testProtectedFilesAreNotSent() async throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.data("encrypted/restricted-aes-256.pdf"), name: "x.pdf"))
        do { _ = try await doc.sign(using: server, options: .init()); XCTFail("signed") } catch { XCTAssertEqual(error.localizedDescription, "A password-protected PDF can't be signed.") }
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }
}
