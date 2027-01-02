import PDFKit
@testable import PDFStudioKit
import XCTest

/// Time that passes only when a test says so.
@MainActor final class FakeClock: ShareClock {
    private(set) var now: TimeInterval = 100
    private var queue: [(at: TimeInterval, id: Int, run: @MainActor () -> Void)] = []
    private var ids = 0

    func after(_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) -> () -> Void {
        ids += 1
        let id = ids, at = now + max(0, delay)
        let i = queue.firstIndex { $0.at > at } ?? queue.count
        queue.insert((at, id, action), at: i)
        return { [weak self] in self?.queue.removeAll { $0.id == id } }
    }

    func pass(_ seconds: TimeInterval = 0.5) {
        let end = now + seconds
        while let next = queue.first, next.at <= end {
            queue.removeFirst()
            now = max(now, next.at)
            next.run()
        }
        now = end
    }
}

/// The rules of server/app/sharing.py, in memory.
@MainActor private final class Room {
    var items: [String: (value: Any, seq: Int, by: String)] = [:]
    var seq = 0
    var links: [Link] = []
    var refuse: String?
    let clock: FakeClock
    init(_ clock: FakeClock) { self.clock = clock }

    @discardableResult func write(_ by: String, _ changes: [[String: Any]]) -> Int {
        seq += 1
        merged = []
        for c in changes {
            let key = c["key"] as! String
            var value = c["value"]!
            if let only = c["only"] as? [String], var was = items[key]?.value as? [String: Any], let new = value as? [String: Any] {
                for p in only { was[p] = new[p] }
                if was as NSDictionary != new as NSDictionary { merged.append(["key": key, "value": was, "seq": seq]) }
                value = was
            }
            items[key] = (value, seq, by)
        }
        return seq
    }
    /// what the last `write` made of a change and someone else's
    private(set) var merged: [[String: Any]] = []
    func put(_ marks: Annotation...) {
        _ = write("", marks.map { ["key": "a:\($0.id)", "value": try! JSONSerialization.jsonObject(with: JSONEncoder().encode($0))] })
    }
    func tell() { for l in links { l.update() } }
    var marks: [String: Annotation] {
        var out: [String: Annotation] = [:]
        for (k, i) in items where k.hasPrefix("a:") && !(i.value is NSNull) {
            out[String(k.dropFirst(2))] = try! JSONDecoder().decode(Annotation.self, from: JSONSerialization.data(withJSONObject: i.value))
        }
        return out
    }
}

/// One connection, with a delay each way; in order, as a socket delivers.
@MainActor private final class Link: ShareSocket {
    var onOpen: (() -> Void)?
    var onText: ((String) -> Void)?
    var onClose: (() -> Void)?
    static var ids = 0
    let me: String, room: Room, role: String, lag: () -> Double
    var seen = 0, dead = false, silent = false
    private var last = 0.0

    init(_ room: Room, _ role: String, _ lag: @escaping () -> Double) {
        Self.ids += 1
        me = "c\(Self.ids)"; self.room = room; self.role = role; self.lag = lag
        later { self.onOpen?() }
    }
    private func later(_ f: @escaping @MainActor () -> Void) {
        last = max(last, room.clock.now + lag())
        _ = room.clock.after(last - room.clock.now) { if !self.dead, !self.silent { f() } }
    }
    func say(_ m: [String: Any]) {
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: m), as: UTF8.self)
        later { self.onText?(text) }
    }
    func update() {
        let news = room.items.filter { $0.value.seq > seen && $0.value.by != me }.sorted { ($0.value.seq, $0.key) < ($1.value.seq, $1.key) }
        seen = room.seq
        if !news.isEmpty { say(["type": "changes", "seq": seen, "changes": news.map { ["key": $0.key, "value": $0.value.value, "seq": $0.value.seq] }]) }
    }
    func send(_ text: String) {
        let m = try! JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any]
        later { [self] in
            switch m["type"] as! String {
            case "hello":
                seen = m["since"] as! Int
                say(["type": "welcome", "you": me, "role": role, "name": "x.pdf"])
                update()
                say(["type": "ready", "seq": seen])
                room.links.append(self)
            case "changes":
                if room.refuse != nil || role == "view" { return say(["type": "refused", "n": m["n"]!, "error": room.refuse ?? "view only"]) }
                let seq = room.write(me, m["changes"] as! [[String: Any]])
                say(["type": "saved", "n": m["n"]!, "seq": seq, "merged": room.merged])
                room.tell()
            case "ping": say(["type": "pong"])
            default: break
            }
        }
    }
    func close() { cut() }
    /// the network goes away: nothing in flight arrives
    func cut() {
        guard !dead else { return }
        dead = true
        room.links.removeAll { $0 === self }
        _ = room.clock.after(0) { self.onClose?() }
    }
}

