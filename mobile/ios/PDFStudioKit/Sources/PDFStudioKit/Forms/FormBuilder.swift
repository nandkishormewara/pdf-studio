import Combine
import Foundation

/// The state of the Build a form tool: the fields of the document, which one is selected, and what drawing adds.
/// Changes run one after the other, each on what the one before it left.
@MainActor
public final class FormBuilder: ObservableObject {
    /// What drawing on the page adds; nil adds nothing.
    @Published public var kind: FormFieldType? = .text
    @Published public private(set) var fields: [FormFieldBox] = []
    /// The fields have been read; until then a touch could miss one.
    private(set) var isReady = false
    @Published public var selectedID: Int?
    /// Why the last change could not be made.
    @Published public var problem: String?
    /// Asked before the first change of a signed document, whose signature it makes invalid. Call the closure to go on.
    public var confirmSigned: ((_ goOn: @escaping () -> Void) -> Void)?

    private weak var document: StudioDocument?
    private var loaded: TextEditor.Key?
    private var last: Task<Void, Never>?

    public init() {}

    public var selected: FormFieldBox? { fields.first { $0.id == selectedID } }

    /// Shows the fields of a document, and reads them again when it has changed.
    func follow(_ doc: StudioDocument) {
        if document !== doc { document = doc; loaded = nil; isReady = false; fields = []; selectedID = nil }
        guard loaded != doc.contentKey else { return }
        loaded = doc.contentKey
        Task { await load() }
    }

    private func load() async {
        guard let doc = document else { return }
        let key = doc.contentKey, found = await doc.formFields()
        guard doc === document, key == doc.contentKey else { return }
        loaded = key
        isReady = true
        // a field that jumped back while its move is still waiting would be missed by the next touch
        let now = moves.reduce(into: found) { all, m in if let i = all.firstIndex(where: { $0.id == m.id }) { all[i].rect = m.rect } }
        if now != fields { fields = now }
        if let id = selectedID, !found.contains(where: { $0.id == id }) { selectedID = nil }
    }

    /// Where fields were moved to by changes that are still waiting.
    private var moves: [(token: UUID, id: FormFieldBox.ID, rect: Box)] = []

    /// Runs `action` now, or once it is agreed that the signature becomes invalid.
    func whenAgreed(_ action: @escaping () -> Void) {
        if let document, document.keepsSignatures, let confirmSigned { confirmSigned(action) } else { action() }
    }

    /// Makes a change after the ones that are still running. `change` gives the box to select; a `move` leaves the selection as it is by then.
    private func queue(move: UUID? = nil, _ change: @escaping (StudioDocument) async throws -> FormFieldBox?) -> Task<Void, Error> {
        let before = last, doc = document
        let task = Task { [weak self] in
            await before?.value
            guard let self else { return }
            guard let doc, doc === self.document else { self.moves.removeAll { $0.token == move }; return }
            do {
                let made = try await change(doc)
                self.moves.removeAll { $0.token == move }
                await self.load()
                if move == nil { self.selectedID = made?.id }
            } catch {
                self.moves.removeAll { $0.token == move }
                await self.load()
                throw error
            }
        }
        last = Task { _ = await task.result }
        return task
    }

    private func start(move: UUID? = nil, _ change: @escaping (StudioDocument) async throws -> FormFieldBox?) {
        problem = nil
        let task = queue(move: move, change)
        Task { do { try await task.value } catch { problem = error.localizedDescription } }
    }

    private static let names: [FormFieldType: String] = [.text: "Text", .checkbox: "Checkbox", .radio: "Choice", .dropdown: "Dropdown", .signature: "Signature"]

    /// Adds a field of `kind`, named after the words next to it. A radio button joins the group of the selected one.
    public func add(page: Int, rect: Box) {
        guard let kind else { return }
        whenAgreed { [self] in
            let group = selected.flatMap { $0.type == .radio ? $0.name : nil }
            start { doc in
                let label = doc.label(near: rect, page: page, type: kind), name = Self.names[kind] ?? "Field"
                let options = [1, 2].map { tr("Option {n}", ["n": $0]) }
                return try await doc.addField(kind == .radio
                    ? NewFormField(page: page, rect: rect, type: kind, name: name, value: label.isEmpty ? nil : label, group: group)
                    : NewFormField(page: page, rect: rect, type: kind, name: label.isEmpty ? name : label, label: label, options: options))
            }
        }
    }

    public func place(_ field: FormFieldBox, at rect: Box) {
        whenAgreed { [self] in
            // there at once, not only when the new version of the file is ready
            if let i = fields.firstIndex(where: { $0.id == field.id }) { fields[i].rect = rect }
            let token = UUID()
            moves.append((token, field.id, rect))
            start(move: token) { try await $0.changeField(field, FormFieldChange(rect: rect)) }
        }
    }

    public func duplicate(_ field: FormFieldBox) {
        whenAgreed { [self] in
            start { try await $0.copyField(field, to: FormDrawing.placeForCopy(field.rect, page: $0.geometry(page: field.page).size)) }
        }
    }

    public func remove(_ field: FormFieldBox) {
        whenAgreed { [self] in start { try await $0.removeField(field); return nil } }
    }

    /// For the settings, which show the problem themselves.
    func save(_ field: FormFieldBox, _ change: FormFieldChange) async throws {
        try await queue { try await $0.changeField(field, change) }.value
    }
}

extension FormFieldType {
    /// What can be added, in the order of the buttons.
    static let new: [FormFieldType] = [.text, .checkbox, .radio, .dropdown, .signature]

