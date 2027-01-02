import Foundation
import PDFKit

/// Follows what is filled into a form that has rules: entries are written the field's own way once they are complete,
/// and calculated fields are kept up to date. PDFKit changes its fields without telling, so they are looked at in turn.
@MainActor final class FilledForm {
    /// What the file says about a box. nil `field`: nothing that matters here, such as a push button.
    final class Box {
        let field: RuledField?
        init(_ field: RuledField?) { self.field = field }
    }

    private let widgets: [String: [PDFAnnotation]]
    private var form: RuledForm
    private var seen: [String: String] = [:]
    /// entered, but not written the field's own way yet
    private var waiting: Set<String> = []

    /// nil when the form asks nothing of its entries. `start`: what the fields held when `boxes` were being read.
    init?(_ all: [(widget: PDFAnnotation, page: Int, box: Box?)], start: [ObjectIdentifier: String]? = nil) {
        var found: [String: [PDFAnnotation]] = [:], fields: [RuledField] = []
        for (w, page, box) in all {
            guard var f = box?.field else { continue }
            found[f.name, default: []].append(w)
            f.page = page
            fields.append(f)
        }
        guard fields.contains(where: { $0.rules != nil || $0.isRequired }) else { return nil }
        widgets = found
        seen = found.mapValues { Self.value($0, start) }
        for i in fields.indices { fields[i].value = seen[fields[i].name]! }
        form = RuledForm(fields)
    }

    var problems: [FormProblem] { form.problems }
    var totals: [PDFAnnotation] { form.fields.filter(\.isCalculated).flatMap { widgets[$0.name] ?? [] } }
    func boxes(of name: String) -> [PDFAnnotation] { widgets[name] ?? [] }

    func isCounted(_ name: String) -> Bool { form.counted.contains(name) }

    /// What one box holds, to compare with later.
    static func state(_ w: PDFAnnotation) -> String { w.widgetFieldType == .button ? "\(w.buttonWidgetState == .onState)" : w.widgetStringValue ?? "" }

    private static func value(_ boxes: [PDFAnnotation], _ start: [ObjectIdentifier: String]?) -> String {
        if let start {
            if boxes.first?.widgetFieldType != .button { return start[ObjectIdentifier(boxes[0])] ?? "" }
            if boxes.contains(where: { start[ObjectIdentifier($0)] != state($0) }) { return "\u{0}" } // changed since: counts as entered
        }
        switch SharedForm.read(boxes) {
        case .checked(let on)?: return on ? "true" : ""
        case .text(let s)?: return s
        case .list(let l)?: return l.first ?? ""
        case nil: return ""
        }
    }

    /// Takes in what was entered since last time. `typing`: the box that is being typed in, which is left alone until that
    /// is done. `isOwn`: false for what somebody else entered, who may be typing still. `force`: calculated in any case.
    /// Returns the boxes that were written to, and whether anything was entered.
    func follow(typing: PDFAnnotation? = nil, isOwn: Bool = true, force: Set<String> = []) -> (written: [PDFAnnotation], isEntered: Bool) {
        var changed: [String: String] = [:], written: [PDFAnnotation] = []
        for (name, boxes) in widgets {
            let now = Self.value(boxes, nil)
            if now != seen[name] { changed[name] = now }
        }
        if changed.isEmpty, waiting.isEmpty, force.isEmpty { return ([], false) }
        seen.merge(changed) { $1 }
        form.set(changed)
        if isOwn { waiting.formUnion(changed.keys) } else { waiting.subtract(changed.keys) }
        func write(_ name: String, _ value: String) {
            guard let boxes = widgets[name] else { return }
            SharedForm.write(.text(value), to: boxes)
            seen[name] = Self.value(boxes, nil)
            written += boxes
        }
        for name in waiting where typing.map({ t in !boxes(of: name).contains { $0 === t } }) ?? true {
            waiting.remove(name)
            guard let text = form.tidied(name), text != form[name]?.value else { continue }
            form.set([name: text])
            write(name, text)
        }
        for (name, text) in form.calculate(edited: Set(changed.keys), force: force) { write(name, text) }
        return (written, !changed.isEmpty)
    }
}

extension FormProblem {
    /// What is wrong with the field, and what to enter instead.
    public var message: String {
        let field = "\u{2068}\(label.isEmpty ? name : label)\u{2069}" // its own direction, whatever language the sentence is in
        switch kind {
        case .required: return tr("{field}: this field is required.", ["field": field])
        case .number: return tr("{field}: enter a number.", ["field": field])
        case .date:
            var format = ""
            if case .date(let pattern)? = rules?.format { format = "\u{2066}\(pattern)\u{2069}" }
            return tr("{field}: enter a date as {format}.", ["field": field, "format": format])
        case .minimum: return tr("{field}: enter {n} or more.", ["field": field, "n": FormRules.plain(rules?.minimum ?? 0)])
        case .maximum: return tr("{field}: enter {n} or less.", ["field": field, "n": FormRules.plain(rules?.maximum ?? 0)])
        }
    }
}