@MainActor private final class User {
    let doc: StudioDocument
    let session: SharedSession
    private(set) var link: Link!
    var statuses: [ShareStatus] = []

    init(_ room: Room, role: String = "edit", lag: @escaping () -> Double = { 0.005 }, pdf: Data = Fixtures.pdf(pages: 1)) {
        doc = StudioDocument(data: pdf, name: "x.pdf")!
        var made: Link!
        let box = Box()
        session = SharedSession(key: "k", name: "User", clock: room.clock) { made = Link(room, role, lag); box.link = made; return made }
        self.box = box
        doc.share(session)
        let inner = session.on.status
        session.on.status = { [weak self] in self?.statuses.append($0); inner($0) }
    }
    private final class Box { var link: Link! }
    private let box: Box
    var current: Link { box.link }
    var marks: [String: Annotation] { Dictionary(doc.annotations.map { ($0.id, $0) }, uniquingKeysWith: { _, b in b }) }
}

private func mark(_ id: String, _ change: (inout Annotation) -> Void = { _ in }) -> Annotation {
    var a = Annotation(id: id, page: 0, kind: .rect, color: "#e5484d", rect: .init(x: 1, y: 2, w: 30, h: 40), author: "User 1", createdAt: "2026-12-24T06:00:00.000Z")
    change(&a)
    return a
}

@MainActor final class SharingTests: XCTestCase {
    func testEveryoneSeesTheOthersChanges() {
        let clock = FakeClock(), room = Room(clock)
        room.put(mark("old"))
        let a = User(room), b = User(room)
        XCTAssertTrue(a.doc.sharing!.isViewOnly, "nothing can be changed before the marks are there")
        a.doc.add(mark("early"))
        clock.pass()
        XCTAssertEqual(a.doc.annotations.map(\.id), ["old"])
        XCTAssertFalse(a.doc.canUndo)
        a.doc.add(mark("new"))
        b.doc.update("old") { $0.comment = "Looks right" }
        clock.pass()
        XCTAssertEqual(a.marks, b.marks)
        XCTAssertEqual(a.marks["old"]?.comment, "Looks right")
        XCTAssertEqual(a.doc.pdf.page(at: 0)!.annotations.count, 2)
        a.doc.remove("old")
        clock.pass()
        XCTAssertEqual(b.doc.annotations.map(\.id), ["new"])
        XCTAssertFalse(a.doc.hasUnsharedChanges || b.doc.hasUnsharedChanges)
    }

    func testKeepsWhatTwoPeopleChangeAboutTheSameMark() {
        let clock = FakeClock(), room = Room(clock)
        room.put(mark("m"))
        let a = User(room, lag: { 0.05 }), b = User(room, lag: { 0.05 })
        clock.pass()
        let moved = Box(x: 90, y: 90, w: 30, h: 40)
        a.doc.update("m") { $0.rect = moved }
        b.doc.update("m") { $0.comment = "Second" }
        b.doc.update("m") { $0.color = "#00ff00" }
        clock.pass()
        for u in [a, b] {
            XCTAssertEqual(u.marks["m"]?.rect, moved)
            XCTAssertEqual(u.marks["m"]?.comment, "Second")
            XCTAssertEqual(u.marks["m"]?.color, "#00ff00")
        }
        a.current.cut()
        a.doc.update("m") { $0.comment = nil }
        b.doc.update("m") { $0.strokeWidth = 7 }
        clock.pass(20)
        XCTAssertEqual(a.marks, b.marks)
        XCTAssertNil(a.marks["m"]?.comment)
        XCTAssertEqual(a.marks["m"]?.strokeWidth, 7)
        XCTAssertEqual(a.marks["m"]?.rect, moved)
    }

    func testUndoTakesBackOnlyOwnChanges() {
        let clock = FakeClock(), room = Room(clock)
        let a = User(room), b = User(room)
        clock.pass()
        a.doc.add(mark("mine")); clock.pass()
        b.doc.add(mark("theirs")); clock.pass()
        a.doc.undo(); clock.pass()
        XCTAssertEqual(b.doc.annotations.map(\.id), ["theirs"])
        XCTAssertEqual(a.marks, b.marks)
        a.doc.redo(); clock.pass()
        XCTAssertEqual(Set(b.marks.keys), ["mine", "theirs"])
    }

