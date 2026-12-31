import Foundation
import PDFKit

/// What the server found out about one signature. `headline` says it in words.
public struct SignatureCheck: Decodable, Equatable, Identifiable, Sendable {
    public var field: String
    public var intact: Bool
    public var valid: Bool
    public var trusted: Bool
    public var signer: String?
    public var signedAt: String?
    public var timestamped: Bool?
    /// `ENTIRE_FILE` when nothing was added after this signature
    public var coverage: String?
    /// what was changed after signing: LTA_UPDATES, FORM_FILLING, ANNOTATIONS or OTHER
    public var modificationLevel: String?
    /// false when the later changes are not allowed by the signature
    public var changesAllowed: Bool?
    public var reason: String?
    public var location: String?
    public var error: String?

    enum CodingKeys: String, CodingKey {
        case field, intact, valid, trusted, signer, timestamped, coverage, reason, location, error
        case signedAt = "signed_at", modificationLevel = "modification_level", changesAllowed = "docmdp_ok"
    }

    public var id: String { field }

    public enum State: Sendable { case good, warning, bad }

    private var coversAll: Bool { coverage == "ENTIRE_FILE" }
    private var altered: Bool { changesAllowed == false && !coversAll }

    public var state: State { !intact || !valid || altered ? .bad : trusted && coversAll ? .good : .warning }

    /// The same words as in the web app.
    public var headline: String {
        if !intact { return tr("The document was altered after signing. The signature is broken.") }
        if !valid { return tr("Signature is not valid") }
        if altered { return tr("The document was changed after signing in a way the signature doesn't allow") }
        if !trusted { return tr("Valid, but the signer's certificate is not trusted") }
        return coversAll ? tr("Valid and trusted") : tr("Valid; the document was changed after this signature")
    }

    /// What was changed after signing; nil when nothing was.
    public var laterChanges: String? {
        guard !coversAll, let level = modificationLevel else { return nil }
        return switch level {
        case "ANNOTATIONS": tr("Comments or markup")
        case "FORM_FILLING": tr("Form entries or another signature")
        case "OTHER": tr("Other content")
        default: tr("Signature information")
        }
    }

    public var date: Date? {
        guard let signedAt else { return nil }
        let f = ISO8601DateFormatter()
        if let d = f.date(from: signedAt) { return d }
        f.formatOptions.insert(.withFractionalSeconds)
        return f.date(from: signedAt)
    }
}

extension PDFStudioServer {
    public struct SignOptions: Equatable, Sendable {
        /// Shown in the signature's box; the certificate says who really signed.
        public var signerName: String?
        public var reason: String?
        public var location: String?
        /// An empty signature field to sign. Without it, a new one is made on `page` at `box`.
        public var fieldName: String?
        public var page: Int
        /// `[x1, y1, x2, y2]` in PDF user space; nil makes the signature invisible.
        public var box: [Double]?
        /// A PNG of the handwritten signature, shown in the box.
        public var image: Data?
        /// Locks the document: afterwards only form filling is allowed.
        public var certify: Bool

        public init(signerName: String? = nil, reason: String? = nil, location: String? = nil, fieldName: String? = nil,
                    page: Int = 0, box: [Double]? = nil, image: Data? = nil, certify: Bool = false) {
            self.signerName = signerName; self.reason = reason; self.location = location; self.fieldName = fieldName
            self.page = page; self.box = box; self.image = image; self.certify = certify
        }
    }

    /// Whose certificate signed, and whether it is the server's own test certificate, which other readers don't trust.
    public struct SignReport: Codable, Equatable, Sendable {
        public var signer: String
        public var development: Bool
    }

    /// Sends `pdf` to `POST /sign`: a digital signature (PAdES) with the server's certificate. Earlier signatures stay valid.
    public func sign(pdf: Data, options o: SignOptions) async throws -> (pdf: Data, report: SignReport) {
        var form = MultipartForm()
        form.file("file", filename: "doc.pdf", type: "application/pdf", data: pdf)
        for (name, value) in [("signer_name", o.signerName), ("reason", o.reason), ("location", o.location), ("field_name", o.fieldName)] {
            if let value, !value.isEmpty { form.field(name, value) }
        }
        form.field("page", String(o.page))
        if let box = o.box { form.field("box", String(decoding: try JSONEncoder().encode(box), as: UTF8.self)) }
        if o.certify { form.field("certify", "true") }
        if let image = o.image { form.file("image", filename: "signature.png", type: "image/png", data: image) }
        let (data, response) = try await send(form.request(url: baseURL.appendingPathComponent("sign")))
        return (try Self.pdf(data), Self.report(response) ?? SignReport(signer: "", development: false))
    }

