import CoreGraphics
import Foundation

/// Adds, changes and removes the form fields of a PDF. Writes the same as `web/src/sdk/formBuilder.ts`;
/// mobile/shared/form-builder.json checks that.
final class FormEditor {
    private let file: PDFFile
    private let catalog: Int
    /// the AcroForm
    private var form: Int?
    private static let grey: [Double] = [0.45, 0.45, 0.45]
    private static let inherited = ["/FT", "/Ff", "/V", "/DV", "/DA", "/Q", "/MaxLen", "/Opt"]
    private enum Flag { static let readOnly = 1, required = 2, multiline = 1 << 12, password = 1 << 13, radio = 1 << 15, push = 1 << 16, combo = 1 << 17, comb = 1 << 24 }

    private struct Field {
        /// the object that holds the field's value
        let n: Int
        let name: String
        /// the boxes on the pages, in the field's own order; the field itself when it has just one and is one object with it
        let boxes: [Int]
        var isOneObject: Bool { boxes == [n] }
    }

    init?(_ data: Data, protection: PDFProtection? = nil) {
        guard let file = PDFFile(data, protection: protection), let root = file.root, let node = file.object(root)?.node else { return nil }
        self.file = file
        catalog = root
        form = node["/AcroForm"]?.reference.flatMap { file.object($0) == nil ? nil : $0 }
        if form == nil, let inline = file.resolve(node["/AcroForm"]) { setForm(inline) }
        isRepaired = repair()
    }

    /// Something had to be put right to read the form.
    private(set) var isRepaired = false

    /// `data`, written by PDFKit, with what it left out of the form: boxes, what groups of buttons had in `original`, and
    /// the scripts of its fields, which also carry their rules.
    static func repaired(_ data: Data, original: Data?, scripts: Scripts? = nil) -> Data {
        guard let e = FormEditor(data) else { return data }
        let isRestored = e.restoreButtons(from: original), hasScripts = scripts.map(e.restore) ?? false
        guard e.isRepaired || isRestored || hasScripts else { return data }
        return e.data() ?? data
    }

    /// The scripts of a form by the names of its fields, and the order in which readers calculate.
    struct Scripts: Equatable, Sendable {
        fileprivate var names: Set<String> = [], fields: [String: RuleScripts] = [:], order: [String] = []

        /// Those of a file whose pages were added: a field that is here already keeps its own.
        mutating func add(_ other: Scripts) {
            let new = other.names.subtracting(names)
            fields.merge(other.fields.filter { new.contains($0.key) }) { a, _ in a }
            order += other.order.filter(new.contains)
            names.formUnion(new)
        }
    }

    static func scripts(_ data: Data, protection: PDFProtection? = nil) -> Scripts {
        guard let e = FormEditor(data, protection: protection) else { return Scripts() }
        var out = Scripts(), byNumber: [Int: String] = [:]
        for f in e.fields() {
            byNumber[f.n] = f.name
            out.names.insert(f.name)
            let own = e.scripts(f, scriptKeys + (f.isOneObject ? pointerKeys : []))
            if !own.isEmpty { out.fields[f.name] = own }
        }
        if let form = e.form { out.order = e.references(e.node(form)["/CO"]).compactMap { byNumber[$0] } }
        return out
    }

    /// PDFKit leaves out all scripts once pages were moved, added or removed.
    private func restore(_ was: Scripts) -> Bool {
        guard !was.fields.isEmpty, let form else { return false }
        var changed = false
        let all = fields()
        for f in all {
            guard let own = was.fields[f.name], scripts(f).isEmpty else { continue }
            write(own, over: [:], f)
            changed = true
        }
        let order = was.order.flatMap { name in all.filter { $0.name == name }.map(\.n) }
        if !order.isEmpty, references(node(form)["/CO"]).isEmpty || changed {
            setItems(form, "/CO", order.map(file.reference))
            changed = true
        }
        return changed
    }

    /// PDFKit of iOS 26 / macOS 26 saves a group of buttons without the list of their values (/Opt), and with the
    /// flags that make them radio buttons only on the boxes.
    private func restoreButtons(from original: Data?) -> Bool {
        var changed = false
        var first: (editor: FormEditor, fields: [Field])?
        for f in fields() where inherited(f.n, "/FT")?.name == "Btn" {
            if inherited(f.n, "/Ff") == nil, let ff = f.boxes.lazy.compactMap({ self.file.resolve(self.node($0)["/Ff"]) }).first {
                edit(f.n) { $0.set("/Ff", ff) }
                changed = true
            }
            guard inherited(f.n, "/Opt") == nil else { continue }
            if first == nil {
                guard let editor = original.flatMap({ FormEditor($0) }) else { continue }
                first = (editor, editor.fields())
            }
            guard let (editor, was) = first, let old = was.first(where: { $0.name == f.name }), editor.inherited(old.n, "/Opt") != nil else { continue }
            let values = editor.radioValues(old), states = old.boxes.map(editor.onState)
            // a page with some of the buttons may be gone
            let kept = f.boxes.enumerated().compactMap { i, b in
                f.boxes.count == old.boxes.count ? values[i] : onState(b).flatMap { states.firstIndex(of: $0) }.map { values[$0] }
            }
            guard kept.count == f.boxes.count else { continue }
            edit(f.n) { $0.set("/Opt", .array(kept.map(Self.string))) }
            changed = true
        }
        return changed
    }