    func testUndoSkipsAMarkSomeoneElseChangedAfterwards() {
        let clock = FakeClock(), room = Room(clock)
        let a = User(room), b = User(room)
        clock.pass()
        a.doc.add(mark("one")); a.doc.add(mark("two")); a.doc.update("two") { $0.color = "#111111" }
        clock.pass()
        b.doc.update("two") { $0.color = "#222222" }
        clock.pass()
        a.doc.undo()
        clock.pass()
        XCTAssertEqual(b.doc.annotations.map(\.id), ["two"])
        XCTAssertEqual(b.marks["two"]?.color, "#222222")
    }

    func testWorkDoneWhileAwayIsSent() {
        let clock = FakeClock(), room = Room(clock)
        let a = User(room), b = User(room)
        clock.pass()
        a.current.cut(); clock.pass(0.001)
        a.doc.add(mark("offline")); b.doc.add(mark("meanwhile"))
        XCTAssertEqual(a.doc.sharing?.status, .connecting)
        XCTAssertFalse(a.doc.sharing!.isViewOnly)
        clock.pass(0.1)
        XCTAssertTrue(a.doc.hasUnsharedChanges)
        clock.pass(3)
        XCTAssertEqual(a.doc.sharing?.status, .live)
        XCTAssertEqual(Set(a.marks.keys), ["offline", "meanwhile"])
        XCTAssertEqual(a.marks, b.marks)
    }

    func testASilentConnectionIsReplaced() {
        let clock = FakeClock(), room = Room(clock)
        let a = User(room)
        clock.pass()
        a.current.silent = true // the phone changed networks, say
        a.doc.add(mark("x"))
        clock.pass(60)
        XCTAssertEqual(room.marks.keys.map { $0 }, ["x"])
        // coming back to the app doesn't wait for that
        a.current.silent = true
        clock.pass(20)
        a.session.reconnect()
        clock.pass(0.1)
        XCTAssertEqual(a.doc.sharing?.status, .live)
        XCTAssertFalse(a.current.silent)
    }

    func testRefusedChangesArePutBack() {
        let clock = FakeClock(), room = Room(clock)
        room.put(mark("old"))
        let a = User(room)
        clock.pass()
        room.refuse = "too large"
        a.doc.add(mark("big")); a.doc.remove("old")
        clock.pass()
        XCTAssertEqual(a.doc.annotations.map(\.id), ["old"])
        XCTAssertEqual(a.doc.sharing?.refused, "too large")
        XCTAssertFalse(a.doc.hasUnsharedChanges)
    }

    func testAViewingLinkChangesNothing() throws {
        let clock = FakeClock(), room = Room(clock)
        room.put(mark("old"))
        let v = User(room, role: "view")
        clock.pass()
        v.doc.add(mark("x")); v.doc.remove("old"); v.doc.update("old") { $0.comment = "x" }; v.doc.undo()
        clock.pass()
        XCTAssertEqual(room.seq, 1)
        XCTAssertEqual(v.doc.annotations, [mark("old")])
        XCTAssertNotNil(v.doc.pdfData())
    }

    func testTheFileStaysAsItIs() async throws {
        let clock = FakeClock(), room = Room(clock)
        let a = User(room, pdf: Fixtures.pdf(pages: 2))
        clock.pass()
        XCTAssertThrowsError(try a.doc.editPages([.delete(page: 0)])) { XCTAssertTrue($0 is SharedDocumentError) }
        XCTAssertThrowsError(try a.doc.insertBlankPage(at: 0)) { XCTAssertTrue($0 is SharedDocumentError) }
        let lines = await a.doc.textLines(page: 0)
        do { _ = try await a.doc.replaceText(page: 0, line: try XCTUnwrap(lines.first), with: "x"); XCTFail("edited") } catch { XCTAssertTrue(error is SharedDocumentError) }
        a.doc.leaveSharing()
        XCTAssertNoThrow(try a.doc.insertBlankPage(at: 0))
    }

    func testSharingEnds() {
        let clock = FakeClock(), room = Room(clock)
        let a = User(room)
        clock.pass()
        a.doc.add(mark("x")); clock.pass()
        a.current.say(["type": "ended"])
        clock.pass(60)
        XCTAssertEqual(a.statuses, [.live, .ended])
        XCTAssertTrue(room.links.isEmpty)
        XCTAssertFalse(a.doc.sharing!.isActive)
        a.doc.add(mark("own")) // what is on screen stays, and is the user's own from now on
        XCTAssertEqual(a.doc.annotations.count, 2)
        XCTAssertEqual(room.marks.count, 1)
    }