    /// The picture in a `data:image/png;base64,…` address.
    static func png(_ dataURL: String) -> Data? { dataURL.split(separator: ",", maxSplits: 1).last.flatMap { Data(base64Encoded: String($0)) } }

    /// Sends `pdf` to `POST /verify` and returns what it found about each signature; empty when there is none.
    public func verify(pdf: Data) async throws -> [SignatureCheck] {
        struct Answer: Decodable { let signatures: [SignatureCheck] }
        var form = MultipartForm()
        form.file("file", filename: "doc.pdf", type: "application/pdf", data: pdf)
        let (data, _) = try await send(form.request(url: baseURL.appendingPathComponent("verify")))
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw PDFStudioServerError(message: tr("Unexpected response from the server.")) }
        return answer.signatures
    }
}

extension StudioDocument {
    /// Names of the signature fields nobody has signed yet.
    public var emptySignatureFields: [String] {
        var names: [String] = []
        // PDFKit lists signature fields but doesn't say whether they are signed
        func walk(_ field: CGPDFDictionaryRef, _ parent: String, _ inherited: String, _ depth: Int) {
            var text: CGPDFStringRef?, name: UnsafePointer<CChar>?, value: CGPDFDictionaryRef?, kids: CGPDFArrayRef?
            var full = parent, type = inherited
            if CGPDFDictionaryGetString(field, "T", &text), let text, let t = CGPDFStringCopyTextString(text) as String? { full += (full.isEmpty ? "" : ".") + t }
            if CGPDFDictionaryGetName(field, "FT", &name), let name { type = String(cString: name) }
            if type == "Sig", !CGPDFDictionaryGetDictionary(field, "V", &value), !full.isEmpty, full != parent { names.append(full) }
            guard depth < 20, CGPDFDictionaryGetArray(field, "Kids", &kids), let kids else { return }
            for i in 0..<CGPDFArrayGetCount(kids) {
                var kid: CGPDFDictionaryRef?
                if CGPDFArrayGetDictionary(kids, i, &kid), let kid { walk(kid, full, type, depth + 1) }
            }
        }
        var form: CGPDFDictionaryRef?, fields: CGPDFArrayRef?
        guard let catalog = pdf.documentRef?.catalog, CGPDFDictionaryGetDictionary(catalog, "AcroForm", &form), let form,
              CGPDFDictionaryGetArray(form, "Fields", &fields), let fields else { return [] }
        for i in 0..<CGPDFArrayGetCount(fields) {
            var field: CGPDFDictionaryRef?
            if CGPDFArrayGetDictionary(fields, i, &field), let field { walk(field, "", "", 0) }
        }
        return names
    }

    /// Where a visible signature goes when no field is chosen: at the bottom right of the page as displayed.
    public func signatureBox(page: Int) -> [Double] {
        let g = geometry(page: page)
        let r = g.toPDF(Box(x: max(0, g.size.width - 236), y: max(0, g.size.height - 96), w: 200, h: 64))
        return [Double(r.minX), Double(r.minY), Double(r.maxX), Double(r.maxY)]
    }

    /// Sends the document with its marks and form values to a PDF Studio server's `/sign`, and opens the signed copy
    /// (named "…-signed.pdf"). This document is left unchanged.
    public func sign(using server: PDFStudioServer, options: PDFStudioServer.SignOptions) async throws -> (document: StudioDocument, report: PDFStudioServer.SignReport) {
        guard !isShared else { throw SharedDocumentError() }
        guard !isPasswordProtected else { throw PDFStudioServerError(message: tr("A password-protected PDF can't be signed.")) }
        guard let upload = pdfData(.editable) else { throw PDFStudioServerError(message: tr("Couldn't write the document.")) }
        let result = try await server.sign(pdf: upload, options: options)
        let base = name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
        guard let doc = StudioDocument(data: result.pdf, name: base + "-signed.pdf") else {
            throw PDFStudioServerError(message: tr("The server returned a PDF that couldn't be opened."))
        }
        return (doc, result.report)
    }

    /// Has a PDF Studio server check the signatures of the file as it was opened.
    public func verifySignatures(using server: PDFStudioServer) async throws -> [SignatureCheck] {
        guard let data = fileData else { throw PDFStudioServerError(message: tr("Couldn't read the document.")) }
        return try await server.verify(pdf: data)
    }
}
