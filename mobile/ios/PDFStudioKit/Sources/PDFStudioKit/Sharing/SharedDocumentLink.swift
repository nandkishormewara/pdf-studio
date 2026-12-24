import Foundation

/// A link to a shared document, as the web app makes it: `https://…/#share=<document>.<key>`.
public struct SharedDocumentLink: Hashable, Sendable {
    public let room: String
    public let key: String
    /// The PDF Studio server the document is on. Nil when the link doesn't say: it is then the server your app uses.
    public let server: URL?

    public init?(_ string: String) {
        let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let hash = text.firstIndex(of: "#") else { return nil }
        var query = URLComponents()
        query.percentEncodedQuery = String(text[text.index(after: hash)...])
        let items = query.queryItems ?? []
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        func ok(_ s: Substring, _ length: ClosedRange<Int>) -> Bool { length.contains(s.count) && s.unicodeScalars.allSatisfy(allowed.contains) }
        let parts = (items.first { $0.name == "share" }?.value ?? "").split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, ok(parts[0], 16...64), ok(parts[1], 16...128) else { return nil }
        room = String(parts[0]); key = String(parts[1])
        if let s = items.first(where: { $0.name == "server" })?.value, !s.isEmpty {
            guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil else { return nil }
            server = url
        } else { server = nil }
    }

    public init?(url: URL) { self.init(url.absoluteString) }
}

extension PDFStudioServer {
    /// `GET /shared/{id}/file`: the PDF of a shared document, and its name.
    public func sharedFile(_ link: SharedDocumentLink) async throws -> (pdf: Data, name: String) {
        struct Report: Decodable { let name: String }
        var request = URLRequest(url: baseURL.appendingPathComponent("shared/\(link.room)/file"), cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(link.key, forHTTPHeaderField: "X-Share-Key")
        let (data, response) = try await send(request)
        return (try Self.pdf(data), (Self.report(response) as Report?)?.name ?? "document.pdf")
    }

    func liveURL(room: String) -> URL {
        var c = URLComponents(url: baseURL.appendingPathComponent("shared/\(room)/live"), resolvingAgainstBaseURL: false)!
        c.scheme = c.scheme?.lowercased() == "https" ? "wss" : "ws"
        return c.url!
    }
}

/// A WebSocket of the system. Its callbacks arrive on the main thread.
@MainActor final class WebSocketConnection: NSObject, ShareSocket, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onClose: (() -> Void)?
    private var session: URLSession!
    private var task: URLSessionWebSocketTask!
    private var closed = false

    init(url: URL, configuration: URLSessionConfiguration) {
        super.init()
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: .main)
        task = session.webSocketTask(with: url)
        // the first message can hold every mark of the document; the server allows about 100 MB
        task.maximumMessageSize = 256 * 1024 * 1024
        task.resume()
        receive()
    }

    private func receive() {
        task.receive { [weak self] result in
            let text: String? = if case .success(.string(let s)) = result { s } else { nil }
            let failed = if case .failure = result { true } else { false }
            DispatchQueue.main.async {
                guard let self, !self.closed else { return }
                if failed { return self.end() }
                if let text { self.onText?(text) }
                if !self.closed { self.receive() }
            }
        }
    }

    func send(_ text: String) {
        task.send(.string(text)) { [weak self] error in
            if error != nil { DispatchQueue.main.async { self?.end() } }
        }
    }

    func close() {
        guard !closed else { return }
        closed = true
        task.cancel(with: .normalClosure, reason: nil)
        session.finishTasksAndInvalidate() // also lets go of this object
    }

    private func end() {
        guard !closed else { return }
        close()
        onClose?()
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        MainActor.assumeIsolated { if !closed { onOpen?() } }
    }

    nonisolated func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        MainActor.assumeIsolated { end() }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        MainActor.assumeIsolated { end() }
    }
}
