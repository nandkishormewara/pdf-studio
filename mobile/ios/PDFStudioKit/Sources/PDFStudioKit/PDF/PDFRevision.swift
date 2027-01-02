import CoreGraphics
import Foundation

/// Objects of a PDF by number, read through its cross-reference tables and streams.
final class PDFObjects {
    private enum Place { case at(Int), inStream(Int) }

    let bytes: [UInt8]
    /// where "%PDF-" starts; offsets in the file count from here
    let header: Int
    /// the last cross-reference section, and whether it is a stream
    let start: Int
    let usesStreams: Bool
    let trailer: PDFNode
    private(set) var size = 0
    private var places: [Int: (place: Place, generation: Int)] = [:]
    private var streams: [Int: [Int: PDFNode]] = [:]

    /// to read an encrypted file
    private let protection: PDFProtection?

    /// Nil for a file whose structure is damaged, or uses something not supported here.
    init?(_ data: Data, protection: PDFProtection? = nil) {
        self.protection = protection
        let b = [UInt8](data)
        bytes = b
        header = Self.find("%PDF-", in: b, from: 0, to: min(1024, b.count)) ?? 0
        guard let s = Self.find("startxref", in: b, from: max(0, b.count - 2048), to: b.count, last: true) else { return nil }
        var parser = PDFParser(b, at: s + 9)
        guard let first = parser.node()?.int else { return nil }
        start = first
        var top: PDFNode?
        var topIsStream = false
        var next: Int? = first
        var seen: Set<Int> = []
        var pending: [Int] = []
        while let at = next ?? pending.popLast() {
            next = nil
            guard seen.insert(at).inserted else { continue }
            guard at >= 0, header + at < b.count else { return nil }
            var p = PDFParser(b, at: header + at)
            guard let word = p.node() else { return nil }
            let dict: PDFNode
            if word.text == "xref" {
                guard let d = Self.table(&p, into: &places) else { return nil }
                dict = d
            } else {
                guard word.int != nil, p.node()?.int != nil, p.node()?.text == "obj", let d = p.node(), d["/Type"]?.text == "/XRef",
                      let length = d["/Length"]?.int, p.stream(), length >= 0, p.at + length <= b.count,
                      let content = Self.decode(Array(b[p.at..<p.at + length]), d), Self.stream(content, d, into: &places) else { return nil }
                dict = d
            }
            if top == nil { top = dict; topIsStream = word.text != "xref" }
            size = max(size, dict["/Size"]?.int ?? 0)
            if let previous = dict["/Prev"]?.int { pending.insert(previous, at: 0) }
            if let hybrid = dict["/XRefStm"]?.int { next = hybrid }
        }
        guard let top, top["/Root"]?.reference != nil else { return nil }
        trailer = top
        usesStreams = topIsStream
        size = max(size, (places.keys.max() ?? 0) + 1)
    }

    func generation(_ n: Int) -> Int { places[n]?.generation ?? 0 }

    /// The file has an object with this number (which may still be unreadable).
    func has(_ n: Int) -> Bool { switch places[n]?.place { case .at(let at): at > 0; case .inStream: true; case nil: false } }

    /// An object, and its data when it is a stream (as stored).
    func object(_ n: Int) -> (node: PDFNode, stream: [UInt8]?)? {
        guard let place = places[n]?.place else { return nil }
        switch place {
        case .at(let at):
            guard at > 0, header + at < bytes.count else { return nil }
            var p = PDFParser(bytes, at: header + at)
            guard p.node()?.int == n, p.node()?.int != nil, p.node()?.text == "obj", let node = p.node() else { return nil }
            guard case .dict = node, p.stream() else { return protection?.open(node, nil, n, generation(n)) ?? (node, nil) }
            guard let length = node["/Length"] == nil ? lengthFound(from: p.at, node) : resolve(node["/Length"])?.int,
                  length >= 0, p.at + length <= bytes.count else { return nil }
            let stream = Array(bytes[p.at..<p.at + length])
            return protection?.open(node, stream, n, generation(n)) ?? (node, stream)
        case .inStream(let holder):
            if streams[holder] == nil {
                guard case .at = places[holder]?.place, let (dict, data) = object(holder), let data, let content = Self.decode(data, dict),
                      let count = dict["/N"]?.int, let first = dict["/First"]?.int else { return nil }
                var head = PDFParser(content, at: 0)
                var found: [Int: PDFNode] = [:]
                for _ in 0..<count {
                    guard let number = head.node()?.int, let offset = head.node()?.int, first + offset < content.count else { return nil }
                    var p = PDFParser(content, at: first + offset)
                    found[number] = p.node()
                }
                streams[holder] = found
            }
            return streams[holder]?[n].map { ($0, nil) }
        }
    }