    func testLastChangesAreSentWhenLeaving() {
        let clock = FakeClock(), room = Room(clock)
        var a: User? = User(room), b: User? = User(room)
        clock.pass()
        a!.doc.add(mark("a")); a!.doc.leaveSharing()
        XCTAssertNil(a!.doc.sharing)
        clock.pass(1)
        XCTAssertEqual(Set(room.marks.keys), ["a"])
        XCTAssertEqual(room.links.count, 1)
        a = nil; b = nil
    }

    func testClosingTheDocumentLeaves() async {
        let clock = FakeClock(), room = Room(clock)
        var doc: StudioDocument? = StudioDocument(data: Fixtures.pdf(pages: 1), name: "x.pdf")!
        weak var gone = doc
        doc!.share(SharedSession(key: "k", name: "User", clock: clock) { Link(room, "edit", { 0.005 }) })
        clock.pass()
        doc!.add(mark("last"))
        doc = nil
        XCTAssertNil(gone)
        for _ in 0..<5 { await Task.yield() }
        clock.pass(1)
        XCTAssertEqual(Set(room.marks.keys), ["last"])
        XCTAssertTrue(room.links.isEmpty)
    }

    // Slow and broken networks, three people on the same few marks: everyone must end up with what the server has.
    func testRandomEditsUndoAndLostConnections() {
        for seed in 1...60 {
            var x = seed * 7919
            func rnd(_ n: Int) -> Int { x = (x &* 1_103_515_245 &+ 12345) & 0x7fff_ffff; return (x / 65536) % n }
            let clock = FakeClock(), room = Room(clock)
            let users = (0..<3).map { _ in User(room, lag: { Double(1 + rnd(200)) / 1000 }) }
            clock.pass(1.5)
            for i in 0..<80 {
                let u = users[rnd(3)], id = "m\(rnd(6))"
                switch rnd(11) {
                case 0..<4: if u.marks[id] != nil { u.doc.update(id) { $0.strokeWidth = Double(i) } } else { u.doc.add(mark(id) { $0.strokeWidth = Double(i) }) }
                case 4..<6: if u.marks[id] != nil { u.doc.remove(id) }
                case 6..<8: u.doc.undo()
                case 8: u.doc.redo()
                case 9: u.doc.checkpoint(); u.doc.update(id, live: true) { $0.opacity = Double(i) / 100 }
                default: u.current.cut()
                }
                clock.pass(Double(rnd(120)) / 1000)
            }
            clock.pass(40)
            for u in users {
                XCTAssertEqual(u.doc.sharing?.status, .live, "seed \(seed)")
                XCTAssertFalse(u.doc.hasUnsharedChanges, "seed \(seed)")
                XCTAssertEqual(u.marks, room.marks, "seed \(seed)")
                XCTAssertEqual(u.doc.annotations.count, u.marks.count, "seed \(seed)")
                XCTAssertEqual(u.doc.pdf.page(at: 0)!.annotations.count, u.marks.count, "seed \(seed)")
            }
        }
    }

    func testMarksFromOthersAreChecked() throws {
        let all = try JSONSerialization.jsonObject(with: Fixtures.data("shared-marks.json")) as! [String: Any]
        for (kind, expected) in [("accepted", true), ("ignored", false)] {
            for (name, value) in all[kind] as! [String: Any] {
                let clock = FakeClock(), room = Room(clock)
                _ = room.write("", [["key": "a:a", "value": value]])
                let u = User(room)
                clock.pass()
                XCTAssertEqual(!u.doc.annotations.isEmpty, expected, name)
                XCTAssertEqual(room.seq, 1, "\(name): nothing is sent back")
            }
        }
    }

