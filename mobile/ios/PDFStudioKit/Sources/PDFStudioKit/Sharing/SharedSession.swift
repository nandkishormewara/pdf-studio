import Foundation

/// A form field's value: text (also a radio button's or list's choice), a checkbox, or a list with several choices.
public enum FormValue: Codable, Equatable, Sendable {
    case text(String), checked(Bool), list([String])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { self = .checked(b) } else if let s = try? c.decode(String.self) { self = .text(s) } else { self = .list(try c.decode([String].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .text(let s): try c.encode(s)
        case .checked(let b): try c.encode(b)
        case .list(let l): try c.encode(l)
        }
    }
}

public enum ShareRole: String, Codable, Sendable { case owner, edit, view }

/// Someone who has the shared document open.
public struct SharedPerson: Codable, Equatable, Identifiable, Sendable {
    public var id: String
    public var name: String
    /// the page they are on (0-based)
    public var page: Int
    public var canEdit: Bool
}

/// `connecting` covers the first connection and every reconnection; the last three are final.
public enum ShareStatus: Sendable { case connecting, live, ended, full, closed }

enum SharedValue: Equatable {
    case mark(Annotation), field(FormValue)
}

/// Someone else's changes, in the order they were made; nil removes the mark or field value.
struct RemoteBatch {
    /// goes up by one with every batch; the last one applied is handed back in `push`
    var version: Int
    var marks: [(id: String, mark: Annotation?)] = []
    var fields: [(name: String, value: FormValue?)] = []
}

@MainActor protocol ShareSocket: AnyObject {
    var onOpen: (() -> Void)? { get set }
    var onText: ((String) -> Void)? { get set }
    var onClose: (() -> Void)? { get set }
    func send(_ text: String)
    func close()
}

/// Time and timers, so tests can run hours of network trouble in a moment.
@MainActor protocol ShareClock: AnyObject {
    var now: TimeInterval { get }
    /// Runs `action` after `delay` seconds; the returned function cancels it.
    func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void
}

@MainActor final class SystemClock: ShareClock {
    var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        let item = DispatchWorkItem { MainActor.assumeIsolated { action() } }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return { item.cancel() }
    }
}

/// Keeps one document's marks and form values the same for everyone who has it open: the counterpart of the web's
/// `SharedSession` (web/src/sdk/sharing.ts), with the same rules.
///
/// The server keeps the current value of each mark and field and numbers every change. This side sends what the user
/// changed, applies what others changed, and after a break asks for what it missed. A change to a mark
/// says which of its properties it is about, so two people can change different things about it. For each property the
/// last change wins; while a change of ours is on its way, the server's older value for that mark is ignored.
@MainActor final class SharedSession {
    struct Handlers {
        var remote: (RemoteBatch) -> Void = { _ in }
        var people: ([SharedPerson], String) -> Void = { _, _ in }
        var status: (ShareStatus) -> Void = { _ in }
        /// the server did not accept a change; it has been put back
        var refused: (String) -> Void = { _ in }
    }

    private(set) var status: ShareStatus = .connecting
    private(set) var role: ShareRole?
    var on = Handlers()

    private let key: String
    private let name: String
    private let connect: () -> ShareSocket
    private let clock: ShareClock
    private var socket: ShareSocket?
    private var me = ""
    private var seq = 0
    /// what the document held when it last called `push`
    private var known: [String: SharedValue] = [:]
    /// batches given out that the document may not have applied yet
    private var handed: [RemoteBatch] = []
    private var version = 0
    /// the server's value and number of each key
    private var server: [String: SharedValue] = [:]
    private var revs: [String: Int] = [:]
    private var waiting: [String: SharedValue?] = [:]
    private var sent: [Int: [String: SharedValue?]] = [:]
    /// for each change to a mark that is not confirmed yet: the properties it is about; none for a new or deleted mark
    private var edits: [String: Set<String>] = [:]
    private var sentEdits: [Int: [String: Set<String>]] = [:]
    private var n = 0
    private var ready = false
    private var leaving = false
    private var timer: (() -> Void)?
    private var retry: (() -> Void)?
    private var beat: (() -> Void)?
    private var heard: TimeInterval = 0
    private var attempts = 0
    private var nextSend: TimeInterval = 0
    private var page = 0

