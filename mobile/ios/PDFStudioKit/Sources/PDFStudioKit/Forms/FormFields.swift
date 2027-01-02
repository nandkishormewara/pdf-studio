import Foundation

public enum FormFieldType: String, CaseIterable, Codable, Sendable {
    case text, checkbox, radio, dropdown, signature
    /// can be changed, but not added
    case list
}

/// One box of a form field on a page. A group of radio buttons, or a field that is shown several times, has more than one.
public struct FormFieldBox: Identifiable, Equatable, Sendable {
    /// Stays the same while only the form changes. Changing pages can give boxes new ids.
    public let id: Int
    public var page: Int
    /// in page units, as displayed
    public var rect: Box
    public var type: FormFieldType
    /// the full name, with dots between its parts
    public var name: String
    /// what screen readers and tooltips say
    public var label: String
    public var isRequired: Bool
    public var isReadOnly: Bool
    public var hasBorder: Bool
    public var isMultiline: Bool
    public var isComb: Bool
    /// nil: no limit
    public var maxLength: Int?
    /// 0 fits the text to the box
    public var fontSize: Double
    /// dropdown and list: what the form shows
    public var options: [String]
    /// what is stored for each of `options`
    public var optionValues: [String]
    /// radio: the value of this button
    public var value: String
    /// a signature field that has been signed; it can't be changed
    public var isSigned: Bool
    /// text: what can be entered, or how the value is calculated
    public var rules: FormRules?
    /// text: the field has a script that is none of the standard ones. It stays in the file, but is never run.
    public var hasOwnScript = false
}

public struct NewFormField: Sendable {
    public var page: Int
    /// in page units, as displayed
    public var rect: Box
    /// every type except `list`
    public var type: FormFieldType
    /// A number is added when the document already has a field with this name.
    public var name: String
    public var label: String
    /// radio: the value of this button
    public var value: String?
    /// radio: the name of an existing group to add the button to
    public var group: String?
    /// dropdown
    public var options: [String]

    public init(page: Int, rect: Box, type: FormFieldType, name: String, label: String = "", value: String? = nil, group: String? = nil, options: [String] = []) {
        self.page = page; self.rect = rect; self.type = type; self.name = name; self.label = label
        self.value = value; self.group = group; self.options = options
    }
}

/// What to change about a field; nil leaves it as it is.
public struct FormFieldChange: Equatable, Sendable {
    public var rect: Box?
    /// the full name, with dots between its parts; for a radio button, the name of its whole group
    public var name: String?
    public var label: String?
    public var isRequired: Bool?
    public var isReadOnly: Bool?
    public var hasBorder: Bool?
    /// text
    public var isMultiline: Bool?
    /// text: 0 for no limit
    public var maxLength: Int?
    /// text, dropdown and list: 0 fits the text to the box
    public var fontSize: Double?
    /// dropdown and list
    public var options: [String]?
    /// radio: the value of this button
    public var value: String?
    /// text: `FormRules()` takes the rules away
    public var rules: FormRules?

    public init(rect: Box? = nil, name: String? = nil, label: String? = nil, isRequired: Bool? = nil, isReadOnly: Bool? = nil, hasBorder: Bool? = nil,
                isMultiline: Bool? = nil, maxLength: Int? = nil, fontSize: Double? = nil, options: [String]? = nil, value: String? = nil, rules: FormRules? = nil) {
        self.rect = rect; self.name = name; self.label = label; self.isRequired = isRequired; self.isReadOnly = isReadOnly; self.hasBorder = hasBorder
        self.isMultiline = isMultiline; self.maxLength = maxLength; self.fontSize = fontSize; self.options = options; self.value = value; self.rules = rules
    }
}

public enum FormBuilderError: Error, Equatable, LocalizedError {
    case emptyName, nameTaken, emptyValue, valueTaken, noOptions
    /// the smallest number allowed is larger than the largest one
    case limits
    /// a field would be calculated from its own result
    case calculationLoop
    /// the signature field has been signed
    case signed
    case notFound
    /// the file can't be read closely enough
    case notEditable
    /// the document is no longer the one the field was read from
    case changed
    /// the owner of a protected file doesn't allow changes
    case notAllowed

    public var errorDescription: String? {
        switch self {
        case .emptyName: tr("A field needs a name. Dots divide a name into groups, so there must be text on both sides.")
        case .nameTaken: tr("Another field or group already has this name.")
        case .emptyValue: tr("A radio button needs a value.")
        case .valueTaken: tr("Another button of this group already has this value.")
        case .noOptions: tr("Enter at least one option.")
        case .limits: tr("The smallest number allowed is larger than the largest one.")
        case .calculationLoop: tr("A field can't be calculated from its own result.")
        case .signed: tr("This field is signed, so it can't be changed.")
        case .notFound, .notEditable: tr("This field can't be changed.")
        case .changed: tr("The document has changed. Try again.")
        case .notAllowed: tr("The owner of this PDF doesn't allow changes. The owner password is needed.")
        }
    }
}