    /// The length of a stream that doesn't say it, like the fonts PDFKit adds for filled-in fields.
    private func lengthFound(from start: Int, _ node: PDFNode) -> Int? {
        let word = Array("endstream".utf8)
        // not packed: a font says how long it is in another place
        if node["/Filter"] == nil, let n = node["/Length1"]?.int, n >= 0, start + n <= bytes.count {
            var p = PDFParser(bytes, at: start + n)
            p.skip()
            if bytes[p.at...].starts(with: word) { return n }
        }
        guard var end = bytes[start...].firstRange(of: word)?.lowerBound else { return nil }
        if end > start, bytes[end - 1] == 0x0A { end -= 1 }
        if end > start, bytes[end - 1] == 0x0D { end -= 1 }
        return end - start
    }

    /// Some stream of the file doesn't say how long it is.
    var lacksLengths: Bool {
        guard Data(bytes).range(of: Data("/Length1".utf8)) != nil else { return false }
        return places.contains { n, entry in
            guard case .at(let at) = entry.place, at > 0, header + at < bytes.count else { return false }
            var p = PDFParser(bytes, at: header + at)
            guard p.node()?.int == n, p.node()?.int != nil, p.node()?.text == "obj", let node = p.node(), case .dict = node else { return false }
            return node["/Length"] == nil && p.stream()
        }
    }

    /// Follows a reference.
    func resolve(_ node: PDFNode?) -> PDFNode? {
        guard let node, let n = node.reference else { return node }
        return object(n)?.node
    }

    /// Object numbers of the pages, in order.
    func pages() -> [Int]? {
        var out: [Int] = []
        var seen: Set<Int> = []
        func walk(_ n: Int) -> Bool {
            guard seen.insert(n).inserted, let node = object(n)?.node else { return false }
            guard case .array(let kids)? = resolve(node["/Kids"]) else { out.append(n); return true }
            return kids.allSatisfy { $0.reference.map(walk) ?? false }
        }
        guard let root = resolve(trailer["/Root"]), let pages = root["/Pages"]?.reference, walk(pages) else { return nil }
        return out
    }

    private static func table(_ p: inout PDFParser, into places: inout [Int: (place: Place, generation: Int)]) -> PDFNode? {
        while let head = p.node() {
            if head.text == "trailer" { return p.node() }
            guard let first = head.int, let count = p.node()?.int, count >= 0 else { return nil }
            for n in first..<first + count {
                guard let at = p.node()?.int, let g = p.node()?.int, let kind = p.node()?.text else { return nil }
                if places[n] == nil { places[n] = (kind == "n" ? .at(at) : .at(-1), g) }
            }
        }
        return nil
    }

    private static func stream(_ data: [UInt8], _ dict: PDFNode, into places: inout [Int: (place: Place, generation: Int)]) -> Bool {
        guard case .array(let widths)? = dict["/W"], widths.count == 3, let size = dict["/Size"]?.int else { return false }
        let w = widths.map { $0.int ?? 0 }
        var index = [0, size]
        if case .array(let ranges)? = dict["/Index"] { index = ranges.compactMap(\.int) }
        guard w.allSatisfy({ (0...8).contains($0) }), index.count % 2 == 0 else { return false }
        var at = 0
        func field(_ i: Int, _ absent: Int) -> Int {
            if w[i] == 0 { return absent }
            defer { at += w[i] }
            return data[at..<at + w[i]].reduce(0) { ($0 & 0xFFFFFFFFFFFF) << 8 | Int($1) }
        }
        for pair in stride(from: 0, to: index.count, by: 2) {
            for n in index[pair]..<index[pair] + index[pair + 1] {
                guard at + w.reduce(0, +) <= data.count else { return false }
                let kind = field(0, 1), a = field(1, 0), c = field(2, 0)
                if places[n] == nil { places[n] = kind == 1 ? (.at(a), c) : kind == 2 ? (.inStream(a), 0) : (.at(-1), c) }
            }
        }
        return true
    }