    func testFormEntries() throws {
        let clock = FakeClock(), room = Room(clock)
        let pdf = try Fixtures.data("form.pdf")
        let a = User(room, pdf: pdf), b = User(room, pdf: pdf)
        clock.pass()
        func field(_ u: User, _ name: String) -> [PDFAnnotation] { u.doc.pdf.page(at: 0)!.annotations.filter { $0.fieldName == name } }
        field(a, "name")[0].widgetStringValue = "Asha"
        field(a, "agree")[0].buttonWidgetState = .onState
        field(a, "mode")[1].buttonWidgetState = .onState
        field(a, "course")[0].widgetStringValue = "Commerce"
        a.doc.pushForm()
        clock.pass()
        XCTAssertEqual(room.items["f:name"]?.value as? String, "Asha")
        XCTAssertEqual(room.items["f:agree"]?.value as? Bool, true)
        XCTAssertEqual(room.items["f:mode"]?.value as? String, "Campus", "as the web has it, not the button's number")
        XCTAssertEqual(room.items["f:course"]?.value as? String, "Commerce")
        XCTAssertEqual(field(b, "name")[0].widgetStringValue, "Asha")
        XCTAssertEqual(field(b, "agree")[0].buttonWidgetState, .onState)
        XCTAssertEqual(field(b, "mode").map { $0.buttonWidgetState == .onState }, [false, true])
        XCTAssertEqual(field(b, "course")[0].widgetStringValue, "Commerce")
        b.doc.pushForm(); clock.pass()
        XCTAssertEqual(room.seq, 1, "what came from someone else is not sent back")
        // the web takes an entry back by removing it
        _ = room.write("", [["key": "f:name", "value": NSNull()], ["key": "f:agree", "value": false]]); room.tell(); clock.pass()
        XCTAssertEqual(field(a, "name")[0].widgetStringValue ?? "", "")
        XCTAssertEqual(field(a, "agree")[0].buttonWidgetState, .offState)
        a.doc.pushForm(); clock.pass()
        XCTAssertEqual(room.seq, 2)
        // a viewing link can't type, and its saved copy is not read-only
        let v = User(room, role: "view", pdf: pdf)
        clock.pass()
        XCTAssertTrue(field(v, "name")[0].isReadOnly)
        XCTAssertFalse(PDFDocument(data: v.doc.pdfData()!)!.page(at: 0)!.annotations.first { $0.fieldName == "name" }!.isReadOnly)
        v.doc.leaveSharing()
        XCTAssertFalse(field(v, "name")[0].isReadOnly)
    }

    func testTotalsInASharedForm() async throws {
        let clock = FakeClock(), room = Room(clock), pdf = try FormFillingTests.invoice()
        let a = User(room, pdf: pdf), b = User(room, pdf: pdf), v = User(room, role: "view", pdf: pdf)
        clock.pass()
        for u in [a, b, v] { _ = await u.doc.checkForm() }
        func field(_ u: User, _ name: String) -> PDFAnnotation { u.doc.pdf.page(at: 0)!.annotations.first { $0.fieldName == name }! }
        field(a, "quantity 1").widgetStringValue = "2"; field(a, "price 1").widgetStringValue = "5"
        a.doc.pushForm(); clock.pass()
        XCTAssertEqual(room.items["f:total"]?.value as? String, "10.00")
        XCTAssertEqual(field(b, "total").widgetStringValue, "10.00")
        XCTAssertFalse(b.doc.isFormStarted)
        XCTAssertEqual(field(v, "total").widgetStringValue, "10.00")
        XCTAssertTrue(field(v, "total").isReadOnly)
        // both at the same time: each total has only one of the entries at first
        field(a, "quantity 1").widgetStringValue = "3"; field(b, "price 1").widgetStringValue = "7"
        a.doc.pushForm(); b.doc.pushForm(); clock.pass()
        for _ in 0..<2 { a.doc.pushForm(); b.doc.pushForm(); clock.pass() }
        XCTAssertEqual([a, b, v].map { field($0, "total").widgetStringValue }, ["21.00", "21.00", "21.00"])
        let seq = room.seq
        a.doc.pushForm(); b.doc.pushForm(); clock.pass()
        XCTAssertEqual(room.seq, seq)
        // what somebody else is still typing is left as it is
        _ = room.write("", [["key": "f:price 1", "value": "7.5"]]); room.tell(); clock.pass()
        a.doc.pushForm(); clock.pass()
        XCTAssertEqual(field(a, "price 1").widgetStringValue, "7.5")
        XCTAssertEqual(field(a, "total").widgetStringValue, "22.50")
    }

