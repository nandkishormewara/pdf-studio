import Foundation

/// What a form asks of an entry: a number or a date, limits, or a value worked out from other fields.
///
/// PDFs keep these rules as JavaScript. Nothing from a PDF is run: the standard calls that Acrobat writes are recognised
/// by their text, and every other script is left alone. Same rules as `web/src/sdk/formRules.ts`, checked by
/// mobile/shared/form-rules.json.
public struct FormRules: Equatable, Sendable {
    public enum Format: Equatable, Sendable {
        /// `usesComma`: a comma separates the decimals
        case number(decimals: Int, usesComma: Bool = false)
        /// such as dd/mm/yyyy
        case date(pattern: String)
    }

    public enum Operation: String, CaseIterable, Sendable {
        case sum = "SUM", product = "PRD", average = "AVG", minimum = "MIN", maximum = "MAX"
    }

    public struct Calculation: Equatable, Sendable {
        public var operation: Operation
        /// names of fields; the name of a group stands for all fields in it
        public var fields: [String]
        public init(_ operation: Operation, of fields: [String]) { self.operation = operation; self.fields = fields }
    }

    public var format: Format?
    /// the smallest and largest number allowed
    public var minimum: Double?
    public var maximum: Double?
    public var calculation: Calculation?

    public init(format: Format? = nil, minimum: Double? = nil, maximum: Double? = nil, calculation: Calculation? = nil) {
        self.format = format; self.minimum = minimum; self.maximum = maximum; self.calculation = calculation
    }

    var isEmpty: Bool { self == FormRules() }
    var usesComma: Bool { if case .number(_, let comma) = format { comma } else { false } }

    static let datePatterns = ["dd/mm/yyyy", "mm/dd/yyyy", "yyyy-mm-dd", "dd.mm.yyyy", "dd-mm-yyyy"]
    static let maxDecimals = 6
}

/// A field that is empty although it is required, or whose entry doesn't follow its rules.
public struct FormProblem: Equatable, Sendable {
    public enum Kind: String, Sendable { case required, number, date, minimum = "min", maximum = "max" }
    public let name: String
    public let page: Int
    public let kind: Kind
    /// what screen readers and tooltips say
    public var label = ""
    public var rules: FormRules?
}

/// The scripts of a field that hold its rules, by their key in the PDF: K, F, V and C.
typealias RuleScripts = [String: String]

// MARK: - Reading and writing the scripts