    /// The data of an object or cross-reference stream, which use Flate with or without a PNG predictor.
    private static func decode(_ data: [UInt8], _ dict: PDFNode) -> [UInt8]? {
        var filter = dict["/Filter"], parms = dict["/DecodeParms"]
        if case .array(let list)? = filter { guard list.count <= 1 else { return nil }; filter = list.first }
        if case .array(let list)? = parms { parms = list.first }
        guard let filter else { return data }
        guard filter.text == "/FlateDecode", data.count > 2,
              let plain = try? (Data(data.dropFirst(2)) as NSData).decompressed(using: .zlib) as Data else { return nil }
        let predictor = parms?["/Predictor"]?.int ?? 1
        if predictor < 2 { return [UInt8](plain) }
        guard predictor >= 10, (parms?["/Colors"]?.int ?? 1) == 1, (parms?["/BitsPerComponent"]?.int ?? 8) == 8 else { return nil }
        let columns = parms?["/Columns"]?.int ?? 1
        let input = [UInt8](plain)
        var out: [UInt8] = []
        var above = [UInt8](repeating: 0, count: columns)
        for row in stride(from: 0, to: input.count - columns, by: columns + 1) {
            var line = Array(input[row + 1...row + columns])
            for i in 0..<columns {
                let left = i > 0 ? line[i - 1] : 0, up = above[i], corner = i > 0 ? above[i - 1] : 0
                switch input[row] {
                case 0: break
                case 1: line[i] &+= left
                case 2: line[i] &+= up
                case 3: line[i] &+= UInt8((Int(left) + Int(up)) / 2)
                case 4:
                    let p = Int(left) + Int(up) - Int(corner)
                    let d = (abs(p - Int(left)), abs(p - Int(up)), abs(p - Int(corner)))
                    line[i] &+= d.0 <= d.1 && d.0 <= d.2 ? left : d.1 <= d.2 ? up : corner
                default: return nil
                }
            }
            out += line
            above = line
        }
        return out
    }

    static func find(_ text: String, in b: [UInt8], from: Int, to: Int, last: Bool = false) -> Int? {
        let x = [UInt8](text.utf8)
        guard to - x.count >= from else { return nil }
        let match = { (i: Int) in b[i] == x[0] && b[i..<i + x.count].elementsEqual(x) }
        return last ? (from...to - x.count).last(where: match) : (from...to - x.count).first(where: match)
    }
}

/// Saving a signed PDF. A signature covers the bytes of the file as it was signed, and PDFKit always writes the file
/// again, which breaks it. So the original bytes are kept, and the marks and form entries are taken from PDFKit's copy
/// and appended (an incremental update, PDF 32000 §7.5.6).
struct PDFRevision {
    /// An annotation as it is in the original file.
    struct Origin: Equatable { let page: Int; let subtype: String; let rect: CGRect; let name: String? }
    struct Changes {
        /// marks of the original file that were changed or deleted
        var removed: [Origin] = []
        /// marks to take from PDFKit's copy, by page and `/NM`
        var added: [(page: Int, id: String)] = []
        /// form fields to take from PDFKit's copy: the n-th widget of a page
        var widgets: [(page: Int, index: Int)] = []
        var isEmpty: Bool { removed.isEmpty && added.isEmpty && widgets.isEmpty }
    }

    let original: Data
    /// What the signatures allow: certified documents can forbid marks, or any change.
    let allowsMarks: Bool
    let allowsForms: Bool

    /// Nil when `data` has no signature that covers it as it is now (a file written again after signing has none).
    init?(signed data: Data) {
        guard data.range(of: Data("/ByteRange".utf8)) != nil, let file = PDFObjects(data), file.trailer["/Encrypt"] == nil,
              Self.coversItself(file.bytes) else { return nil }
        original = data
        var level = 3
        if let root = file.resolve(file.trailer["/Root"]), let perms = file.resolve(root["/Perms"]), let certified = file.resolve(perms["/DocMDP"]) {
            level = 2
            if case .array(let refs)? = file.resolve(certified["/Reference"]) {
                for r in refs { if let p = file.resolve(file.resolve(file.resolve(r)?["/TransformParams"])?["/P"])?.int { level = p } }
            }
        }
        allowsMarks = level >= 3
        allowsForms = level >= 2
    }

