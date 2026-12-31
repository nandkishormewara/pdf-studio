import Foundation
import PDFKit
#if canImport(UIKit)
import UIKit
#endif

/// The shared document a `StudioDocument` belongs to (`StudioDocument.sharing`).
public struct Sharing: Equatable, Sendable {
    public internal(set) var status: ShareStatus = .connecting
    /// Nil until the server has answered.
    public internal(set) var role: ShareRole?
    /// Everyone who has the document open, this user included.
    public internal(set) var people: [SharedPerson] = []
    /// This user's id in `people`.
    public internal(set) var me = ""
    /// Why the last change could not be shared. It has been undone.
    public internal(set) var refused: String?

    /// False once sharing has ended: the document then stays open as the user's own copy.
    public var isActive: Bool { status == .connecting || status == .live }
    /// Opened with a viewing link, or not connected for the first time yet.
    public var isViewOnly: Bool { isActive && (role == nil || role == .view) }
    public var others: [SharedPerson] { people.filter { $0.id != me } }
}

/// Pages, text, OCR and redaction change the file itself, which is the same one for everyone while it is shared.
public struct SharedDocumentError: LocalizedError, Equatable {
    public var errorDescription: String? { tr("This changes the file itself, which is off while the document is shared.") }
}

extension StudioDocument {
    /// Opens a document that someone shared, and keeps its marks and form entries the same for everyone who has it open.
    ///
    /// `name` is what the others see. `server` is used for links that don't say which server they belong to. The
    /// document stays connected until `leaveSharing()`, or until nothing holds it any more.
    public static func openShared(_ link: SharedDocumentLink, name: String, server: PDFStudioServer? = nil) async throws -> StudioDocument {
        guard let server = link.server.map({ PDFStudioServer(baseURL: $0, session: server?.session ?? .shared) }) ?? server else {
            throw PDFStudioServerError(message: tr("This link doesn't say which server the document is on."))
        }
        let file = try await server.sharedFile(link)
        guard let doc = StudioDocument(data: file.pdf, name: file.name), !doc.isLocked else {
            throw PDFStudioServerError(message: tr("The shared document can't be opened as a PDF."))
        }
        let url = server.liveURL(room: link.room), configuration = server.session.configuration
        doc.share(SharedSession(key: link.key, name: name, clock: SystemClock()) { WebSocketConnection(url: url, configuration: configuration) })
        return doc
    }

    /// Leaves the shared document. Changes on their way are still sent. The document stays open as the user's own copy.
    public func leaveSharing() {
        session?.leave()
        endSession()
        sharing = nil
    }

    /// The page the user is on (0-based), for the list of people. The editor calls this.
    public func showsPage(_ page: Int) { session?.here(page: page) }

    /// Changes that the server has not confirmed yet.
    public var hasUnsharedChanges: Bool { session?.unsaved ?? false }

    func share(_ s: SharedSession) {
        // the marks come from the server; those still in a signed file are the ones it was shared with
        startSharing(s)
        s.on = .init(
            remote: { [weak self] b in self?.applyRemote(b) },
            people: { [weak self, weak s] people, me in
                self?.sharing?.people = people
                self?.sharing?.me = me
                self?.updateSharing(role: s?.role)
            },
            status: { [weak self, weak s] status in
                guard let self else { return }
                self.sharing?.status = status
                self.updateSharing(role: s?.role)
                if !(self.sharing?.isActive ?? false) { self.endSession() }
            },
            refused: { [weak self] in self?.sharing?.refused = $0 })
        #if canImport(UIKit)
        wake = NotificationCenter.default.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak s] _ in
            MainActor.assumeIsolated { s?.reconnect() }
        }
        #endif
        s.start()
    }

    private func updateSharing(role: ShareRole?) {
        guard let role, sharing?.role != role else { return }
        sharing?.role = role
        holdSharedFields()
    }
}

/// The form of a shared document. PDFKit changes field values without telling anyone, so they are read regularly while
/// the document is shared.
@MainActor final class SharedForm {
    private let widgets: [String: [PDFAnnotation]]
    /// the entries made since the document was shared, as the web app's `formValues`
    private(set) var values: [String: FormValue] = [:]
    private var seen: [String: FormValue] = [:]
    private let start: [String: FormValue]

    init(_ all: [PDFAnnotation]) {
        var found: [String: [PDFAnnotation]] = [:]
        for w in all where w.widgetFieldType != .signature && !(w.widgetFieldType == .button && w.widgetControlType == .pushButtonControl) {
            if let name = w.fieldName { found[name, default: []].append(w) }
        }
        widgets = found
        start = found.compactMapValues(Self.read)
        seen = start
    }

    var isEmpty: Bool { widgets.isEmpty }

    /// Takes in what the user filled in since last time; true when there was something.
    func readChanges() -> Bool {
        var changed = false
        for (name, w) in widgets {
            guard let now = Self.read(w), now != seen[name] else { continue }
            seen[name] = now
            values[name] = now
            changed = true
        }
        return changed
    }

    /// Someone else's entries. Returns the fields that look different now.
    func apply(_ fields: [(name: String, value: FormValue?)]) -> [PDFAnnotation] {
        var touched: [PDFAnnotation] = []
        for (name, value) in fields {
            values[name] = value
            guard let w = widgets[name], let shown = value ?? start[name] else { continue }
            Self.write(shown, to: w)
            let now = Self.read(w)
            if now != seen[name] { touched += w }
            seen[name] = now
        }
        return touched
    }

    private static func read(_ w: [PDFAnnotation]) -> FormValue? {
        guard let first = w.first else { return nil }
        guard first.widgetFieldType == .button else { return .text(first.widgetStringValue ?? "") }
        if first.widgetControlType == .checkBoxControl { return .checked(first.buttonWidgetState == .onState) }
        return .text(w.first { $0.buttonWidgetState == .onState }.map(choice) ?? "")
    }

    /// What choosing a radio button means. Many forms number their buttons and keep the choices in a list (/Opt), and
    /// the web and Android go by that list.
    private static func choice(_ w: PDFAnnotation) -> String {
        let state = w.buttonWidgetStateString
        if let list = w.choices, let i = Int(state), list.indices.contains(i) { return list[i] }
        return state
    }

    private static func write(_ value: FormValue, to widgets: [PDFAnnotation]) {
        let text = switch value {
        case .text(let s): s
        case .checked(let b): b ? "true" : ""
        case .list(let l): l.first ?? "" // PDFKit has one choice per list
        }
        for w in widgets {
            if w.widgetFieldType != .button { if w.widgetStringValue ?? "" != text { w.widgetStringValue = text } } else {
                let on = w.widgetControlType == .checkBoxControl ? !["", "Off", "false"].contains(text) : choice(w) == text
                let state: PDFWidgetCellState = on ? .onState : .offState
                if w.buttonWidgetState != state { w.buttonWidgetState = state }
            }
        }
    }
}