extension FormRules {
    private static let number = #"\s*([-+]?[0-9.]+|"[-+]?[0-9.]*"|'[-+]?[0-9.]*')\s*"#
    private static let text = #"(?:"[^"\\]*+(?:\\.[^"\\]*+)*+"|'[^'\\]*+(?:\\.[^'\\]*+)*+')"#
    private static let texts = #"\#(text)(?:\s*,\s*\#(text))*+"#
    private static func call(_ name: String, _ arguments: String) -> NSRegularExpression {
        try! NSRegularExpression(pattern: #"\A\s*\#(name)\s*\(\#(arguments)\)\s*;?\s*\z"#, options: .dotMatchesLineSeparators)
    }
    private static let numberCall = ["Format", "Keystroke"].map { call("AFNumber_\($0)", #"\s*([0-9]+)\s*,\s*([0-9])\s*(?:,\s*(?:\#(text)|[A-Za-z0-9_]+)\s*)*+"#) }
    private static let dateCall = ["Format", "Keystroke"].map { call("AFDate_\($0)Ex", #"\s*(?:"([^"]*)"|'([^']*)')\s*"#) }
    private static let rangeCall = call("AFRange_Validate", #"\s*(true|false)\s*,\#(number),\s*(true|false)\s*,\#(number)"#)
    private static let calculateCall = call("AFSimple_Calculate", #"\s*["']([A-Za-z0-9_]+)["']\s*,\s*(new\s+Array\s*\(\s*\#(texts)\s*\)|\[\s*\#(texts)\s*\]|\#(text))\s*"#)
    private static let oneText = try! NSRegularExpression(pattern: text, options: .dotMatchesLineSeparators)

    private static func unescaped(_ s: Substring) -> String {
        var out: [UInt16] = []
        let u = Array(s.utf16)
        var i = 0
        func hex(_ count: Int) -> UInt16? {
            guard i + 2 + count <= u.count else { return nil }
            let digits = String(decoding: u[i + 2..<i + 2 + count], as: UTF16.self)
            return digits.allSatisfy(\.isHexDigit) ? UInt16(digits, radix: 16) : nil
        }
        while i < u.count {
            guard u[i] == 0x5C, i + 1 < u.count else { out.append(u[i]); i += 1; continue }
            switch u[i + 1] {
            case 0x75, 0x55: if let c = hex(4) { out.append(c); i += 6 } else { out.append(u[i + 1]); i += 2 }
            case 0x78, 0x58: if let c = hex(2) { out.append(c); i += 4 } else { out.append(u[i + 1]); i += 2 }
            case 0x6E: out.append(0x0A); i += 2
            case 0x72: out.append(0x0D); i += 2
            case 0x74: out.append(0x09); i += 2
            default: out.append(u[i + 1]); i += 2
            }
        }
        return String(decoding: out, as: UTF16.self)
    }

    /// `isUnknown`: the field has a script that is none of the standard ones. It stays in the file, but has no effect here.
    static func read(_ s: RuleScripts) -> (rules: FormRules?, isUnknown: Bool) {
        var rules = FormRules(), unknown = false
        func script(_ key: String) -> String? { s[key].flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 } }
        func format(_ script: String, _ part: Int) -> Format? {
            if let n = groups(numberCall[part], script) { return .number(decimals: min(maxDecimals, Int(n[1]!) ?? maxDecimals), usesComma: n[2] == "2" || n[2] == "3") }
            let d = groups(dateCall[part], script)
            return (d?[1] ?? d?[2]).flatMap { DatePattern($0) == nil ? nil : .date(pattern: $0) }
        }
        if let f = script("F") ?? script("K") {
            rules.format = format(f, script("F") == nil ? 1 : 0)
            if rules.format == nil { unknown = true }
        }
        if let v = script("V") {
            if let r = groups(rangeCall, v) {
                let limit = { (s: String?) in s.flatMap { Double($0.filter { $0 != "\"" && $0 != "'" }) } }
                if r[1] == "true" { rules.minimum = limit(r[2]) }
                if r[3] == "true" { rules.maximum = limit(r[4]) }
            } else { unknown = true }
        }
        if let c = script("C") {
            var list: [String] = []
            let call = groups(calculateCall, c)
            if let fields = call?[2] {
                list = oneText.matches(in: fields, range: NSRange(fields.startIndex..., in: fields)).compactMap { Range($0.range, in: fields) }.map { unescaped(fields[$0].dropFirst().dropLast()) }
                if !fields.hasPrefix("new"), !fields.hasPrefix("[") { list = list.flatMap { $0.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } } }
            }
            if let op = (call?[1]).flatMap({ Operation(rawValue: $0.uppercased()) }), !list.isEmpty, !list.contains("") {
                var seen = Set<String>()
                rules.calculation = Calculation(op, of: list.filter { seen.insert($0).inserted })
            } else { unknown = true }
        }
        return (rules.isEmpty ? nil : rules, unknown)
    }

    private static func quoted(_ s: String) -> String {
        "\"" + s.unicodeScalars.map { c in
            switch c {
            case "\"": "\\\""
            case "\\": "\\\\"
            case "\n": "\\n"
            case "\r": "\\r"
            case "\t": "\\t"
            case "\u{8}": "\\b"
            case "\u{C}": "\\f"
            default: c.value < 0x20 ? String(format: "\\u%04x", c.value) : String(c)
            }
        }.joined() + "\""
    }

    /// The scripts for these rules. Parts that stay the same keep the script they have, which may say more than is
    /// understood here (a currency sign, for example).
    func scripts(replacing old: RuleScripts = [:]) -> RuleScripts {
        let was = Self.read(old).rules ?? FormRules()
        var out = old
        if format != was.format {
            out["K"] = nil
            out["F"] = nil
            switch format {
            case .number(let decimals, let comma)?:
                let decimals = max(0, min(Self.maxDecimals, decimals))
                var keeps = false
                if case .number(_, let now)? = was.format { keeps = now == comma }
                for (key, part) in [("K", "Keystroke"), ("F", "Format")] {
                    if keeps, let script = old[key] {
                        out[key] = script.replacingOccurrences(of: #"\A(\s*AFNumber_[A-Za-z0-9_]+\s*\(\s*)[0-9]+"#, with: "$1\(decimals)", options: .regularExpression)
                    } else { out[key] = "AFNumber_\(part)(\(decimals), \(comma ? 3 : 1), 0, 0, \"\", true);" }
                }
            case .date(let pattern)?:
                out["K"] = "AFDate_KeystrokeEx(\(Self.quoted(pattern)));"
                out["F"] = "AFDate_FormatEx(\(Self.quoted(pattern)));"
            case nil: break
            }
        }
        if minimum != was.minimum || maximum != was.maximum {
            out["V"] = minimum == nil && maximum == nil ? nil
                : "AFRange_Validate(\(minimum != nil), \(Self.plain(minimum ?? 0)), \(maximum != nil), \(Self.plain(maximum ?? 0)));"
        }
        if calculation != was.calculation {
            out["C"] = calculation.flatMap { c in
                c.fields.isEmpty ? nil : "AFSimple_Calculate(\"\(c.operation.rawValue)\", new Array (\(c.fields.map(Self.quoted).joined(separator: ", "))));"
            }
        }
        return out
    }
}

/// The groups of a match; nil for those that took no part.
private func groups(_ regex: NSRegularExpression, _ s: String) -> [String?]? {
    regex.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)).map { m in (0..<m.numberOfRanges).map { Range(m.range(at: $0), in: s).map { String(s[$0]) } } }
}

// MARK: - Numbers and dates

/// Only dates written in numbers. Names of months and times are left to the reader that knows them.
private struct DatePattern {
    let order: [Character], widths: [Int], between: [String]
    private static let regex = { let part = "(d{1,2}|m{1,2}|yyyy|yy)", gap = "([^A-Za-z0-9_])"; return try! NSRegularExpression(pattern: "\\A\(part)\(gap)\(part)\(gap)\(part)\\z") }()

    init?(_ pattern: String) {
        guard let m = groups(Self.regex, pattern) else { return nil }
        let parts = [m[1]!, m[3]!, m[5]!]
        order = parts.map { $0.first! }; widths = parts.map(\.count); between = [m[2]!, m[4]!]
        guard Set(order).count == 3 else { return nil }
    }
}

extension FormRules {
    /// Arabic, Persian and Devanagari digits as 0 to 9.
    private static func latin(_ s: String) -> String {
        var out = String.UnicodeScalarView()
        for c in s.unicodeScalars {
            switch c.value {
            case 0x660...0x669: out.append(Unicode.Scalar(c.value - 0x660 + 0x30)!)
            case 0x6F0...0x6F9: out.append(Unicode.Scalar(c.value - 0x6F0 + 0x30)!)
            case 0x966...0x96F: out.append(Unicode.Scalar(c.value - 0x966 + 0x30)!)
            case 0x66B: out.append(".")
            case 0x66C: out.append(",")
            case 0x2212: out.append("-")
            default: out.append(c)
            }
        }
        return String(out)
    }

    private static func matches(_ s: String, _ pattern: String) -> Bool { s.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil }

    /// What was typed as a number. nil: it isn't one.
    static func number(_ typed: String, usesComma: Bool = false) -> Double? {
        var s = String(String.UnicodeScalarView(latin(typed).unicodeScalars.filter { !CharacterSet.whitespacesAndNewlines.contains($0) }))
        if usesComma {
            if s.contains(",") {
                s = s.replacingOccurrences(of: #"\.(?=[0-9]{3}(?:[^0-9]|\z))"#, with: "", options: .regularExpression)
                if let comma = s.firstIndex(of: ",") { s.replaceSubrange(comma...comma, with: ".") }
            }
        } else if matches(s, #"[-+]?[0-9]{1,3}(,[0-9]{2,3})*,[0-9]{3}(\.[0-9]*)?"#) { s = s.replacingOccurrences(of: ",", with: "") } // 1,234,567 and 12,34,567
        guard matches(s, #"[-+]?([0-9]+\.?[0-9]*|\.[0-9]+)"#), let v = Double(s.hasSuffix(".") ? s + "0" : s), v.isFinite else { return nil }
        return v
    }

    /// In digits only, never as 5e-7.
    static func plain(_ v: Double) -> String { Decimal(string: "\(v)").flatMap { $0.isNaN ? nil : "\($0)" } ?? "\(v)" }

    /// Rounded the way people do it on paper: 1.005 with two decimals is 1.01.
    static func text(_ v: Double, decimals: Int, usesComma: Bool = false) -> String {
        guard var exact = Decimal(string: String(format: "%.14e", abs(v))), !exact.isNaN else { return plain(v) }
        var rounded = Decimal()
        NSDecimalRound(&rounded, &exact, decimals, .plain)
        var s = "\(rounded)"
        if decimals > 0 {
            let have = s.firstIndex(of: ".").map { s.distance(from: $0, to: s.endIndex) - 1 }
            s += (have == nil ? "." : "") + String(repeating: "0", count: decimals - (have ?? 0))
        }
        return (v < 0 && rounded != 0 ? "-" : "") + (usesComma ? s.replacingOccurrences(of: ".", with: ",") : s)
    }

    private static let typedDate = try! NSRegularExpression(pattern: #"\A([0-9]{1,4})\s*[/.\-\s]\s*([0-9]{1,2})\s*[/.\-\s]\s*([0-9]{1,4})\.?\z"#)

    /// A date as the field wants it written. nil: it isn't a date, or there is no such day.
    static func date(_ typed: String, _ pattern: String) -> String? {
        guard let p = DatePattern(pattern) else { return typed }
        let s = latin(typed).trimmingCharacters(in: .whitespacesAndNewlines), m = groups(typedDate, s)
        var got = m.map { [$0[1]!, $0[2]!, $0[3]!] } ?? []
        if got.isEmpty, matches(s, "[0-9]{8}") { // 02012027
            var rest = Substring(s)
            got = p.order.map { let n = $0 == "y" ? 4 : 2; defer { rest = rest.dropFirst(n) }; return String(rest.prefix(n)) }
        }
        guard got.count == 3 else { return nil }
        // a year written first is unmistakable, whatever the field's own order is
        let order = m != nil && got[0].count > 2 && p.order[0] != "y" ? ["y", "m", "d"] : p.order
        var v: [Character: Int] = [:]
        for (o, part) in zip(order, got) {
            guard o == "y" ? part.count == 2 || part.count == 4 : part.count <= 2, var n = Int(part) else { return nil }
            if o == "y", part.count == 2 { n += n < 50 ? 2000 : 1900 }
            v[o] = n
        }
        let y = v["y"]!, month = v["m"]!, d = v["d"]!, leap = y % 4 == 0 && (y % 100 != 0 || y % 400 == 0)
        guard y > 0, (1...12).contains(month), d > 0, d <= [31, leap ? 29 : 28, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31][month - 1] else { return nil }
        let out = zip(p.order, p.widths).map { o, width -> String in
            let digits = "\(v[o]!)", wanted = o == "y" ? 4 : width
            let padded = String(repeating: "0", count: max(0, wanted - digits.count)) + digits
            return o == "y" ? String(padded.suffix(width)) : padded
        }
        return out[0] + p.between[0] + out[1] + p.between[1] + out[2]
    }

    /// The entry in the field's own way of writing, once it is complete. What isn't right stays as it was typed.
    /// `isCounted`: the field is used in a calculation. Other readers take 1,250 for 1.25, so it is written as 1250.
    static func tidied(_ typed: String, _ rules: FormRules?, isCounted: Bool = false) -> String {
        if typed.allSatisfy(\.isWhitespace) { return typed }
        switch rules?.format {
        case .date(let pattern)?: return date(typed, pattern) ?? typed
        case .number(let decimals, let comma)?: return number(typed, usesComma: comma).map { text($0, decimals: decimals, usesComma: comma) } ?? typed
        case nil: return isCounted && !matches(typed, #"-?[0-9]+(\.[0-9]+)?"#) ? number(typed).map(plain) ?? typed : typed
        }
    }
}

// MARK: - Checking and calculating

/// A field as the rules see it. `value` is what it holds: for a checkbox "" when it is off.
struct RuledField {
    var name: String, type: FormFieldType, value: String
    var rules: FormRules?
    var isRequired = false, isReadOnly = false
    var page = 0, label = ""

    /// Whether people fill this field in, or the form does.
    var isCalculated: Bool { type == .text && rules?.calculation != nil }
    fileprivate var isBlank: Bool { type == .checkbox ? ["", "Off", "false"].contains(value) : value.allSatisfy(\.isWhitespace) }
}

/// The fields of a form, one for each name: the buttons of a radio group share their value.
struct RuledForm {
    private(set) var fields: [RuledField] = []
    private var places: [String: Int] = [:]
    /// the fields that calculations use
    private(set) var counted: Set<String> = []
    private var order: [String] = []

    init(_ all: [RuledField]) {
        for f in all {
            guard let i = places[f.name] else { places[f.name] = fields.count; fields.append(f); continue }
            if fields[i].isBlank, !f.isBlank { fields[i].value = f.value }
        }
        let names = fields.map(\.name)
        counted = Set(fields.filter(\.isCalculated).flatMap { $0.rules!.calculation!.fields.flatMap { Self.members($0, names) } })
        order = Self.order(fields.filter(\.isCalculated).map { ($0.name, $0.rules!.calculation!.fields) }).order
    }

    subscript(_ name: String) -> RuledField? { places[name].map { fields[$0] } }

    /// The fields a name in a calculation stands for.
    static func members(_ name: String, _ names: [String]) -> [String] { names.filter { $0 == name || $0.hasPrefix(name + ".") } }

    /// Calculated fields in an order in which each comes after the ones it needs. Those in a circle are left out.
    static func order(_ calculations: [(name: String, fields: [String])]) -> (order: [String], loops: [String]) {
        let names = calculations.map(\.name), sources = Dictionary(calculations.map { ($0.name, $0.fields) }, uniquingKeysWith: { a, _ in a })
        var order: [String] = [], isFine: [String: Bool] = [:] // false as well while it is being looked at
        func visit(_ name: String) -> Bool {
            if let known = isFine[name] { return known }
            isFine[name] = false
            let fine = sources[name]!.flatMap { members($0, names) }.map(visit).allSatisfy { $0 }
            isFine[name] = fine
            if fine { order.append(name) }
            return fine
        }
        for name in names { _ = visit(name) }
        return (order, names.filter { isFine[$0] == false })
    }

    static func problem(_ f: RuledField, isCounted: Bool = false) -> FormProblem.Kind? {
        if f.type == .signature { return nil }
        if f.isBlank { return f.isRequired && !f.isReadOnly ? .required : nil }
        guard f.type == .text else { return nil }
        if case .date(let pattern)? = f.rules?.format { return FormRules.date(f.value, pattern) == nil ? .date : nil }
        let low = f.rules?.minimum, high = f.rules?.maximum
        if f.rules?.format == nil, !isCounted, low == nil, high == nil { return nil }
        guard let v = FormRules.number(f.value, usesComma: f.rules?.usesComma ?? false) else { return .number }
        if let low, v < low { return .minimum }
        if let high, v > high { return .maximum }
        return nil
    }

    /// Everything that is still missing or wrong, in the order of the document.
    var problems: [FormProblem] {
        fields.compactMap { f in Self.problem(f, isCounted: counted.contains(f.name)).map { FormProblem(name: f.name, page: f.page, kind: $0, label: f.label, rules: f.rules) } }
    }

    /// Puts in what was entered.
    mutating func set(_ values: [String: String]) {
        for (name, value) in values { if let i = places[name] { fields[i].value = value } }
    }

    /// The entry of a field in its own way of writing.
    func tidied(_ name: String) -> String? {
        guard let f = self[name], f.type == .text else { return nil }
        return FormRules.tidied(f.value, f.rules, isCounted: counted.contains(name))
    }

    private func result(_ op: FormRules.Operation, _ sources: [RuledField]) -> Double? {
        var list: [Double] = [], blanks = 0
        for f in sources {
            if f.isBlank { blanks += 1; continue }
            guard let n = FormRules.number(f.value, usesComma: f.rules?.usesComma ?? false) else { return nil }
            list.append(n)
        }
        // a product needs all its parts: a price without a quantity is not an amount
        if list.isEmpty || op == .product && blanks > 0 { return nil }
        let v: Double = switch op {
        case .sum: list.reduce(0, +)
        case .average: list.reduce(0, +) / Double(list.count)
        case .product: list.reduce(1, *)
        case .minimum: list.min()!
        case .maximum: list.max()!
        }
        return v.isFinite ? v : nil
    }

    /// Brings the calculated fields up to date and returns those that changed. Only what depends on an edited field is
    /// worked out, and the fields in `force`: opening a form changes nothing in it.
    mutating func calculate(edited: Set<String>, force: Set<String> = []) -> [String: String] {
        var touched = edited, out: [String: String] = [:]
        let all = fields.map(\.name)
        for name in order {
            let f = self[name]!, calculation = f.rules!.calculation!
            let sources = calculation.fields.map { Self.members($0, all).filter { $0 != name } }
            if sources.contains(where: \.isEmpty) { continue } // a field that is not in the document: better no answer than a wrong one
            var seen = Set<String>()
            let names = sources.flatMap { $0 }.filter { seen.insert($0).inserted }
            guard force.contains(name) || names.contains(where: touched.contains) else { continue }
            var text = ""
            if let v = result(calculation.operation, names.map { self[$0]! }) {
                if case .number(let decimals, let comma)? = f.rules?.format { text = FormRules.text(v, decimals: decimals, usesComma: comma) }
                else { text = FormRules.plain(Double(String(format: "%.11e", v)) ?? v) }
            }
            touched.insert(name)
            if f.value != text { set([name: text]); out[name] = text }
        }
        return out
    }
}