    /// A /ByteRange whose gap is exactly a signature's hex string. After a rewrite the offsets no longer fit.
    private static func coversItself(_ b: [UInt8]) -> Bool {
        var from = 0
        while let i = PDFObjects.find("/ByteRange", in: b, from: from, to: b.count) {
            from = i + 10
            var p = PDFParser(b, at: from)
            guard case .array(let parts)? = p.node() else { continue }
            let v = parts.compactMap(\.int)
            guard v.count == 4, v[0] == 0, v[1] > 0, v[2] > v[1], v[3] >= 0, v[2] <= b.count, v[3] <= b.count - v[2] else { continue }
            if b[v[1]] == 0x3C, b[v[2] - 1] == 0x3E { return true }
        }
        return false
    }

    /// The original bytes followed by `changes`, taken from `saved` (PDFKit's copy of the changed document). Nil when the
    /// two files can't be matched.
    func appending(_ changes: Changes, from saved: Data) -> Data? {
        if changes.isEmpty { return original }
        guard let base = PDFObjects(original), let copy = PDFObjects(saved), let pages = base.pages(), let copyPages = copy.pages(),
              pages.count == copyPages.count else { return nil }
        var writer = Writer(base: base, copy: copy, numbers: Dictionary(zip(copyPages, pages), uniquingKeysWith: { a, _ in a }))

        for page in Set(changes.widgets.map(\.page)) {
            guard pages.indices.contains(page), let was = Self.widgets(base, pages[page]), let now = Self.widgets(copy, copyPages[page]),
                  was.count == now.count else { return nil }
            for w in changes.widgets where w.page == page {
                guard was.indices.contains(w.index), writer.fill(was[w.index], from: now[w.index]) else { return nil }
            }
        }

        for page in Set(changes.removed.map(\.page) + changes.added.map(\.page)).sorted() {
            guard pages.indices.contains(page), var annots = Self.annotations(base, pages[page]) else { return nil }
            var gone = IndexSet()
            for origin in changes.removed where origin.page == page {
                let candidates = annots.indices.filter { i in
                    guard !gone.contains(i), let d = base.resolve(annots[i]), d["/Subtype"]?.text == "/" + origin.subtype else { return false }
                    if let name = origin.name, let nm = base.resolve(d["/NM"])?.string { return nm == name }
                    return Self.close(base, d["/Rect"], origin.rect)
                }
                guard let i = candidates.first else { return nil }
                gone.insert(i)
                if let popup = base.resolve(annots[i])?["/Popup"]?.reference, let j = annots.firstIndex(where: { $0.reference == popup }) { gone.insert(j) }
            }
            annots = annots.indices.filter { !gone.contains($0) }.map { annots[$0] }

            guard let fresh = Self.annotations(copy, copyPages[page]) else { return nil }
            for (_, id) in changes.added.filter({ $0.page == page }) {
                guard let node = fresh.first(where: { copy.resolve($0)?["/Subtype"]?.text != "/Popup" && copy.resolve(copy.resolve($0)?["/NM"])?.string == id }),
                      let number = node.reference else { return nil }
                annots.append(writer.take(.raw("\(number) 0 R")))
                // a comment's pop-up window is listed on the page as well
                if let popup = copy.resolve(node)?["/Popup"], popup.reference != nil, fresh.contains(where: { $0.reference == popup.reference }) {
                    annots.append(writer.take(popup))
                }
            }
            writer.setAnnotations(annots, page: pages[page])
        }
        return writer.write()
    }

    private static func annotations(_ file: PDFObjects, _ page: Int) -> [PDFNode]? {
        guard let node = file.object(page)?.node else { return nil }
        guard let annots = file.resolve(node["/Annots"]), annots.text != "null" else { return [] }
        if case .array(let items) = annots { return items }
        return nil
    }