    /// When pages were moved or added, PDFKit lists copies of the fields in the form, not the boxes on the pages, leaves some
    /// out, and puts whole names on them. Lists the boxes themselves.
    private func repair() -> Bool {
        let listed = Set(fields().flatMap(\.boxes)), all = file.pages.flatMap { references(node($0)["/Annots"]) }
        let lost = all.filter { !listed.contains($0) && file.resolve(node($0)["/Subtype"])?.name == "Widget" && inherited($0, "/FT") != nil }
        guard !lost.isEmpty else { return false }
        let shown = Set(all)
        var tops: [Int] = []
        for n in lost {
            guard node(n)["/T"] == nil, let parent = node(n)["/Parent"]?.reference, file.object(parent) != nil else { tops.append(n); continue }
            if tops.contains(parent) { continue }
            setItems(parent, "/Kids", all.filter { node($0)["/Parent"]?.reference == parent }.map(file.reference))
            // flags of the group that only its boxes have
            if inherited(parent, "/Ff") == nil, let ff = file.resolve(node(n)["/Ff"]) { edit(parent) { $0.set("/Ff", ff) } }
            tops.append(parent)
        }
        for n in tops where inherited(n, "/T") != nil && node(n)["/Parent"]?.reference == nil {
            let form = theForm(), list = references(node(form)["/Fields"])
            guard let name = file.resolve(node(n)["/T"])?.string else { continue }
            if !list.contains(n) {
                let copy = list.firstIndex { !shown.contains($0) && node($0)["/Kids"] == nil && file.resolve(node($0)["/T"])?.string == name }
                var next = items(node(form)["/Fields"])
                if let copy { next = next.map { $0.reference == list[copy] ? file.reference(n) : $0 } } else { next.append(file.reference(n)) }
                setItems(form, "/Fields", next)
            }
            let parts = name.components(separatedBy: ".")
            if parts.count > 1, !parts.contains(""), !isTaken(name, fields().filter { $0.n != n }.map(\.name)) { place(n, parts) }
        }
        return true
    }

    func data() -> Data? { file.data() }

    /// The object numbers of the form boxes on each page, in the order PDFKit lists them. Empty when they can't be told.
    static func widgets(_ data: Data) -> [[Int]] {
        guard let file = PDFFile(data) else { return [] }
        return file.pages.map { page in
            (file.resolve(file.object(page)?.node["/Annots"])?.items ?? []).compactMap { a in
                guard file.resolve(a)?["/Subtype"]?.name == "Widget" else { return nil }
                return a.reference ?? 0
            }
        }
    }

    // MARK: - Objects

    private func node(_ n: Int) -> PDFNode { file.object(n)?.node ?? .dict([]) }
    private func edit(_ n: Int, _ change: (inout PDFNode) -> Void) {
        var d = node(n)
        change(&d)
        file.set(n, d)
    }

    private func setForm(_ node: PDFNode) {
        let ref = file.add(node)
        form = ref.reference
        edit(catalog) { $0.set("/AcroForm", ref) }
    }

    private func theForm() -> Int {
        if form == nil { setForm(.dict([("/Fields", .array([]))])) }
        return form!
    }

    private func items(_ node: PDFNode?) -> [PDFNode] { file.resolve(node)?.items ?? [] }
    private func references(_ node: PDFNode?) -> [Int] { items(node).compactMap(\.reference) }

    /// An entry of a field, or of the groups it is in.
    private func inherited(_ n: Int, _ key: String) -> PDFNode? {
        var at: Int? = n
        for _ in 0..<64 {
            guard let i = at else { return nil }
            let d = node(i)
            if let v = file.resolve(d[key]) { return v }
            at = d["/Parent"]?.reference
        }
        return nil
    }

    private func flags(_ n: Int) -> Int { inherited(n, "/Ff")?.int ?? 0 }
    private func setFlag(_ n: Int, _ flag: Int, _ on: Bool) {
        let now = flags(n)
        edit(n) { $0.set("/Ff", .raw("\(on ? now | flag : now & ~flag)")) }
    }

    private func type(_ n: Int) -> FormFieldType? {
        switch inherited(n, "/FT")?.name {
        case "Tx": return .text
        case "Sig": return .signature
        case "Ch": return flags(n) & Flag.combo != 0 ? .dropdown : .list
        case "Btn": return flags(n) & Flag.push != 0 ? nil : flags(n) & Flag.radio != 0 ? .radio : .checkbox
        default: return nil
        }
    }