    private static let minGap = 0.08
    /// Dragging a mark sends it many times a second; bigger ones (a signature's picture) go less often.
    private static let bytesPerSecond = 100_000.0
    private static let maxBatch = 500
    private static let maxBatchBytes = 4_000_000

    init(key: String, name: String, clock: ShareClock, connect: @escaping () -> ShareSocket) {
        self.key = key; self.name = name; self.clock = clock; self.connect = connect
    }

    func start() { if socket == nil { open() } }

    /// Changes of ours that the server has not confirmed yet.
    var unsaved: Bool { !waiting.isEmpty || !sent.isEmpty }

    private var over: Bool { status == .ended || status == .full || status == .closed }

    private func set(_ s: ShareStatus) {
        guard status != s, !over else { return }
        status = s
        on.status(s)
    }

    private func open() {
        guard !over else { return }
        retry?(); retry = nil
        let s = connect()
        socket = s
        heard = clock.now
        s.onOpen = { [weak self, weak s] in
            guard let self, let s, self.socket === s else { return }
            s.send(Self.json(Hello(key: self.key, name: self.name, since: self.seq)))
        }
        s.onText = { [weak self, weak s] text in
            guard let self, let s, self.socket === s else { return }
            self.receive(text)
        }
        s.onClose = { [weak self, weak s] in
            guard let self, let s, self.socket === s else { return }
            self.lost()
        }
        beat?()
        scheduleBeat()
    }