    private static func widgets(_ file: PDFObjects, _ page: Int) -> [Int]? {
        annotations(file, page)?.filter { file.resolve($0)?["/Subtype"]?.text == "/Widget" }.compactMap(\.reference)
    }

    private static func close(_ file: PDFObjects, _ node: PDFNode?, _ r: CGRect) -> Bool {
        guard case .array(let items)? = file.resolve(node) else { return false }
        let v = items.compactMap { file.resolve($0)?.text.flatMap { Double($0) } }
        guard v.count == 4 else { return false }
        return abs(min(v[0], v[2]) - r.minX) <= 2 && abs(min(v[1], v[3]) - r.minY) <= 2 && abs(max(v[0], v[2]) - r.maxX) <= 2 && abs(max(v[1], v[3]) - r.maxY) <= 2
    }

    /// Collects changed objects of `base`, and new ones copied from `copy` under new numbers.
    private struct Writer {
        let base: PDFObjects
        let copy: PDFObjects
        /// number in `copy` → number in the result
        var numbers: [Int: Int]
        var next: Int
        var objects: [Int: (node: PDFNode, stream: [UInt8]?)] = [:]

        init(base: PDFObjects, copy: PDFObjects, numbers: [Int: Int]) {
            self.base = base; self.copy = copy; self.numbers = numbers
            next = base.size
        }

        /// A value of `copy` as it goes in the result, with everything it refers to. Pages become the original's pages.
        mutating func take(_ node: PDFNode) -> PDFNode {
            switch node {
            case .string: return node
            case .array(let items): return .array(items.map { take($0) })
            case .dict(let entries): return .dict(entries.map { ($0.0, take($0.1)) })
            case .raw:
                guard let n = node.reference else { return node }
                if let known = numbers[n] { return .raw("\(known) \(base.generation(known)) R") }
                guard let (value, stream) = copy.object(n), !["/Pages", "/Page", "/Catalog"].contains(value["/Type"]?.text ?? "") else { return .raw("null") }
                let number = next
                next += 1
                numbers[n] = number
                objects[number] = (.raw("null"), nil) // for loops back to this object
                var taken = take(value)
                if let stream { taken.set("/Length", .raw("\(stream.count)")) }
                objects[number] = (taken, stream)
                return .raw("\(number) 0 R")
            }
        }

        func current(_ n: Int) -> PDFNode? { objects[n]?.node ?? base.object(n)?.node }

        /// The object that holds a widget's value: the widget itself, or the field it belongs to.
        private static func field(_ widget: Int, in file: PDFObjects) -> Int {
            guard let node = file.object(widget)?.node, node["/T"] == nil, let parent = node["/Parent"]?.reference else { return widget }
            return parent
        }

        /// Copies a widget's value and appearance. False when the two aren't the same field.
        mutating func fill(_ widget: Int, from other: Int) -> Bool {
            let field = Self.field(widget, in: base), otherField = Self.field(other, in: copy)
            guard base.resolve(base.object(field)?.node["/T"])?.string == copy.resolve(copy.object(otherField)?.node["/T"])?.string,
                  var node = current(widget), let from = copy.object(other)?.node else { return false }
            for key in ["/AP", "/AS"] { if let value = from[key] { node.set(key, take(value)) } }
            objects[widget] = (node, nil)
            guard var holder = current(field), let value = copy.object(otherField)?.node["/V"] else { return true }
            holder.set("/V", take(value))
            objects[field] = (holder, nil)
            return true
        }

        mutating func setAnnotations(_ annots: [PDFNode], page: Int) {
            guard var node = current(page) else { return }
            if let array = node["/Annots"]?.reference { objects[array] = (.array(annots), nil); return }
            node.set("/Annots", .array(annots))
            objects[page] = (node, nil)
        }

