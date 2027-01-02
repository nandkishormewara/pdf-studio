import XCTest
@testable import PDFStudioKit

/// The rules of form fields against what the web app makes of them (mobile/shared/form-rules.json).
final class FormRulesTests: XCTestCase {
    typealias JSON = [String: Any]
    private lazy var shared: JSON = try! JSONSerialization.jsonObject(with: Fixtures.data("form-rules.json")) as! JSON
    private func cases(_ key: String) -> [JSON] { let all = shared[key] as! [JSON]; XCTAssertFalse(all.isEmpty); return all }

    static func rules(_ d: JSON) -> FormRules {
        var r = FormRules(minimum: d["min"] as? Double, maximum: d["max"] as? Double)
        if let f = d["format"] as? JSON {
            r.format = f["kind"] as? String == "date" ? .date(pattern: f["pattern"] as! String) : .number(decimals: f["decimals"] as! Int, usesComma: f["comma"] as? Bool ?? false)
        }
        if let c = d["calc"] as? JSON { r.calculation = .init(.init(rawValue: c["op"] as! String)!, of: c["fields"] as! [String]) }
        return r
    }

    static func described(_ r: FormRules) -> JSON {
        var d: JSON = [:]
        switch r.format {
        case .number(let decimals, let comma)?: d["format"] = (comma ? ["kind": "number", "decimals": decimals, "comma": true] : ["kind": "number", "decimals": decimals]) as JSON
        case .date(let pattern)?: d["format"] = ["kind": "date", "pattern": pattern]
        case nil: break
        }
        d["min"] = r.minimum; d["max"] = r.maximum
        if let c = r.calculation { d["calc"] = ["op": c.operation.rawValue, "fields": c.fields] as JSON }
        return d
    }

    private func field(_ d: JSON, _ value: String) -> RuledField {
        let types: [String: FormFieldType] = ["select": .dropdown, "listbox": .list]
        let type = d["type"] as? String ?? "text"
        return RuledField(name: d["name"] as? String ?? "", type: types[type] ?? FormFieldType(rawValue: type)!, value: value, rules: (d["rules"] as? JSON).map(Self.rules),
                          isRequired: d["required"] as? Bool ?? false, isReadOnly: d["readOnly"] as? Bool ?? false)
    }

    func testNumbers() {
        for c in cases("numbers") {
            XCTAssertEqual(FormRules.number(c["typed"] as! String), c["value"] as? Double, "\(c)")
            XCTAssertEqual(FormRules.number(c["typed"] as! String, usesComma: true), c["comma"] as? Double, "\(c)")
        }
        for c in cases("written") { XCTAssertEqual(FormRules.text(c["value"] as! Double, decimals: c["decimals"] as! Int, usesComma: c["comma"] as! Bool), c["text"] as? String, "\(c)") }
    }

    func testDates() {
        for c in cases("dates") { XCTAssertEqual(FormRules.date(c["typed"] as! String, c["pattern"] as! String), c["text"] as? String, "\(c)") }
    }

    func testScripts() {
        for c in cases("scripts") {
            let found = FormRules.read(c["scripts"] as! RuleScripts), wanted = (c["rules"] as? JSON).map(Self.rules)
            XCTAssertEqual(found.rules, wanted, "\(c)")
            XCTAssertEqual(found.isUnknown, c["unknown"] as? Bool, "\(c)")
        }
        for c in cases("writes") { XCTAssertEqual(Self.rules(c["rules"] as! JSON).scripts(replacing: c["old"] as! RuleScripts), c["scripts"] as! RuleScripts, "\(c)") }
    }

    func testEntries() {
        for c in cases("tidy") { XCTAssertEqual(FormRules.tidied(c["typed"] as! String, (c["rules"] as? JSON).map(Self.rules), isCounted: c["counted"] as! Bool), c["text"] as? String, "\(c)") }
        for c in cases("checks") { XCTAssertEqual(RuledForm.problem(field(c, c["value"] as! String), isCounted: c["counted"] as? Bool ?? false)?.rawValue, c["problem"] as? String, "\(c)") }
    }

    func testCalculations() {
        for c in cases("calculations") {
            let values = c["values"] as! [String: String]
            var form = RuledForm((c["fields"] as! [JSON]).map { field($0, $0["initial"] as! String) })
            form.set(values)
            let changed = form.calculate(edited: Set(values.keys), force: Set(c["force"] as? [String] ?? []))
            XCTAssertEqual(values.merging(changed) { $1 }, c["result"] as? [String: String], "\(c)")
            XCTAssertEqual(form.problems.map { [$0.name, $0.kind.rawValue] }, c["problems"] as? [[String]], "\(c)")
        }
        for c in cases("orders") {
            let (order, loops) = RuledForm.order((c["calcs"] as! [[Any]]).map { ($0[0] as! String, $0[1] as! [String]) })
            XCTAssertEqual(order, c["order"] as? [String], "\(c)")
            XCTAssertEqual(loops, c["loops"] as? [String], "\(c)")
        }
    }
}