    var title: String {
        switch self {
        case .text: tr("Text field"); case .checkbox: tr("Checkbox"); case .radio: tr("Radio button")
        case .dropdown: tr("Dropdown"); case .list: tr("List"); case .signature: tr("Signature field")
        }
    }

    var symbol: String {
        switch self {
        case .text: "character.cursor.ibeam"; case .checkbox: "checkmark.square"; case .radio: "largecircle.fill.circle"
        case .dropdown: "chevron.up.chevron.down"; case .list: "list.bullet"; case .signature: "signature"
        }
    }
}

/// What is typed and chosen in the settings of a field, apart from the views.
struct FormFieldDraft {
    let field: FormFieldBox
    var name: String, label: String, value: String, options: String
    var isRequired: Bool, isReadOnly: Bool, hasBorder: Bool, isMultiline: Bool
    /// empty: no limit
    var maxLength: String
    /// empty: fits the box
    var fontSize: String
    enum Entry: CaseIterable { case text, number, date }
    /// what can be entered
    private(set) var entry = Entry.text
    var decimals = 2, pattern = FormRules.datePatterns[0]
    private var usesComma = false
    /// empty: no limit
    var minimum = "", maximum = ""
    /// also without `sources`, which can't be saved yet
    private(set) var operation: FormRules.Operation?
    private(set) var sources: [String] = []

    init(_ f: FormFieldBox) {
        field = f
        name = f.name; label = f.label; value = f.value; options = f.options.joined(separator: "\n")
        isRequired = f.isRequired; isReadOnly = f.isReadOnly; hasBorder = f.hasBorder; isMultiline = f.isMultiline
        maxLength = f.maxLength.map(String.init) ?? ""
        fontSize = f.fontSize > 0 ? f.fontSize.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) : ""
        switch f.rules?.format {
        case .number(let places, let comma): entry = .number; decimals = places; usesComma = comma
        case .date(let p): entry = .date; pattern = p
        case nil: break
        }
        minimum = f.rules?.minimum.map(FormRules.plain) ?? ""
        maximum = f.rules?.maximum.map(FormRules.plain) ?? ""
        operation = f.rules?.calculation?.operation
        sources = f.rules?.calculation?.fields ?? []
    }

    /// A date or any text has no limits and isn't calculated.
    mutating func setEntry(_ new: Entry) {
        entry = new
        if new != .number { minimum = ""; maximum = ""; operation = nil; sources = [] }
    }

    mutating func setOperation(_ new: FormRules.Operation?) {
        operation = new
        if new == nil { sources = [] } else if entry != .number { entry = .number; decimals = 2; usesComma = false }
    }

    /// The fields that can be calculated with: the other text fields and dropdowns that don't hold dates, and those used already.
    func possibleSources(_ fields: [FormFieldBox]) -> [String] {
        var seen: Set<String> = [field.name]
        return fields.filter { f in
            if isSource(f.name) { return seen.insert(f.name).inserted }
            if case .date? = f.rules?.format { return false }
            return (f.type == .text || f.type == .dropdown) && seen.insert(f.name).inserted
        }.map(\.name)
    }

    /// Also by the name of its group.
    func isSource(_ name: String) -> Bool { sources.contains { $0 == name || name.hasPrefix($0 + ".") } }

    mutating func setSource(_ name: String, _ isOn: Bool, of all: [String]) { sources = all.filter { $0 == name ? isOn : isSource($0) } }

    /// "1,5" is 1.5 on many phones, and "1,250" stays 1250.
    private static func limit(_ s: String) -> Double? { FormRules.number(s) ?? FormRules.number(s, usesComma: true) }

    /// The limit that isn't a number, if any.
    var wrongLimit: String? { [minimum, maximum].first { !$0.allSatisfy(\.isWhitespace) && Self.limit($0) == nil } }

    private var rules: FormRules {
        let format: FormRules.Format? = switch entry {
        case .text: nil
        case .number: .number(decimals: decimals, usesComma: usesComma)
        case .date: .date(pattern: pattern)
        }
        return FormRules(format: format, minimum: Self.limit(minimum), maximum: Self.limit(maximum), calculation: sources.isEmpty ? nil : operation.map { .init($0, of: sources) })
    }

    private static func number(_ s: String) -> Double {
        let s = s.trimmingCharacters(in: .whitespaces)
        return (try? Double(s, format: .number)) ?? Double(s.replacingOccurrences(of: ",", with: ".")) ?? 0
    }

    /// Only what differs from the field.
    var change: FormFieldChange {
        let old = FormFieldDraft(field)
        var c = FormFieldChange()
        if name != old.name { c.name = name }
        if label != old.label { c.label = label }
        if field.type == .radio, value != old.value { c.value = value }
        if field.type == .dropdown || field.type == .list, options != old.options { c.options = options.components(separatedBy: .newlines) }
        if isRequired != old.isRequired { c.isRequired = isRequired }
        if isReadOnly != old.isReadOnly { c.isReadOnly = isReadOnly }
        if hasBorder != old.hasBorder { c.hasBorder = hasBorder }
        if isMultiline != old.isMultiline { c.isMultiline = isMultiline }
        if maxLength != old.maxLength { c.maxLength = Int(min(100_000, max(0, Self.number(maxLength)))) }
        if field.type == .text, rules != old.rules { c.rules = rules }
        if fontSize != old.fontSize { let s = Self.number(fontSize); c.fontSize = s > 0 ? min(72, max(4, s)) : 0 }
        return c
    }
}