        func write() -> Data {
            var out = Data(base.bytes)
            if out.last != 0x0A { out.append(0x0A) }
            var entries: [(n: Int, g: Int, at: Int)] = []
            for (n, object) in objects.sorted(by: { $0.key < $1.key }) {
                let g = base.generation(n)
                entries.append((n, g, out.count - base.header))
                out.append(contentsOf: "\(n) \(g) obj\n".utf8)
                object.node.write(to: &out)
                if let stream = object.stream { out.append(contentsOf: "\nstream\n".utf8); out.append(contentsOf: stream); out.append(contentsOf: "\nendstream".utf8) }
                out.append(contentsOf: "\nendobj\n".utf8)
            }
            var trailer: [(String, PDFNode)] = [("/Root", base.trailer["/Root"]!), ("/Prev", .raw("\(base.start)"))]
            if let info = base.trailer["/Info"] { trailer.append(("/Info", info)) }
            if case .array(let id)? = base.resolve(base.trailer["/ID"]), let first = id.first {
                trailer.append(("/ID", .array([first, .string((0..<16).map { _ in UInt8.random(in: 0...255) })])))
            }
            let start = out.count - base.header
            if base.usesStreams { entries.append((next, 0, start)) }
            // runs of consecutive numbers share a section
            var runs: [[(n: Int, g: Int, at: Int)]] = []
            for e in entries { if let last = runs.last?.last, last.n + 1 == e.n { runs[runs.count - 1].append(e) } else { runs.append([e]) } }
            if base.usesStreams {
                var rows: [UInt8] = []
                for e in entries { rows += [1, UInt8(e.at >> 24 & 255), UInt8(e.at >> 16 & 255), UInt8(e.at >> 8 & 255), UInt8(e.at & 255), UInt8(e.g >> 8 & 255), UInt8(e.g & 255)] }
                let index = PDFNode.array(runs.flatMap { [.raw("\($0[0].n)"), .raw("\($0.count)")] })
                out.append(contentsOf: "\(next) 0 obj\n".utf8)
                PDFNode.dict([("/Type", .raw("/XRef")), ("/W", .array([.raw("1"), .raw("4"), .raw("2")])), ("/Index", index),
                              ("/Size", .raw("\(next + 1)")), ("/Length", .raw("\(rows.count)"))] + trailer).write(to: &out)
                out.append(contentsOf: "\nstream\n".utf8); out.append(contentsOf: rows); out.append(contentsOf: "\nendstream\nendobj\n".utf8)
            } else {
                out.append(contentsOf: "xref\n".utf8)
                for run in runs {
                    out.append(contentsOf: "\(run[0].n) \(run.count)\n".utf8)
                    for e in run { out.append(contentsOf: String(format: "%010d %05d n \n", e.at, e.g).utf8) }
                }
                out.append(contentsOf: "trailer\n".utf8)
                PDFNode.dict([("/Size", .raw("\(next)"))] + trailer).write(to: &out)
                out.append(0x0A)
            }
            out.append(contentsOf: "startxref\n\(start)\n%%EOF\n".utf8)
            return out
        }
    }
}

/// Ticks as other readers expect them.
///
/// PDFKit saves a checkbox or radio button that was changed with its value as text (`/V (Yes)` instead of `/V /Yes`) and
/// its state still `/Off`, and puts one drawing in place of the ones for on and off. PDFKit reads that back; other readers
/// show an empty box.
extension PDFRevision {
    /// `saved` (written by PDFKit, not protected) with its buttons corrected, added at the end. `ticked` says which buttons
    /// are on: for each page, one entry per form widget. The drawings come from `original`, the file as it was opened.
    static func correctingButtons(in saved: Data, ticked: [[Bool]], original: Data?) -> Data {
        guard let file = PDFObjects(saved), let pages = file.pages(), pages.count == ticked.count else { return saved }
        let first = original.flatMap { PDFObjects($0) }
        var drawings: [String: PDFNode]?
        var writer = Writer(base: file, copy: first ?? file, numbers: [:])
        for (page, ticks) in zip(pages, ticked) where !ticks.isEmpty {
            guard let widgets = widgets(file, page), widgets.count == ticks.count else { continue }
            for (widget, isOn) in zip(widgets, ticks) {
                guard let button = Button(widget, in: file), button.isMisstated(isOn) else { continue }
                if drawings == nil { drawings = first.map(Self.drawings) ?? [:] }
                var node = button.node
                node.set("/AS", .raw(isOn ? button.on : "/Off"))
                if button.field != widget { node.remove("/V") }
                if !button.hasStates {
                    // PDFKit's one drawing shows the current state, the "pressed" ones stand in for the other
                    let pressed = file.resolve(file.resolve(node["/AP"])?["/D"])
                    let current = file.resolve(node["/AP"])?["/N"]
                    var states: [(String, PDFNode)] = []
                    for (name, now) in [(button.on, isOn), ("/Off", !isOn)] {
                        if let drawing = now ? current : pressed?[name] { states.append((name, drawing)) }
                    }
                    var ap = file.resolve(node["/AP"]) ?? .dict([])
                    ap.set("/N", drawings?[button.key].map { writer.take($0) } ?? .dict(states))
                    node.set("/AP", ap)
                }
                if button.field == widget {
                    node.set("/V", .raw(isOn ? button.on : "/Off"))
                } else if var field = writer.current(button.field) {
                    if isOn { field.set("/V", .raw(button.on)) }
                    else if field["/V"].map({ $0.bytes != nil || $0.text == button.on }) ?? false, !button.siblingIsOn(ticks, widgets, file) { field.set("/V", .raw("/Off")) }
                    writer.objects[button.field] = (field, nil)
                }
                writer.objects[widget] = (node, nil)
            }
        }
        return writer.objects.isEmpty ? saved : writer.write()
    }