    /// A network that went away without a word: ask regularly, and start again when nothing has come back.
    private func scheduleBeat() {
        beat = clock.after(12) { [weak self] in
            guard let self, let s = self.socket else { return }
            if self.clock.now - self.heard > 35 {
                self.lost()
                s.close()
            } else {
                if self.ready { s.send(#"{"type":"ping"}"#) }
                self.scheduleBeat()
            }
        }
    }

    private func lost() {
        socket = nil
        ready = false
        beat?(); beat = nil
        guard !over else { return }
        for n in sent.keys.sorted() {
            for k in sent[n]!.keys {
                let later = edits[k]
                if let was = sentEdits[n]?[k], later != nil || !waiting.keys.contains(k) { edits[k] = was.union(later ?? []) } else { edits[k] = nil }
                waiting.updateValue(known[k], forKey: k) // counts as waiting for the next batch in this loop
            }
        }
        sentEdits = [:]
        // whatever was not confirmed goes out again; several unconfirmed batches can hold the same key, and the newest
        // is what the document shows
        for key in Set(sent.values.flatMap(\.keys)).union(waiting.keys) { waiting.updateValue(known[key], forKey: key) }
        sent = [:]
        set(.connecting)
        let delay = min(10, 0.5 * pow(2, Double(min(attempts, 10)))) * Double.random(in: 0.75...1.25)
        attempts += 1
        retry = clock.after(delay) { [weak self] in self?.open() }
    }

    /// Try again now, for example because the app is on screen again. A connection that has been silent is not trusted.
    func reconnect() {
        guard !over else { return }
        if let s = socket {
            guard clock.now - heard > 15 else { return }
            lost()
            s.close()
        }
        attempts = 0
        open()
    }

    private func receive(_ text: String) {
        heard = clock.now
        guard let m = try? JSONDecoder().decode(Message.self, from: Data(text.utf8)) else { return }
        switch m.type {
        case "welcome":
            me = m.you ?? ""
            role = m.role
        case "ready":
            seq = max(seq, m.seq ?? 0)
            ready = true
            attempts = 0
            set(.live)
            socket?.send(Self.json(Here(page: page)))
            flush()
        case "changes":
            remote(m.changes ?? [])
            seq = max(seq, m.seq ?? 0)
        case "people":
            on.people(m.people ?? [], me)
        case "saved":
            for (k, v) in sent.removeValue(forKey: m.n ?? 0) ?? [:] { confirm(k, v, m.seq ?? 0) }
            sentEdits[m.n ?? 0] = nil
            remote(m.merged ?? [], merged: true) // what the server made of our change and someone else's
            if leaving, !unsaved { close() }
        case "refused":
            let batch = sent.removeValue(forKey: m.n ?? 0) ?? [:]
            sentEdits[m.n ?? 0] = nil
            // put back what the server has, except where a newer change of ours is on its way
            hand(batch.keys.filter { !pending($0) }.sorted().map { ($0, server[$0]) })
            on.refused(m.error ?? "")
            if leaving, !unsaved { close() }
        case "ended": finish(.ended)
        case "full": finish(.full)
        default: break
        }
    }

    private func pending(_ key: String) -> Bool { waiting.keys.contains(key) || sent.values.contains { $0.keys.contains(key) } }

    private func confirm(_ key: String, _ value: SharedValue?, _ seq: Int) {
        guard seq >= revs[key] ?? 0 else { return }
        revs[key] = seq
        server[key] = value
    }

    private func remote(_ changes: [Message.Change], merged: Bool = false) {
        var news: [(String, SharedValue?)] = []
        for c in changes {
            guard c.seq >= (revs[c.key] ?? 0) + (merged ? 0 : 1), !c.malformed else { continue } // our own change, heard again after a reconnection
            confirm(c.key, c.value, c.seq)
            if !pending(c.key) { news.append((c.key, c.value)) }
        }
        hand(news)
    }

    private func hand(_ news: [(String, SharedValue?)]) {
        guard !news.isEmpty else { return }
        version += 1
        var batch = RemoteBatch(version: version)
        for (k, v) in news {
            let id = String(k.dropFirst(2))
            if k.hasPrefix("a:") {
                if case .mark(let a)? = v { batch.marks.append((id, a)) } else { batch.marks.append((id, nil)) }
            } else {
                if case .field(let f)? = v { batch.fields.append((id, f)) } else { batch.fields.append((id, nil)) }
            }
        }
        handed.append(batch)
        on.remote(batch)
    }

    /// Tells the session what the document holds now; whatever differs from last time is the user's own work and is sent.
    /// `version` is the last remote batch included in it (0: none).
    func push(_ annotations: [Annotation], _ fields: [String: FormValue], version: Int) {
        while let b = handed.first, b.version <= version {
            handed.removeFirst()
            for (id, a) in b.marks { known["a:" + id] = a.map(SharedValue.mark) }
            for (name, f) in b.fields { known["f:" + name] = f.map(SharedValue.field) }
        }
        var now: [String: SharedValue] = [:]
        now.reserveCapacity(annotations.count + fields.count)
        for a in annotations { now["a:" + a.id] = .mark(a) }
        for (k, v) in fields { now["f:" + k] = .field(v) }
        if !over, role != .view {
            for (k, v) in now where known[k] != v {
                if case .mark(let old)? = known[k], case .mark(let new) = v, edits[k] != nil || !waiting.keys.contains(k) {
                    edits[k, default: []].formUnion(Self.differences(old, new))
                } else { edits[k] = nil }
                waiting.updateValue(v, forKey: k)
            }
            for k in known.keys where now[k] == nil { waiting.updateValue(nil, forKey: k); edits[k] = nil }
        }
        known = now
        flush()
    }

    private func flush() {
        guard ready, !waiting.isEmpty, timer == nil else { return }
        timer = clock.after(max(0, nextSend - clock.now)) { [weak self] in
            guard let self else { return }
            self.timer = nil
            guard self.ready, let socket = self.socket else { return }
            var batch: [String: SharedValue?] = [:]
            var parts: [String] = []
            var size = 0
            for (k, v) in self.waiting {
                let part = Self.json(Outgoing(key: k, value: v, only: self.edits[k]?.sorted()))
                if !batch.isEmpty, batch.count >= Self.maxBatch || size + part.utf8.count > Self.maxBatchBytes { break }
                batch.updateValue(v, forKey: k)
                parts.append(part)
                size += part.utf8.count
            }
            guard !batch.isEmpty else { return }
            self.n += 1
            self.sentEdits[self.n] = self.edits.filter { batch.keys.contains($0.key) }
            for k in batch.keys { self.waiting.removeValue(forKey: k); self.edits[k] = nil }
            self.sent[self.n] = batch
            self.nextSend = self.clock.now + max(Self.minGap, Double(size) / Self.bytesPerSecond)
            socket.send(#"{"type":"changes","n":\#(self.n),"changes":[\#(parts.joined(separator: ","))]}"#)
            self.flush()
        }
    }

    /// The page the user is on, for the list of people.
    func here(page: Int) {
        guard page != self.page else { return }
        self.page = page
        if ready { socket?.send(Self.json(Here(page: page))) }
    }

    private func finish(_ s: ShareStatus) {
        set(s)
        for cancel in [timer, retry, beat] { cancel?() }
        (timer, retry, beat) = (nil, nil, nil)
        waiting = [:]
        sent = [:]
        edits = [:]
        sentEdits = [:]
        ready = false
        let old = socket
        socket = nil
        old?.close()
    }

    func close() { if !over { finish(.closed) } }

    /// Closes once the last changes have arrived, or after a few seconds without a connection.
    func leave() {
        guard !over, !leaving else { return }
        on = Handlers()
        guard unsaved else { return close() }
        leaving = true
        _ = clock.after(8) { self.close() } // keeps the session alive until then
    }

    // MARK: messages

    private struct Hello: Encodable { var type = "hello"; let key: String; let name: String; let since: Int }
    private struct Here: Encodable { var type = "here"; let page: Int }
    private struct Outgoing: Encodable {
        let key: String
        let value: SharedValue?
        /// the properties of a mark that this change is about
        let only: [String]?
        enum CodingKeys: CodingKey { case key, value, only }
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(key, forKey: .key)
            if value != nil { try c.encodeIfPresent(only, forKey: .only) }
            switch value {
            case .mark(let a): try c.encode(a, forKey: .value)
            case .field(let f): try c.encode(f, forKey: .value)
            case nil: try c.encodeNil(forKey: .value)
            }
        }
    }

    /// The properties in which two versions of a mark differ.
    private static func differences(_ a: Annotation, _ b: Annotation) -> Set<String> {
        func properties(_ m: Annotation) -> [String: Any] { (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(m))) as? [String: Any] ?? [:] }
        let (x, y) = (properties(a), properties(b))
        return Set(x.keys).union(y.keys).filter { (x[$0] as? NSObject) != (y[$0] as? NSObject) }
    }

    private static func json(_ v: some Encodable) -> String {
        let e = JSONEncoder()
        e.outputFormatting = .withoutEscapingSlashes
        return (try? e.encode(v)).map { String(decoding: $0, as: UTF8.self) } ?? "null"
    }

    private struct Message: Decodable {
        struct Change: Decodable {
            let key: String
            let seq: Int
            var value: SharedValue?
            /// marks from others are drawn and saved like our own, so a malformed one must not get in
            var malformed = false

            enum CodingKeys: CodingKey { case key, seq, value }
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                key = try c.decode(String.self, forKey: .key)
                seq = try c.decode(Int.self, forKey: .seq)
                if try c.decodeNil(forKey: .value) { return }
                if key.hasPrefix("a:") {
                    if let a = try? c.decode(Annotation.self, forKey: .value), a.id == key.dropFirst(2), a.isDrawable { value = .mark(a) }
                } else { value = (try? c.decode(FormValue.self, forKey: .value)).map(SharedValue.field) }
                malformed = value == nil
            }
        }
        let type: String
        var you: String?
        var role: ShareRole?
        var seq: Int?
        var n: Int?
        var error: String?
        var people: [SharedPerson]?
        var changes: [Change]?
        var merged: [Change]?
    }
}