    private func fields() -> [Field] {
        guard let form else { return [] }
        var out: [Field] = [], seen = Set<Int>()
        func walk(_ n: Int, _ group: String) {
            guard seen.insert(n).inserted, seen.count < 100_000 else { return }
            let d = node(n), own = file.resolve(d["/T"])?.string
            let name = [group, own ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
            let kids = references(d["/Kids"])
            if file.resolve(d["/Kids"]) == nil { out.append(Field(n: n, name: name, boxes: [n])) }
            else if kids.contains(where: { node($0)["/T"] != nil }) { for k in kids { walk(k, name) } }
            else if inherited(n, "/FT") != nil { out.append(Field(n: n, name: name, boxes: kids)) }
        }
        for n in references(node(form)["/Fields"]) { walk(n, "") }
        return out
    }

    private func find(_ box: Int) throws -> (field: Field, index: Int) {
        for f in fields() { if let i = f.boxes.firstIndex(of: box) { return (f, i) } }
        throw FormBuilderError.notFound
    }

    /// Every box of every field, page by page.
    func boxes(_ geometries: [PageGeometry]) -> [FormFieldBox] {
        var owners: [Int: (Field, Int)] = [:]
        for f in fields() { for (i, b) in f.boxes.enumerated() { owners[b] = (f, i) } }
        var values: [Int: [String]] = [:], rules: [Int: (rules: FormRules?, isUnknown: Bool)] = [:]
        return zip(file.pages, geometries).enumerated().flatMap { index, page in
            references(node(page.0)["/Annots"]).compactMap { n -> FormFieldBox? in
                let d = node(n)
                guard let (f, i) = owners[n], let type = type(f.n), !f.name.isEmpty, (file.resolve(d["/F"])?.int ?? 0) & 2 == 0, let r = rect(n) else { return nil }
                let bits = flags(f.n), options = type == .dropdown || type == .list ? self.options(f.n) : []
                if type == .radio, values[f.n] == nil { values[f.n] = radioValues(f) }
                if type == .text, rules[f.n] == nil { rules[f.n] = FormRules.read(scripts(f)) }
                let mk = file.resolve(d["/MK"]), length = inherited(f.n, "/MaxLen")?.int ?? 0
                return FormFieldBox(
                    id: n, page: index, rect: page.1.toPage(r), type: type, name: f.name,
                    label: (file.resolve(d["/TU"]) ?? inherited(f.n, "/TU"))?.string ?? "", isRequired: bits & Flag.required != 0, isReadOnly: bits & Flag.readOnly != 0,
                    hasBorder: !items(mk?["/BC"]).isEmpty && borderWidth(d) != 0, isMultiline: type == .text && bits & Flag.multiline != 0, isComb: type == .text && bits & Flag.comb != 0,
                    maxLength: type == .text && length > 0 ? length : nil, fontSize: [.text, .dropdown, .list].contains(type) ? Self.size(appearance(n, f.n)) : 0,
                    options: options.map(\.label), optionValues: options.map(\.value), value: values[f.n]?[i] ?? "", isSigned: type == .signature && file.resolve(node(f.n)["/V"]) != nil,
                    rules: rules[f.n]?.rules, hasOwnScript: rules[f.n]?.isUnknown ?? false)
            }
        }
    }

    // MARK: - Names

    static func collapsed(_ s: String) -> String {
        s.split(whereSeparator: { $0.unicodeScalars.allSatisfy(CharacterSet.whitespacesAndNewlines.contains) }).joined(separator: " ")
    }
    private static func trimmed(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A name and the names of the groups it is in can't be used twice.
    private func isTaken(_ name: String, _ names: [String]) -> Bool {
        names.contains { $0 == name || $0.hasPrefix(name + ".") || name.hasPrefix($0 + ".") }
    }

    private func freeName(_ wanted: String) -> String {
        var base = Self.collapsed(wanted.replacingOccurrences(of: ".", with: " "))
        if base.isEmpty { base = "field" }
        let names = fields().map(\.name)
        var name = base, i = 2
        while isTaken(name, names) { name = "\(base) \(i)"; i += 1 }
        return name
    }

    // MARK: - Adding

    /// The new box.
    func add(_ f: NewFormField, _ geometry: PageGeometry) throws -> Int {
        guard file.pages.indices.contains(f.page), f.type != .list else { throw FormBuilderError.notFound }
        let page = file.pages[f.page]
        var group: Field?
        if f.type == .radio, let wanted = f.group {
            group = fields().first { $0.name == wanted }
            if let g = group, type(g.n) != .radio || g.isOneObject { throw FormBuilderError.nameTaken }
        }
        let options = f.type == .dropdown ? try Self.checked(f.options) : []
        let form = theForm()
        helvetica()
        var box: [(String, PDFNode)] = [
            ("/Type", .raw("/Annot")), ("/Subtype", .raw("/Widget")), ("/F", .raw("4")), ("/P", file.reference(page)), ("/Rect", Self.rectangle(f.rect, geometry)),
            ("/MK", .dict([("/BC", Self.numbers(Self.grey)), ("/R", .raw("\(geometry.rotation)"))])), ("/BS", Self.border(0.75)),
        ]
        let made: Int
        if f.type == .radio {
            let label = group.flatMap { file.resolve(node($0.n)["/TU"])?.string } ?? (f.group == nil ? Self.trimmed(f.label) : "")
            if !label.isEmpty { box.append(("/TU", Self.string(label))) }
            let parent: Int
            if let group { parent = group.n } else {
                var entries: [(String, PDFNode)] = [("/FT", .raw("/Btn")), ("/Ff", .raw("\(Flag.radio)")), ("/T", Self.string(freeName(f.name))), ("/Kids", .array([]))]
                if !label.isEmpty { entries.append(("/TU", Self.string(label))) }
                parent = append(.dict(entries), to: form, "/Fields")
            }
            var values = group.map(radioValues) ?? []
            let wanted = Self.trimmed(f.value ?? ""), base = wanted.isEmpty ? "Option \(values.count + 1)" : wanted
            var value = base, i = 2
            while values.contains(value) { value = "\(base) \(i)"; i += 1 }
            values.append(value)
            box.append(("/Parent", file.reference(parent)))
            made = append(.dict(box), to: parent, "/Kids")
            drawButton(made, isRadio: true, state: "\(values.count - 1)", isOn: false)
            write(radio: Field(n: parent, name: "", boxes: references(node(parent)["/Kids"])), values)
        } else {
            box.append(("/T", Self.string(freeName(f.name))))
            if !Self.trimmed(f.label).isEmpty { box.append(("/TU", Self.string(Self.trimmed(f.label)))) }
            switch f.type {
            case .text: box += [("/FT", .raw("/Tx")), ("/DA", Self.ascii("/Helv 0 Tf 0 g"))]
            case .dropdown:
                box += [("/FT", .raw("/Ch")), ("/Ff", .raw("\(Flag.combo)")), ("/DA", Self.ascii("/Helv 0 Tf 0 g")), ("/Opt", .array(options.map(Self.string)))]
            case .checkbox: box.append(("/FT", .raw("/Btn")))
            default: box.append(("/FT", .raw("/Sig")))
            }
            made = append(.dict(box), to: form, "/Fields")
            if f.type == .checkbox { drawButton(made, isRadio: false, state: "Yes", isOn: false) } else { redraw(Field(n: made, name: "", boxes: [made])) }
        }
        setItems(page, "/Annots", items(node(page)["/Annots"]) + [file.reference(made)])
        return made
    }

    private func append(_ new: PDFNode, to owner: Int, _ key: String) -> Int {
        let ref = file.add(new)
        setItems(owner, key, items(node(owner)[key]) + [ref])
        return ref.reference!
    }

    /// Changes an array where it is kept: in its owner, or in an object of its own.
    private func setItems(_ owner: Int, _ key: String, _ items: [PDFNode]) {
        if let n = node(owner)[key]?.reference, file.object(n)?.node.items != nil { file.set(n, .array(items)) } else { edit(owner) { $0.set(key, .array(items)) } }
    }

    /// Helvetica, listed in the form under the name every reader knows it by, so that others can fill the field too.
    @discardableResult
    private func helvetica() -> PDFNode {
        let form = theForm()
        var d = node(form), dr = file.resolve(d["/DR"]) ?? .dict([]), fonts = file.resolve(dr["/Font"]) ?? .dict([])
        if d["/DA"] == nil { edit(form) { $0.set("/DA", Self.ascii("/Helv 0 Tf 0 g")) }; d = node(form) }
        if let font = helv { return font }
        let font = file.add(.dict([("/Type", .raw("/Font")), ("/Subtype", .raw("/Type1")), ("/BaseFont", .raw("/Helvetica")), ("/Encoding", .raw("/WinAnsiEncoding"))]))
        helv = font
        guard fonts.entry(named: "Helv") == nil else { return font }
        fonts.set("/Helv", font)
        dr.set("/Font", fonts)
        d.set("/DR", dr)
        file.set(form, d)
        return font
    }
    private var helv: PDFNode?

    // MARK: - Options and radio values

    private struct Option { let value: String, label: String }

    private func options(_ n: Int) -> [Option] {
        items(inherited(n, "/Opt")).compactMap { o in
            let o = file.resolve(o)
            if let pair = o?.items { return pair.count > 1 ? Option(value: file.resolve(pair[0])?.string ?? "", label: file.resolve(pair[1])?.string ?? "") : nil }
            return o?.string.map { Option(value: $0, label: $0) }
        }
    }

    private static func checked(_ labels: [String]) throws -> [String] {
        var seen = Set<String>()
        let wanted = labels.map(trimmed).filter { !$0.isEmpty && seen.insert($0).inserted }
        if wanted.isEmpty { throw FormBuilderError.noOptions }
        return wanted
    }

    private func chosen(_ n: Int) -> [String] {
        let v = inherited(n, "/V")
        return v?.items.map { $0.compactMap { file.resolve($0)?.string } } ?? v?.string.map { [$0] } ?? []
    }

    /// Options keep their stored value while their text stays the same.
    private func write(options labels: [String], _ n: Int) throws {
        let wanted = try Self.checked(labels)
        let old = Dictionary(options(n).map { ($0.label, $0.value) }, uniquingKeysWith: { $1 })
        let now = wanted.map { Option(value: old[$0] ?? $0, label: $0) }, gone = chosen(n).contains { c in !c.isEmpty && !now.contains { $0.value == c } }
        edit(n) { d in
            d.set("/Opt", .array(now.map { $0.value == $0.label ? Self.string($0.label) : .array([Self.string($0.value), Self.string($0.label)]) }))
            d.remove("/I")
            if gone { d.remove("/V") }
        }
    }

    /// The state that means on, as the file writes it.
    private func onState(_ box: Int) -> String? {
        let ap = file.resolve(node(box)["/AP"])
        for look in ["/N", "/D"] {
            guard let states = file.resolve(ap?[look]), states["/BBox"] == nil else { continue }
            if let on = states.entries.first(where: { $0.0 != "/Off" })?.0 { return on }
        }
        return nil
    }

    /// The value of each button of a group, in the order of its boxes.
    private func radioValues(_ f: Field) -> [String] {
        let listed = file.resolve(inherited(f.n, "/Opt"))?.items
        return f.boxes.enumerated().map { i, b in
            if let listed, i < listed.count {
                let o = file.resolve(listed[i])
                if let s = o?.string ?? o?.items?.first.flatMap({ file.resolve($0)?.string }) { return s }
            }
            return onState(b).map(Self.text(ofName:)) ?? ""
        }
    }

    /// Buttons are named after their value, which every reader understands. Names in other scripts are not reliable, so
    /// then the buttons are numbered and the values listed next to them.
    private func write(radio f: Field, _ values: [String]) {
        let plain = values.allSatisfy { v in
            let u = Array(v.unicodeScalars)
            return !u.isEmpty && v != "Off" && u.allSatisfy { (0x20...0x7E).contains($0.value) } && u.first! != " " && u.last! != " "
        }
        let was = inherited(f.n, "/V")?.name
        var now: String?
        for (i, b) in f.boxes.enumerated() {
            let old = onState(b), name = Self.name(plain ? values[i] : "\(i)")
            let on = old != nil && PDFNode.decodedName(old!) == was
            if on { now = name }
            var ap = file.resolve(node(b)["/AP"]) ?? .dict([])
            for key in ["/N", "/D", "/R"] {
                guard let states = file.resolve(ap[key]), states["/BBox"] == nil, let old, states[old] != nil else { continue }
                ap.set(key, .dict(states.entries.map { ($0.0 == old ? name : $0.0, $0.1) }))
            }
            edit(b) { $0.set("/AP", ap); $0.set("/AS", .raw(on ? name : "/Off")) }
        }
        edit(f.n) { d in
            if let now { d.set("/V", .raw(now)) } else { d.remove("/V") }
            if plain { d.remove("/Opt") } else { d.set("/Opt", .array(values.map(Self.string))) }
        }
    }

    // MARK: - Changing

    func change(_ box: Int, _ c: FormFieldChange, _ geometry: PageGeometry?) throws {
        let (f, index) = try find(box)
        guard let type = type(f.n) else { throw FormBuilderError.notFound }
        if type == .signature, file.resolve(node(f.n)["/V"]) != nil { throw FormBuilderError.signed }
        var again = false
        if let r = c.rect, let geometry {
            let was = rect(box)?.size ?? .zero
            edit(box) { $0.set("/Rect", Self.rectangle(r, geometry)) }
            let now = rect(box)?.size ?? .zero
            if abs(was.width - now.width) > 0.02 || abs(was.height - now.height) > 0.02 { again = true }
        }
        if let label = c.label.map(Self.trimmed) {
            for n in Set([f.n] + f.boxes) { edit(n) { if label.isEmpty { $0.remove("/TU") } else { $0.set("/TU", Self.string(label)) } } }
        }
        if let v = c.isRequired { setFlag(f.n, Flag.required, v) }
        if let v = c.isReadOnly { setFlag(f.n, Flag.readOnly, v) }
        if let v = c.hasBorder {
            var mk = file.resolve(node(box)["/MK"]) ?? .dict([])
            if v { mk.set("/BC", Self.numbers(Self.grey)) } else { mk.remove("/BC") }
            edit(box) { $0.set("/MK", mk); $0.set("/BS", Self.border(v ? 0.75 : 0)); $0.remove("/Border") }
            again = true
        }
        if type == .text {
            if let v = c.isMultiline { setFlag(f.n, Flag.multiline, v); again = true }
            if let v = c.maxLength {
                if v > 0 { edit(f.n) { $0.set("/MaxLen", .raw("\(v)")) } } else {
                    edit(f.n) { $0.remove("/MaxLen") }
                    setFlag(f.n, Flag.comb, false) // one box per character needs a limit
                }
                again = true
            }
        }
        if type == .dropdown || type == .list, let options = c.options { try write(options: options, f.n); again = true }
        if type == .text, let rules = c.rules { try set(rules, f) }
        if let size = c.fontSize, type != .signature {
            let now = appearance(box, f.n), wanted = "\(Self.number(max(0, size))) Tf"
            helvetica()
            let da = now.range(of: #"[\d.]+\s+Tf"#, options: .regularExpression).map { now.replacingCharacters(in: $0, with: wanted) } ?? "/Helv \(wanted) \(now)"
            edit(f.n) { $0.set("/DA", Self.ascii(da)) }
            if box != f.n { edit(box) { $0.remove("/DA") } }
            again = true
        }
        if type == .radio, let value = c.value.map(Self.trimmed) {
            var values = radioValues(f)
            if value.isEmpty { throw FormBuilderError.emptyValue }
            if values.enumerated().contains(where: { $0.offset != index && $0.element == value }) { throw FormBuilderError.valueTaken }
            values[index] = value
            write(radio: f, values)
        }
        // checkboxes and radio buttons grow with their box
        let grows = type == .checkbox || type == .radio
        if again, !grows || c.hasBorder != nil { redraw(f) }
        if let name = c.name { try rename(f, name) }
    }

    private func rename(_ f: Field, _ wanted: String) throws {
        let parts = wanted.components(separatedBy: ".").map(Self.trimmed), name = parts.joined(separator: ".")
        if parts.contains("") { throw FormBuilderError.emptyName }
        if name == f.name { return }
        var names = fields().map(\.name)
        if let i = names.firstIndex(of: f.name) { names.remove(at: i) }
        if isTaken(name, names) { throw FormBuilderError.nameTaken }
        place(f.n, parts)
        follow(f.name, name)
    }

    /// Puts a field in the groups its new name says.
    private func place(_ n: Int, _ parts: [String]) {
        var now: [String] = [], up = node(n)["/Parent"]?.reference
        for _ in 0..<64 {
            guard let i = up else { break }
            if let t = file.resolve(node(i)["/T"])?.string { now.insert(t, at: 0) }
            up = node(i)["/Parent"]?.reference
        }
        let group = Array(parts.dropLast())
        if group != now {
            // what the old group said about the field goes with it
            for key in Self.inherited where node(n)[key] == nil {
                if let v = inherited(n, key) { edit(n) { $0.set(key, v) } }
            }
            detach(n)
            var owner = theForm(), key = "/Fields", parent: Int?
            for part in group {
                let known = references(node(owner)[key]).first { file.resolve(node($0)["/T"])?.string == part && file.resolve(node($0)["/Kids"]) != nil }
                let next = known ?? append(.dict([("/T", Self.string(part)), ("/Kids", .array([]))] + (parent.map { [("/Parent", file.reference($0))] } ?? [])), to: owner, key)
                owner = next; key = "/Kids"; parent = next
            }
            setItems(owner, key, items(node(owner)[key]) + [file.reference(n)])
            edit(n) { if let parent { $0.set("/Parent", file.reference(parent)) } else { $0.remove("/Parent") } }
        }
        edit(n) { $0.set("/T", Self.string(parts.last!)) }
    }

    /// Takes a field out of the form, and the groups that it leaves empty.
    private func detach(_ n: Int) {
        let without = { (list: PDFNode?) in self.items(list).filter { $0.reference != n } }
        if let parent = node(n)["/Parent"]?.reference {
            let left = without(node(parent)["/Kids"])
            setItems(parent, "/Kids", left)
            if left.isEmpty { detach(parent) }
        } else if let form { setItems(form, "/Fields", without(node(form)["/Fields"])) }
    }

    // MARK: - Copying and removing

    /// A copy with the same settings and a name of its own; a radio button's copy joins the same group.
    func copy(_ box: Int, page: Int, rect: Box, _ geometry: PageGeometry) throws -> Int {
        let (f, index) = try find(box)
        guard let type = type(f.n) else { throw FormBuilderError.notFound }
        let withoutNumber = { (s: String) in s.replacingOccurrences(of: #" \d+$"#, with: "", options: .regularExpression) }
        let bits = flags(f.n)
        let made = try add(NewFormField(
            page: page, rect: rect, type: type == .list ? .dropdown : type, name: withoutNumber(f.name.components(separatedBy: ".").last ?? ""),
            label: file.resolve(node(f.n)["/TU"])?.string ?? "", value: type == .radio ? withoutNumber(radioValues(f)[index]) : nil, group: type == .radio ? f.name : nil,
            options: options(f.n).map(\.label)), geometry)
        var c = FormFieldChange(hasBorder: file.resolve(file.resolve(node(box)["/MK"])?["/BC"]) != nil)
        if type != .radio { c.isRequired = bits & Flag.required != 0; c.isReadOnly = bits & Flag.readOnly != 0 }
        if type == .text { c.isMultiline = bits & Flag.multiline != 0; c.maxLength = inherited(f.n, "/MaxLen")?.int ?? 0 }
        if [.text, .dropdown, .list].contains(type) { c.fontSize = Self.size(appearance(box, f.n)) }
        try change(made, c, nil)
        let own = type == .text ? scripts(f) : [:]
        if !own.isEmpty {
            write(own, over: [:], try find(made).field)
            writeOrder()
        }
        return made
    }

    func remove(_ box: Int) throws {
        let (f, index) = try find(box)
        if type(f.n) == .signature, file.resolve(node(f.n)["/V"]) != nil { throw FormBuilderError.signed }
        for page in file.pages {
            let all = items(node(page)["/Annots"]), left = all.filter { $0.reference != box }
            if left.count < all.count { setItems(page, "/Annots", left) }
        }
        if !f.isOneObject, f.boxes.count > 1 {
            var values = type(f.n) == .radio ? radioValues(f) : []
            setItems(f.n, "/Kids", items(node(f.n)["/Kids"]).filter { $0.reference != box })
            guard !values.isEmpty else { return }
            values.remove(at: index)
            write(radio: Field(n: f.n, name: f.name, boxes: f.boxes.filter { $0 != box }), values)
        } else {
            detach(f.n)
            if let form, let order = file.resolve(node(form)["/CO"])?.items { setItems(form, "/CO", order.filter { $0.reference != f.n }) }
            follow(f.name, nil)
        }
    }

    // MARK: - Rules

    private static let scriptKeys = ["K", "F", "V", "C"]
    /// What happens when the pointer enters a box or it is chosen. Not a rule, but not to be lost either.
    private static let pointerKeys = ["E", "X", "D", "U", "Fo", "Bl"]

    /// Kept on the field or, in some files, on its box.
    private func scripts(_ f: Field, _ keys: [String] = FormEditor.scriptKeys) -> RuleScripts {
        var out: RuleScripts = [:]
        for n in [f.n] + f.boxes.filter({ $0 != f.n }) {
            guard let aa = file.resolve(node(n)["/AA"]) else { continue }
            for key in keys where out[key] == nil {
                guard let js = file.resolve(aa["/" + key])?["/JS"] else { continue }
                let code = js.reference.flatMap { file.content($0) }.map { PDFNode.string($0).string } ?? file.resolve(js)?.string
                if let code, !code.isEmpty { out[key] = code }
            }
        }
        return out
    }

    private func set(_ rules: FormRules, _ f: Field) throws {
        if let low = rules.minimum, let high = rules.maximum, low > high { throw FormBuilderError.limits }
        let old = scripts(f)
        if let calculation = rules.calculation {
            var all = calculated().map { (name: $0.field.name, fields: $0.calculation.fields) }
            if let i = all.firstIndex(where: { $0.name == f.name }) { all[i].fields = calculation.fields } else { all.append((f.name, calculation.fields)) }
            // one that was there before is not this change's fault
            if RuledForm.order(all).loops.contains(f.name) { throw FormBuilderError.calculationLoop }
        }
        write(rules.scripts(replacing: old), over: old, f)
        writeOrder()
    }

    private func write(_ next: RuleScripts, over old: RuleScripts, _ f: Field) {
        let all = [f.n] + f.boxes.filter { $0 != f.n }
        // the scripts can be in an object of their own
        func edit(_ n: Int, _ change: (inout PDFNode) -> Void) {
            if let aa = node(n)["/AA"]?.reference, file.object(aa) != nil { self.edit(aa, change); return }
            var aa = file.resolve(node(n)["/AA"]) ?? .dict([])
            change(&aa)
            self.edit(n) { $0.set("/AA", aa) }
        }
        for key in Self.scriptKeys + Self.pointerKeys where old[key] != next[key] {
            for n in all where file.resolve(node(n)["/AA"]) != nil { edit(n) { $0.remove("/" + key) } }
            if let code = next[key] { edit(f.n) { $0.set("/" + key, .dict([("/S", .raw("/JavaScript")), ("/JS", Self.string(code))])) } }
        }
        for n in all { if let aa = file.resolve(node(n)["/AA"]), aa.entries.isEmpty { self.edit(n) { $0.remove("/AA") } } }
    }

    private func calculated() -> [(field: Field, scripts: RuleScripts, rules: FormRules, calculation: FormRules.Calculation)] {
        fields().compactMap { f in
            guard type(f.n) == .text else { return nil }
            let own = scripts(f)
            guard own["C"] != nil, let rules = FormRules.read(own).rules, let calculation = rules.calculation else { return nil }
            return (f, own, rules, calculation)
        }
    }

    /// The order in which readers calculate: each field after the ones it needs. Fields with scripts of their own keep their place.
    private func writeOrder() {
        guard let form else { return }
        let all = fields(), numbers = Dictionary(all.map { ($0.name, $0.n) }, uniquingKeysWith: { a, _ in a })
        let (order, loops) = RuledForm.order(calculated().map { ($0.field.name, $0.calculation.fields) })
        let ours = (order + loops).compactMap { numbers[$0] }
        let known = Set(all.map(\.n)), scripted = Set(all.filter { scripts($0)["C"] != nil }.map(\.n))
        let kept = references(node(form)["/CO"]).filter { scripted.contains($0) || !known.contains($0) }
        var next = ours.makeIterator()
        let sorted = (kept + ours.filter { !kept.contains($0) }).map { ours.contains($0) ? next.next()! : $0 }
        if sorted.isEmpty { edit(form) { $0.remove("/CO") } } else { setItems(form, "/CO", sorted.map(file.reference)) }
    }

    /// Calculations name the fields they use: they follow a new name, and forget a field that is gone.
    private func follow(_ was: String, _ now: String?) {
        let names = fields().map(\.name)
        for c in calculated() where c.calculation.fields.contains(where: { $0 == was || was.hasPrefix($0 + ".") }) {
            var seen = Set<String>()
            let new = c.calculation.fields.flatMap { f -> [String] in
                if f == was { return now.map { [$0] } ?? [] }
                // a group that the field has left still counts while something is in it
                if !was.hasPrefix(f + ".") || now?.hasPrefix(f + ".") == true { return [f] }
                return (names.contains { $0.hasPrefix(f + ".") } ? [f] : []) + (now.map { [$0] } ?? [])
            }.filter { seen.insert($0).inserted }
            var rules = c.rules
            rules.calculation = new.isEmpty ? nil : .init(c.calculation.operation, of: new)
            write(rules.scripts(replacing: c.scripts), over: c.scripts, c.field)
        }
        writeOrder()
    }

    // MARK: - Drawing

    private func rect(_ box: Int) -> CGRect? {
        let v = items(node(box)["/Rect"]).compactMap { file.resolve($0)?.number }
        return v.count == 4 ? CGRect(x: min(v[0], v[2]), y: min(v[1], v[3]), width: abs(v[0] - v[2]), height: abs(v[1] - v[3])) : nil
    }

    private func borderWidth(_ d: PDFNode) -> Double {
        if let bs = file.resolve(d["/BS"]) { return file.resolve(bs["/W"])?.number ?? 1 }
        let old = items(d["/Border"])
        return old.count > 2 ? file.resolve(old[2])?.number ?? 1 : 1
    }

    private func appearance(_ box: Int, _ field: Int) -> String {
        for v in [file.resolve(node(box)["/DA"]), inherited(field, "/DA"), form.flatMap { file.resolve(node($0)["/DA"]) }] {
            if let s = v?.string, !s.isEmpty { return s }
        }
        return "/Helv 0 Tf 0 g"
    }

    private static func size(_ da: String) -> Double {
        guard let r = da.range(of: #"[\d.]+\s+Tf"#, options: .regularExpression) else { return 0 }
        return Double(da[r].prefix { $0.isNumber || $0 == "." }) ?? 0
    }

    private struct Frame { let w: Double, h: Double, line: Double, outline: String, fill: String, turn: Int }

    private func frame(_ box: Int) -> Frame {
        let r = rect(box) ?? .zero, d = node(box), mk = file.resolve(d["/MK"])
        func color(_ key: String, _ ops: [String]) -> String {
            let c = items(mk?[key]).compactMap { file.resolve($0)?.number }
            guard let op = [1: 0, 3: 1, 4: 2][c.count] else { return "" }
            return c.map(Self.number).joined(separator: " ") + " " + ops[op]
        }
        let line = borderWidth(d), turn = ((file.resolve(mk?["/R"])?.int ?? 0) % 360 + 360) % 360
        let sideways = turn % 180 != 0
        return Frame(w: sideways ? r.height : r.width, h: sideways ? r.width : r.height, line: line, outline: line > 0 ? color("/BC", ["G", "RG", "K"]) : "",
                     fill: color("/BG", ["g", "rg", "k"]), turn: turn)
    }

    /// `content` is for an upright box; the stream turns with the page.
    private func look(_ f: Frame, _ content: String, font: PDFNode? = nil) -> PDFNode {
        let sideways = f.turn % 180 != 0, (w, h) = sideways ? (f.h, f.w) : (f.w, f.h)
        let n = Self.number
        let turn = [90: "0 1 -1 0 \(n(w)) 0 cm ", 180: "-1 0 0 -1 \(n(w)) \(n(h)) cm ", 270: "0 -1 1 0 0 \(n(h)) cm "][f.turn] ?? ""
        let bytes = (turn + content).unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }
        return file.add(.dict([
            ("/Type", .raw("/XObject")), ("/Subtype", .raw("/Form")), ("/BBox", Self.numbers([0, 0, w, h])),
            ("/Resources", .dict(font.map { [("/Font", .dict([("/Helv", $0)]))] } ?? [])),
        ]), stream: bytes)
    }

    private func rectangle(_ f: Frame) -> String {
        guard !f.outline.isEmpty || !f.fill.isEmpty else { return "" }
        let n = Self.number, i = f.line / 2
        let paint = f.outline.isEmpty ? "f" : f.fill.isEmpty ? "S" : "B"
        return "q \(f.fill) \(f.outline) \(n(f.line)) w \(n(i)) \(n(i)) \(n(max(0, f.w - f.line))) \(n(max(0, f.h - f.line))) re \(paint) Q "
    }

    private func drawButton(_ box: Int, isRadio: Bool, state: String, isOn: Bool) {
        let f = frame(box), n = Self.number, x = f.w / 2, y = f.h / 2, r = max(0, min(f.w, f.h) / 2 - f.line / 2)
        func circle(_ r: Double) -> String {
            let k = r * 0.5523
            return "\(n(x - r)) \(n(y)) m \(n(x - r)) \(n(y + k)) \(n(x - k)) \(n(y + r)) \(n(x)) \(n(y + r)) c \(n(x + k)) \(n(y + r)) \(n(x + r)) \(n(y + k)) \(n(x + r)) \(n(y)) c "
                + "\(n(x + r)) \(n(y - k)) \(n(x + k)) \(n(y - r)) \(n(x)) \(n(y - r)) c \(n(x - k)) \(n(y - r)) \(n(x - r)) \(n(y - k)) \(n(x - r)) \(n(y)) c h "
        }
        var off = rectangle(f), on: String
        if isRadio {
            let paint = f.outline.isEmpty ? f.fill.isEmpty ? nil : "f" : f.fill.isEmpty ? "S" : "B"
            off = paint.map { "q \(f.fill) \(f.outline) \(n(f.line)) w \(circle(r))\($0) Q " } ?? ""
            on = off + "q 0 g \(circle(r * 0.45))f Q"
        } else {
            on = off + "q 0 G 1.5 w \(n(x - 0.675 * r)) \(n(y - 0.076 * r)) m \(n(x - 0.25 * r)) \(n(y - 0.49 * r)) l \(n(x + 0.69 * r)) \(n(y + 0.475 * r)) l S Q"
        }
        let states = PDFNode.dict([(Self.name(state), look(f, on)), ("/Off", look(f, off))])
        edit(box) { $0.set("/AP", .dict([("/N", states), ("/D", states)])); $0.set("/AS", .raw(isOn ? Self.name(state) : "/Off")) }
    }

    /// Draws every box of a field again.
    private func redraw(_ f: Field) {
        guard let type = type(f.n) else { return }
        for b in f.boxes {
            switch type {
            case .signature:
                // an empty signature field has no look of its own; the outline shows where to sign
                let drawn = look(frame(b), rectangle(frame(b)))
                edit(b) { $0.set("/AP", .dict([("/N", drawn)])) }
            case .checkbox, .radio:
                let on = onState(b).map(PDFNode.decodedName) ?? "Yes"
                drawButton(b, isRadio: type == .radio, state: on, isOn: file.resolve(node(b)["/AS"])?.name == on)
            case .text, .dropdown, .list:
                guard let content = text(f, b, type) else {
                    // a value the built-in font can't draw: readers draw it themselves
                    edit(theForm()) { $0.set("/NeedAppearances", .raw("true")) }
                    continue
                }
                let drawn = look(frame(b), rectangle(frame(b)) + content, font: helvetica())
                edit(b) { $0.set("/AP", .dict([("/N", drawn)])) }
            }
        }
    }

    private func text(_ f: Field, _ box: Int, _ type: FormFieldType) -> String? {
        let frame = frame(box), bits = flags(f.n), da = appearance(box, f.n), n = Self.number
        var value = chosen(f.n).joined(separator: "\n")
        let all = type == .text ? [] : options(f.n)
        if type == .dropdown { value = all.first { $0.value == value }?.label ?? value }
        var lines = type == .list ? all.map(\.label) : value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").components(separatedBy: "\n")
        let multiline = type == .list || type == .text && bits & Flag.multiline != 0
        if !multiline { lines = [lines.joined(separator: " ")] }
        if type == .text, bits & Flag.password != 0 { lines = [String(repeating: "*", count: value.count)] }
        guard lines.allSatisfy(StandardFonts.covers) else { return nil }
        guard lines.contains(where: { !$0.isEmpty }) else { return "" }
        let pad = (frame.outline.isEmpty ? 0 : frame.line) + 1, w = max(0, frame.w - 2 * pad - 2), h = max(0, frame.h - 2 * pad)
        let width = { (s: String) in StandardFonts.width(s, in: "Helvetica") }
        let wrapped = { (size: Double) -> [String] in
            guard multiline, type == .text else { return lines }
            return lines.flatMap { line -> [String] in
                var out: [String] = [], now = ""
                for word in line.components(separatedBy: " ") {
                    let next = now.isEmpty ? word : now + " " + word
                    if !now.isEmpty, width(next) * size > w { out.append(now); now = word } else { now = next }
                }
                return out + [now]
            }
        }
        var size = Self.size(da)
        if size == 0 {
            size = multiline ? 12 : h / 1.15
            while size > 4, multiline ? type == .text && Double(wrapped(size).count) * size * 1.15 > h : width(lines[0]) * size > w { size -= 0.5 }
        }
        size = max(size, 1)
        let tf = "/Helv \(n(size)) Tf"
        let start = da.range(of: #"/\S*\s+[\d.]+\s+Tf"#, options: .regularExpression).map { da.replacingCharacters(in: $0, with: tf) } ?? "\(tf) \(da)"
        let shown = wrapped(size), q = inherited(f.n, "/Q")?.int ?? 0
        var out = "/Tx BMC q \(n(pad)) \(n(pad)) \(n(max(0, frame.w - 2 * pad))) \(n(h)) re W n "
        if type == .list {
            let on = Set(chosen(f.n))
            for (i, o) in all.enumerated() where on.contains(o.value) {
                out += "0.6 0.757 0.855 rg \(n(pad)) \(n(frame.h - pad - Double(i + 1) * size * 1.15)) \(n(frame.w - 2 * pad)) \(n(size * 1.15)) re f "
            }
        }
        out += "BT \(start) "
        var y = multiline ? frame.h - pad - size * 0.93 : (frame.h - size * 0.718) / 2, x0 = 0.0, y0 = 0.0
        func show(_ s: String, _ x: Double) {
            let codes = s.unicodeScalars.map { StandardFonts.glyphs[$0.value]!.code }
            out += "\(n(x - x0)) \(n(y - y0)) Td <" + codes.map { String(format: "%02x", $0) }.joined() + "> Tj "
            x0 = x; y0 = y
        }
        if type == .text, !multiline, bits & Flag.comb != 0, let cells = inherited(f.n, "/MaxLen")?.int, cells > 0 {
            let cell = frame.w / Double(cells)
            for (i, c) in lines[0].enumerated() where i < cells { show(String(c), (Double(i) + 0.5) * cell - width(String(c)) * size / 2) }
        } else {
            for line in shown {
                let space = w - width(line) * size
                show(line, pad + 1 + (q == 1 ? space / 2 : q == 2 ? space : 0))
                y -= size * 1.15
            }
        }
        return out + "ET Q EMC"
    }

    // MARK: - Writing values

    private static func number(_ v: Double) -> String {
        let r = (v * 10000).rounded() / 10000
        return r == r.rounded() && abs(r) < 1e15 ? "\(Int(r))" : "\(r)"
    }
    private static func numbers(_ v: [Double]) -> PDFNode { .array(v.map { .raw(number($0)) }) }
    private static func border(_ w: Double) -> PDFNode { .dict([("/W", .raw(number(w))), ("/S", .raw("/S"))]) }
    private static func ascii(_ s: String) -> PDFNode { .string(s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }) }
    private static func string(_ s: String) -> PDFNode { .string([0xFE, 0xFF] + s.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 255)] }) }

    private static func rectangle(_ b: Box, _ g: PageGeometry) -> PDFNode {
        let r = g.toPDF(Box(x: b.x, y: b.y, w: max(FormDrawing.minimum, b.w), h: max(FormDrawing.minimum, b.h)))
        return .array([r.minX, r.minY, r.maxX, r.maxY].map { .raw(number((Double($0) * 100).rounded() / 100)) })
    }

    private static func name(_ s: String) -> String {
        "/" + s.utf8.map { PDFParser.isRegular($0) && (0x21...0x7E).contains($0) && $0 != 0x23 ? String(Unicode.Scalar($0)) : String(format: "#%02X", $0) }.joined()
    }
    /// Names are UTF-8, or else one byte for each character.
    private static func text(ofName raw: String) -> String {
        let s = PDFNode.decodedName(raw)
        return String(bytes: s.unicodeScalars.map { UInt8(truncatingIfNeeded: $0.value) }, encoding: .utf8) ?? s
    }
}