    /// The on and off drawings of every button of a file that has both.
    private static func drawings(_ file: PDFObjects) -> [String: PDFNode] {
        var out: [String: PDFNode] = [:]
        for page in file.pages() ?? [] {
            for widget in widgets(file, page) ?? [] {
                guard let b = Button(widget, in: file), b.hasStates, let n = file.resolve(b.node["/AP"])?["/N"] else { continue }
                out[b.key] = file.resolve(n)
            }
        }
        return out
    }

    /// A checkbox or radio button of a file.
    private struct Button {
        let node: PDFNode
        /// the object that holds the value: the widget itself, or its field
        let field: Int
        /// the state that means on, e.g. "/Yes"
        let on: String
        /// the drawings for on and off are kept apart
        let hasStates: Bool
        /// the same for one button in two versions of a file
        let key: String
        private let value: PDFNode?

        init?(_ widget: Int, in file: PDFObjects) {
            guard let node = file.object(widget)?.node else { return nil }
            var chain: [(n: Int, node: PDFNode)] = [(widget, node)]
            while let up = chain.last?.node["/Parent"]?.reference, chain.count < 32, let next = file.object(up)?.node { chain.append((up, next)) }
            let inherited = { (entry: String) in chain.lazy.compactMap { file.resolve($0.node[entry]) }.first }
            guard inherited("/FT")?.text == "/Btn", (inherited("/Ff")?.int ?? 0) & 1 << 16 == 0, let ap = file.resolve(node["/AP"]) else { return nil }
            var states: [String] = []
            for look in ["/N", "/D"] {
                if case .dict(let entries)? = file.resolve(ap[look]), file.resolve(ap[look])?["/Subtype"] == nil { states += entries.map(\.0) }
            }
            guard let on = states.first(where: { $0 != "/Off" }) else { return nil }
            self.node = node
            self.on = on
            hasStates = file.resolve(ap["/N"])?["/BBox"] == nil
            let holder = node["/T"] == nil && chain.count > 1 ? chain[1].n : widget
            field = holder
            value = file.resolve(chain.first { $0.n == holder }?.node["/V"])
            var rect = ""
            if case .array(let r)? = file.resolve(node["/Rect"]) { rect = r.compactMap { file.resolve($0)?.text.flatMap(Double.init) }.map { "\(Int($0.rounded()))" }.joined(separator: " ") }
            key = chain.compactMap { file.resolve($0.node["/T"])?.string }.joined(separator: "\n") + "|" + on + "|" + rect
        }

        /// The file says something else than `isOn`, or says it in PDFKit's way.
        func isMisstated(_ isOn: Bool) -> Bool {
            !hasStates || node["/V"]?.bytes != nil || value?.bytes != nil || (node["/AS"]?.text ?? "/Off") != (isOn ? on : "/Off")
        }

        func siblingIsOn(_ ticks: [Bool], _ widgets: [Int], _ file: PDFObjects) -> Bool {
            zip(widgets, ticks).contains { $1 && file.object($0)?.node["/Parent"]?.reference == field }
        }
    }
}