extension Annotation {
    /// Has everything its kind needs to be drawn, with sensible numbers: the counterpart of the web's `isValidMark`.
    var isDrawable: Bool {
        // far outside any page, and conversions to whole numbers would fail
        func ok(_ v: Double) -> Bool { v.isFinite && abs(v) <= 1_000_000 }
        func ok(_ p: Pt) -> Bool { ok(p.x) && ok(p.y) }
        func ok(_ b: Box) -> Bool { ok(b.x) && ok(b.y) && ok(b.w) && ok(b.h) }
        func colour(_ s: String) -> Bool { s.first == "#" && (4...9).contains(s.utf8.count) && s.dropFirst().allSatisfy { $0.isASCII && $0.isHexDigit } }
        guard !id.isEmpty, page >= 0, colour(color), fill.map(colour) ?? true, ok(opacity), ok(strokeWidth), fontSize.map(ok) ?? true else { return false }
        guard image?.hasPrefix("data:image/") ?? true, inset.map({ $0.count == 4 && $0.allSatisfy(ok) }) ?? true,
              callout.map({ $0.count >= 2 && $0.allSatisfy(ok) }) ?? true,
              measure.map({ $0.factor.isFinite && (0...20).contains($0.precision) }) ?? true,
              (richText ?? []).allSatisfy({ $0.color.map(colour) ?? true }) else { return false }
        guard rect.map(ok) ?? true, (rects ?? []).allSatisfy(ok), (points ?? []).allSatisfy(ok), (paths ?? []).allSatisfy({ $0.allSatisfy(ok) }) else { return false }
        switch kind {
        case .highlight, .underline, .strikeout: return rects?.isEmpty == false
        case .ink: return paths?.isEmpty == false && paths!.allSatisfy { !$0.isEmpty }
        case .line, .arrow, .distance, .perimeter: return (points?.count ?? 0) >= 2
        case .area: return (points?.count ?? 0) >= 3
        case .rect, .ellipse, .freetext, .note, .stamp, .signature, .redact: return rect != nil
        }
    }
}

