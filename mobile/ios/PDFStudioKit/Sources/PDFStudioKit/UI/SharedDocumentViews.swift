#if canImport(UIKit)
import SwiftUI

/// Opens a document from a sharing link and shows it in the editor, with the others' marks as they are made.
///
/// ```swift
/// if let link = SharedDocumentLink(url: url) {
///     PDFStudioSharedDocumentView(link: link, name: user.name, server: PDFStudioServer(string: "https://pdf.example.com"))
/// }
/// ```
/// Without a `name` the user is asked for one, because the others see it. `server` is used for links that don't say
/// which server they belong to; before opening a document from any other server the user is asked.
public struct PDFStudioSharedDocumentView: View {
    let link: SharedDocumentLink
    let server: PDFStudioServer?
    @State private var name: String
    @State private var phase: Phase
    @AppStorage("pdfstudio.shareName") private var savedName = ""

    private enum Phase { case asking, loading, open(StudioDocument), failed(String) }

    public init(link: SharedDocumentLink, name: String? = nil, server: PDFStudioServer? = nil) {
        self.link = link
        self.server = server
        let name = name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        _name = State(initialValue: name)
        let known = link.server == nil || link.server.map(Self.origin) == (server?.baseURL).map(Self.origin)
        _phase = State(initialValue: name.isEmpty || !known ? .asking : .loading)
    }

    private static func origin(_ u: URL) -> String { "\(u.scheme?.lowercased() ?? "")://\(u.host?.lowercased() ?? ""):\(u.port ?? 0)" }
    private var otherServer: String? {
        guard let s = link.server, (server?.baseURL).map(Self.origin) != Self.origin(s) else { return nil }
        return [s.host, s.port.map(String.init)].compactMap { $0 }.joined(separator: ":")
    }

    public var body: some View { content.viewerLanguage() }

    @ViewBuilder private var content: some View {
        switch phase {
        case .asking: ask
        case .loading:
            ProgressView(tr("Opening the shared document…")).task { await load() }
        case .open(let doc):
            PDFStudioEditor(document: doc, author: name)
                .navigationTitle(doc.name).navigationBarTitleDisplayMode(.inline)
        case .failed(let message):
            ContentUnavailableView {
                Label(tr("Couldn't open the shared document"), systemImage: "exclamationmark.triangle")
            } description: { Text(message) } actions: { Button(tr("Try again")) { phase = .loading } }
        }
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var ask: some View {
        Form {
            Section {
                TextField(tr("Your name"), text: $name).textContentType(.name).submitLabel(.go).onSubmit(join)
            } header: { Text(tr("Your name, as others see it")) } footer: {
                Text(tr("Others who have this document open see your name and the page you are on."))
            }
            if let otherServer { Section { Label(tr("This link opens a document from {origin}.", ["origin": otherServer]), systemImage: "network") } }
            Section { Button(tr("Open"), action: join).disabled(trimmed.isEmpty) }
        }
        .navigationTitle(tr("Open a shared document")).navigationBarTitleDisplayMode(.inline)
        .onAppear { if name.isEmpty { name = savedName } }
    }

    private func join() {
        guard !trimmed.isEmpty else { return }
        name = String(trimmed.prefix(60))
        savedName = name
        phase = .loading
    }

    private func load() async {
        do { phase = .open(try await StudioDocument.openShared(link, name: name, server: server)) } catch is CancellationError {} catch {
            phase = .failed(error.localizedDescription)
        }
    }
}

/// Who else has the shared document open, above the page. A tap shows everyone.
struct SharingBar: View {
    let sharing: Sharing
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 8) {
                HStack(spacing: -6) { ForEach(sharing.others.prefix(5)) { PersonBadge(name: $0.name) } }
                Text(summary).font(.footnote).foregroundStyle(.primary).lineLimit(1)
                Spacer()
                if sharing.status == .connecting { ProgressView().controlSize(.small); Text(tr("Connecting…")).font(.footnote).foregroundStyle(.secondary) }
                Image(systemName: "person.2").font(.footnote).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 16).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).background(.bar)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([tr("Shared document"), summary] + (sharing.status == .connecting ? [tr("Connecting…")] : [])).joined(separator: ". "))
        .accessibilityHint(tr("Shows who has it open")).accessibilityAddTraits(.isButton)
    }

    private var summary: String {
        let names = sharing.others.map(\.name)
        switch names.count {
        case 0: return tr("Shared, nobody else is here")
        case 1: return names[0]
        case 2: return tr("{first} and {second}", ["first": names[0], "second": names[1]])
        default: return tr("{name} and {n} others", ["name": names[0], "n": names.count - 1])
        }
    }
}

struct PersonBadge: View {
    let name: String
    private static let colors = ["#1f6feb", "#b4236a", "#2f7d32", "#7c3aed", "#b45309", "#0f766e", "#c02626", "#4b5563"]

    /// the same colour for a name as in the web app
    static func color(_ name: String) -> String { colors[name.unicodeScalars.reduce(7) { ($0 * 31 + Int($1.value)) % 9973 } % colors.count] }
    static func initials(_ name: String) -> String { name.split(whereSeparator: \.isWhitespace).prefix(2).compactMap(\.first).map(String.init).joined().uppercased() }

    var body: some View {
        Text(Self.initials(name)).font(.caption2.bold()).foregroundStyle(.white)
            .frame(width: 26, height: 26).background(Color(uiColor: UIColor(hex: Self.color(name))), in: Circle())
            .overlay(Circle().stroke(Color(uiColor: .systemBackground), lineWidth: 1.5)).accessibilityHidden(true)
    }
}

struct PeopleSheet: View {
    @ObservedObject var document: StudioDocument
    let onPage: (Int) -> Void
    let onLeave: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section(tr("In this document now")) {
                    ForEach(document.sharing?.people ?? []) { p in
                        Button { dismiss(); onPage(p.page) } label: {
                            HStack {
                                PersonBadge(name: p.name)
                                Text(p.id == document.sharing?.me ? tr("{name} (you)", ["name": p.name]) : p.name).foregroundStyle(.primary)
                                Spacer()
                                Text(([tr("page {n}", ["n": p.page + 1])] + (p.canEdit ? [] : [tr("view only")])).joined(separator: " · ")).font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                        .tint(.primary)
                        .accessibilityHint(tr("Goes to this page"))
                    }
                }
                Section {
                    Button(tr("Leave"), role: .destructive) { dismiss(); onLeave() }
                } footer: {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(tr("After leaving, the document stays open here as your own copy."))
                        Text(tr("Changing pages, editing text, OCR, applying redactions and digital signing are off while the document is shared."))
                    }
                }
            }
            .navigationTitle(tr("Shared document")).navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .viewerLanguage()
    }
}
#endif