    func testLinks() {
        let id = String(repeating: "r", count: 22), key = String(repeating: "k", count: 32)
        let l = SharedDocumentLink(" https://pdf.example.com/app/#share=\(id).\(key)\n")
        XCTAssertEqual(l?.room, id); XCTAssertEqual(l?.key, key); XCTAssertNil(l?.server)
        let other = SharedDocumentLink(url: URL(string: "https://pdf.example.com/#share=\(id).\(key)&server=https%3A%2F%2Ftools.example.com%2Fpdf-api")!)
        XCTAssertEqual(other?.server?.absoluteString, "https://tools.example.com/pdf-api")
        XCTAssertEqual(PDFStudioServer(baseURL: other!.server!).liveURL(room: id).absoluteString, "wss://tools.example.com/pdf-api/shared/\(id)/live")
        XCTAssertEqual(PDFStudioServer(string: "localhost:8787")!.liveURL(room: id).absoluteString, "ws://localhost:8787/shared/\(id)/live")
        for bad in ["", "https://x.test/", "https://x.test/#page=2", "https://x.test/#share=abc", "https://x.test/#share=../../xxxxxxxxxxxx.\(key)",
                    "https://x.test/#share=\(id).\(key).\(key)", "https://x.test/#share=\(id).\(key)&server=javascript:alert(1)"] { XCTAssertNil(SharedDocumentLink(bad), bad) }
    }

    /// Against a real server with sharing on: PDFSTUDIO_SHARING_TEST=http://127.0.0.1:8787 swift test --filter SharingTests
    func testWithARealServer() async throws {
        guard let address = ProcessInfo.processInfo.environment["PDFSTUDIO_SHARING_TEST"] else { throw XCTSkip("needs a server") }
        struct Made: Decodable { let id, ownerKey, editKey, viewKey: String }
        let server = PDFStudioServer(string: address)!
        let big = mark("sig") { $0.kind = .signature; $0.image = "data:image/png;base64," + String(repeating: "A", count: 1_500_000) }
        var form = MultipartForm()
        form.file("file", filename: "प्लान.pdf", type: "application/pdf", data: try Fixtures.data("form.pdf"))
        form.file("changes", filename: "c.json", type: "application/json", data: try JSONEncoder().encode([Start(key: "a:old", value: mark("old") { $0.comment = "नमस्ते" }), Start(key: "a:sig", value: big)]))
        let made = try JSONDecoder().decode(Made.self, from: try await server.send(form.request(url: server.baseURL.appendingPathComponent("shared"))).0)
        func link(_ key: String) -> SharedDocumentLink { SharedDocumentLink("https://x.test/#share=\(made.id).\(key)")! }
        func until(_ what: String, _ ok: () -> Bool) async throws {
            for _ in 0..<100 where !ok() { try await Task.sleep(for: .milliseconds(50)) }
            XCTAssertTrue(ok(), what)
        }
        let a = try await StudioDocument.openShared(link(made.editKey), name: "Asha", server: server)
        let v = try await StudioDocument.openShared(link(made.viewKey), name: "Ravi", server: server)
        XCTAssertEqual(a.name, "प्लान.pdf")
        try await until("connected") { a.sharing?.status == .live && v.sharing?.status == .live && a.sharing?.others.count == 1 }
        XCTAssertEqual(a.annotation(id: "old")?.comment, "नमस्ते")
        XCTAssertEqual(v.sharing?.role, .view)
        XCTAssertEqual(v.annotation(id: "sig"), big, "more than the 1 MB a WebSocket takes unasked")
        a.add(mark("new")); a.showsPage(3)
        a.pdf.page(at: 0)!.annotations.first { $0.fieldName == "name" }!.widgetStringValue = "Asha"
        try await until("a new mark") { v.annotation(id: "new") == a.annotation(id: "new") }
        try await until("the page") { v.sharing?.others.first?.page == 3 }
        try await until("the form") { v.pdf.page(at: 0)!.annotations.first { $0.fieldName == "name" }!.widgetStringValue == "Asha" }
        a.add(mark("toobig") { $0.comment = String(repeating: "x", count: 2_100_000) })
        try await until("refused") { a.sharing?.refused != nil && a.annotation(id: "toobig") == nil }
        var stop = URLRequest(url: server.baseURL.appendingPathComponent("shared/\(made.id)"))
        stop.httpMethod = "DELETE"; stop.setValue(made.ownerKey, forHTTPHeaderField: "X-Share-Key")
        _ = try await server.send(stop)
        try await until("ended") { a.sharing?.status == .ended && v.sharing?.status == .ended }
        do { _ = try await StudioDocument.openShared(link(made.editKey), name: "x", server: server); XCTFail("opened") } catch { XCTAssertEqual((error as? PDFStudioServerError)?.status, 404) }
    }
    private struct Start: Encodable { let key: String; let value: Annotation }
}