/// The marks after someone else's changes, and the same for every step of the history, so that undo takes back only the
/// user's own changes. As `remote` in web/src/state/store.ts.
enum RemoteMarks {
    static func applied(_ marks: [(id: String, mark: Annotation?)], to list: [Annotation]) -> [Annotation] {
        var changes: [String: Annotation?] = [:]
        for (id, m) in marks { changes.updateValue(m, forKey: id) }
        var seen = Set<String>()
        var out = list.compactMap { a -> Annotation? in
            guard let change = changes[a.id] else { return a }
            seen.insert(a.id)
            return change
        }
        for (id, m) in marks where !seen.contains(id) {
            if let m = changes[id] ?? m { out.append(m); seen.insert(id) }
        }
        return out
    }

    /// The history around `now` (an index in `lists`) with the changes in it, and which steps to keep: those that a
    /// change made pointless (it replaced the very thing they changed) go, so undo never seems stuck.
    static func rebase(_ lists: [[Annotation]], now: Int, _ marks: [(id: String, mark: Annotation?)]) -> (lists: [[Annotation]], past: [Int], future: [Int]) {
        let next = lists.map { applied(marks, to: $0) }
        func same(_ a: [Annotation], _ b: [Annotation]) -> Bool { a.count == b.count && (a == b || Set(a) == Set(b)) }
        let drop = next.indices.map { i in i + 1 < next.count && same(next[i], next[i + 1]) && !same(lists[i], lists[i + 1]) }
        // a later step equal to the one before it is dropped, not the current state
        return (next, (0..<now).filter { !drop[$0] }, next.indices.filter { $0 > now && !drop[$0 - 1] })
    }
}