/// Help with drawing fields. Same rules as `web/src/sdk/formBuilder.ts`, checked by mobile/shared/form-builder.json.
enum FormDrawing {
    static let minimum = 6.0

    static func defaultSize(_ type: FormFieldType) -> (w: Double, h: Double) {
        switch type {
        case .text: (180, 22)
        case .checkbox, .radio: (14, 14)
        case .dropdown, .list: (160, 22)
        case .signature: (180, 48)
        }
    }

    /// The box for a drag from `a` to `b`, or for a tap: the usual size of the field, on the page.
    static func box(_ type: FormFieldType, from a: Pt, to b: Pt, page: CGSize) -> Box {
        var r = Box.spanning(a, b)
        if r.w < 5, r.h < 5 {
            let s = defaultSize(type)
            r = Box(x: a.x, y: s.h < 30 ? a.y - s.h / 2 : a.y, w: s.w, h: s.h)
        }
        return inside(r, page)
    }

    static func inside(_ b: Box, _ page: CGSize) -> Box {
        let w = min(max(minimum, b.w), page.width), h = min(max(minimum, b.h), page.height)
        return Box(x: min(max(0, b.x), page.width - w), y: min(max(0, b.y), page.height - h), w: w, h: h)
    }

    /// Where the copy of a field goes: under it, or above it at the end of the page.
    static func placeForCopy(_ r: Box, page: CGSize) -> Box {
        let down = r.maxY + 8
        return Box(x: r.x, y: down + r.h <= page.height ? down : max(0, r.y - r.h - 8), w: r.w, h: r.h)
    }

    /// The words printed next to a new field, such as "Full name:", to name it after. Empty when there are none close by.
    static func nearbyLabel(_ items: [TextWord], _ box: Box, _ type: FormFieldType) -> String {
        let words = items.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && $0.box.w > 0 }
        let middle = box.y + box.h / 2
        // beside a tall box, its first line counts
        let beside = words.filter { i in
            let y = i.box.y + i.box.h / 2
            return abs(y - middle) < max(box.h / 2, i.box.h * 0.6) || abs(y - (box.y + i.box.h / 2)) < i.box.h * 0.8
        }
        func collect(_ list: [TextWord], _ dir: Double, _ from: Double, _ reach: Double) -> String {
            // from the box outwards, up to the first wide gap
            let edge = { (i: TextWord) in dir > 0 ? i.box.x : i.box.maxX }
            let sorted = list.filter { (edge($0) - from) * dir > -3 }.enumerated().sorted { a, b in
                let d = (edge(a.element) - edge(b.element)) * dir
                return d == 0 ? a.offset < b.offset : d < 0
            }.map(\.element)
            var found: [TextWord] = [], at = from
            for i in sorted {
                if (edge(i) - at) * dir > (found.isEmpty ? reach : i.box.h * 0.9) { break }
                if let first = found.first, abs(i.box.y + i.box.h / 2 - (first.box.y + first.box.h / 2)) > i.box.h * 0.6 { continue }
                found.append(i)
                at = dir > 0 ? i.box.maxX : i.box.x
            }
            found.sort { $0.box.x < $1.box.x }
            var out = ""
            for (k, i) in found.enumerated() {
                if k > 0, i.box.x - found[k - 1].box.maxX > i.box.h * 0.12 { out += " " }
                out += i.text
            }
            while let last = out.unicodeScalars.last, CharacterSet.whitespacesAndNewlines.contains(last) || ":._…*".unicodeScalars.contains(last) { out.unicodeScalars.removeLast() }
            return FormEditor.collapsed(out)
        }
        let small = type == .checkbox || type == .radio
        let left = { collect(beside, -1, box.x, 160) }
        let right = { collect(beside, 1, box.maxX, small ? 40 : 60) }
        let above = { () -> String in
            let over = words.filter { $0.box.maxY <= box.y + 3 && box.y - $0.box.maxY < $0.box.h * 1.2 && $0.box.x < box.maxX && $0.box.maxX > box.x }
            return over.min { $0.box.x < $1.box.x }.map { collect(over, 1, $0.box.x, 10) } ?? ""
        }
        for look in small ? [right, left] : [left, above, right] {
            let found = look()
            if !found.isEmpty { return found.utf16.count > 60 ? "" : found }
        }
        return ""
    }

    /// Moves the edges of a box onto those of nearby fields, so that rows and columns line up.
    static func snap(_ box: Box, to others: [Box], tolerance: Double, resize: Bool = false) -> Box {
        func best(_ edges: [Double], _ lines: [Double]) -> Double {
            var d = 0.0, near = tolerance
            for e in edges { for l in lines where abs(l - e) < near { near = abs(l - e); d = l - e } }
            return d
        }
        let xs = others.flatMap { [$0.x, $0.maxX] }, ys = others.flatMap { [$0.y, $0.maxY] }
        var b = box
        if resize {
            b.w = max(minimum, box.w + best([box.maxX], xs))
            b.h = max(minimum, box.h + best([box.maxY], ys))
        } else {
            b.x += best([box.x, box.maxX], xs)
            b.y += best([box.y, box.maxY], ys)
        }
        return b
    }
}
