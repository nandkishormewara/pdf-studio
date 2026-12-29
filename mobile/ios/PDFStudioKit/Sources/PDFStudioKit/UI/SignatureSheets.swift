#if os(iOS)
import SwiftUI

/// Asks for the details of a digital signature before the document is sent to the server.
struct SignSheet: View {
    let server: PDFStudioServer
    let document: StudioDocument
    let page: Int
    /// PNG of the user's drawn signature
    let handwritten: Data?
    let onSign: (PDFStudioServer.SignOptions) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var reason = "I approve this document"
    @State private var location = ""
    @State private var place: Place
    @State private var useHandwritten: Bool
    @State private var certify = false
    @State private var ready = false
    @State private var failure: String?
    private let fields: [String]

    private enum Place: Hashable { case field(String), visible, invisible }

    init(server: PDFStudioServer, document: StudioDocument, page: Int, author: String, handwritten: Data?, onSign: @escaping (PDFStudioServer.SignOptions) -> Void) {
        self.server = server; self.document = document; self.page = page; self.handwritten = handwritten; self.onSign = onSign
        fields = document.emptySignatureFields
        _name = State(initialValue: author)
        _place = State(initialValue: fields.first.map(Place.field) ?? .visible)
        _useHandwritten = State(initialValue: handwritten != nil)
    }

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView("Signing isn't available", systemImage: "signature", description: Text(failure))
                } else if !ready {
                    ProgressView()
                } else { form }
            }
            .navigationTitle("Sign digitally").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Sign") { dismiss(); onSign(options) }.disabled(!ready) }
            }
        }
        .task {
            do {
                if try await server.health().features.sign == true { ready = true } else { failure = "This server can't sign documents." }
            } catch { failure = error.localizedDescription }
        }
    }

    private var form: some View {
        Form {
            Section {
                Text("The document is sent to the PDF Studio server and signed with the server's certificate. Any later change to the file is detected. You then get a signed copy; this document is not changed.")
                    .font(.footnote).foregroundStyle(.secondary)
                if document.isSigned, !document.keepsSignatures {
                    Text("This document already has a digital signature and has been changed in a way that breaks it.").font(.footnote).foregroundStyle(.orange)
                }
            }
            Section {
                LabeledContent("Name") { TextField("Name", text: $name).multilineTextAlignment(.trailing) }
                LabeledContent("Reason") { TextField("Optional", text: $reason).multilineTextAlignment(.trailing) }
                LabeledContent("Location") { TextField("Optional", text: $location).multilineTextAlignment(.trailing) }
            }
            Section {
                Picker("Placement", selection: $place) {
                    ForEach(fields, id: \.self) { Text("Field \"\($0)\"").tag(Place.field($0)) }
                    Text("Bottom right of page \(page + 1)").tag(Place.visible)
                    Text("Invisible").tag(Place.invisible)
                }
                if handwritten != nil, place != .invisible { Toggle("Show my drawn signature", isOn: $useHandwritten) }
            }
            Section {
                Toggle("Lock the document", isOn: $certify)
            } footer: { Text("When it is locked, only form filling stays allowed.") }
        }
    }

    private var options: PDFStudioServer.SignOptions {
        var o = PDFStudioServer.SignOptions(signerName: name, reason: reason, location: location, page: page, certify: certify)
        switch place {
        case .field(let f): o.fieldName = f
        case .visible: o.box = document.signatureBox(page: page)
        case .invisible: break
        }
        if useHandwritten, place != .invisible { o.image = handwritten }
        return o
    }
}

/// What the server found out about the document's signatures.
struct SignaturesSheet: View {
    let server: PDFStudioServer
    let document: StudioDocument
    @Environment(\.dismiss) private var dismiss
    @State private var checks: [SignatureCheck]?
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView("The signatures couldn't be checked", systemImage: "signature", description: Text(failure))
                } else if let checks {
                    if checks.isEmpty { ContentUnavailableView("This document has no digital signatures.", systemImage: "signature") } else {
                        List(checks) { check in Section { row(check) } }
                    }
                } else { ProgressView("Checking signatures…") }
            }
            .navigationTitle("Signatures").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .task {
            do { checks = try await document.verifySignatures(using: server) } catch { failure = error.localizedDescription }
        }
    }

    @ViewBuilder private func row(_ c: SignatureCheck) -> some View {
        Label {
            Text(c.headline).font(.headline)
        } icon: {
            switch c.state {
            case .good: Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
            case .warning: Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            case .bad: Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
            }
        }
        if let s = c.signer { LabeledContent("Signed by", value: s) }
        if let d = c.date { LabeledContent("Time", value: d.formatted(date: .abbreviated, time: .shortened) + (c.timestamped == true ? " (timestamped)" : "")) }
        if let r = c.reason, !r.isEmpty { LabeledContent("Reason", value: r) }
        if let l = c.location, !l.isEmpty { LabeledContent("Location", value: l) }
        if let l = c.laterChanges { LabeledContent("Later changes", value: l) }
        LabeledContent("Field", value: c.field)
        if let e = c.error { LabeledContent("Error", value: e) }
    }
}
#endif
