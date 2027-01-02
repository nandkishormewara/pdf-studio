import PDFKit
import XCTest
@testable import PDFStudioKit

/// The rules of a form while it is filled in: entries are tidied, totals follow, and what is missing or wrong is listed.
@MainActor final class FormFillingTests: XCTestCase {
    private static let two = FormRules(format: .number(decimals: 2))
    static func total(_ op: FormRules.Operation, _ fields: String...) -> FormRules { var r = two; r.calculation = .init(op, of: fields); return r }

    private func widgets(_ doc: StudioDocument, _ name: String) -> [PDFAnnotation] {
        (0..<doc.pageCount).flatMap { doc.pdf.page(at: $0)!.annotations }.filter { $0.type == "Widget" && $0.fieldName == name }
    }
    private func value(_ doc: StudioDocument, _ name: String) -> String { widgets(doc, name).first?.widgetStringValue ?? "" }
    private func enter(_ doc: StudioDocument, _ name: String, _ value: String) async -> [FormProblem] {
        widgets(doc, name).first?.widgetStringValue = value
        return await doc.checkForm()
    }
    private func field(_ doc: StudioDocument, _ name: String) async throws -> FormFieldBox {
        let found = await doc.formFields().first { $0.name == name }
        return try XCTUnwrap(found, name)
    }

    /// quantity × price on two lines, their sum, a date and a required name
    static func invoice() throws -> Data {
        let page = PageGeometry(crop: CGRect(x: 0, y: 0, width: 300, height: 400), rotation: 0), e = try XCTUnwrap(FormEditor(Fixtures.pdf(pages: 2)))
        let fields: [(String, FormFieldChange)] = [
            ("total", .init(rules: total(.sum, "amount 1", "amount 2"))), ("amount 1", .init(rules: total(.product, "quantity 1", "price 1"))), ("amount 2", .init(rules: total(.product, "quantity 2", "price 2"))),
            ("quantity 1", .init(rules: .init(format: .number(decimals: 0), minimum: 1, maximum: 100))), ("price 1", .init(rules: two)), ("quantity 2", .init()), ("price 2", .init(rules: two)),
            ("date", .init(rules: .init(format: .date(pattern: "dd/mm/yyyy")))), ("name", .init(isRequired: true)),
        ]
        var boxes: [Int] = []
        for (i, f) in fields.enumerated() { boxes.append(try e.add(.init(page: 0, rect: Box(x: 40, y: 20 + 30 * Double(i), w: 120, h: 20), type: .text, name: f.0), page)) }
        for (box, f) in zip(boxes, fields) { try e.change(box, f.1, page) }
        return try XCTUnwrap(e.data())
    }
    private func open() throws -> StudioDocument { try XCTUnwrap(StudioDocument(data: Self.invoice(), name: "invoice.pdf")) }

    func testEntriesAndTotals() async throws {
        let doc = try open()
        var problems = await doc.checkForm()
        XCTAssertEqual(problems.map(\.name), ["name"])
        XCTAssertFalse(doc.isFormStarted)
        XCTAssertTrue(widgets(doc, "total")[0].isReadOnly)
        XCTAssertEqual(value(doc, "total"), "")

        _ = await enter(doc, "quantity 1", " 3 ")
        XCTAssertTrue(doc.isFormStarted)
        XCTAssertEqual(value(doc, "amount 1"), "")
        _ = await enter(doc, "price 1", "1,250.5")
        XCTAssertEqual(value(doc, "price 1"), "1250.50")
        XCTAssertEqual(value(doc, "total"), "3751.50")
        _ = await enter(doc, "quantity 2", "1,000")
        _ = await enter(doc, "price 2", "٠٫٥")
        XCTAssertEqual(["quantity 2", "price 2", "amount 2", "total"].map { value(doc, $0) }, ["1000", "0.50", "500.00", "4251.50"])
        problems = await enter(doc, "date", "2.1.27")
        XCTAssertEqual(value(doc, "date"), "02/01/2027")
        problems = await enter(doc, "quantity 1", "101")
        problems = await enter(doc, "date", "soon")
        problems = await enter(doc, "price 2", "x")
        XCTAssertEqual(problems.map(\.kind), [.maximum, .number, .date, .required])
        XCTAssertEqual(problems.map(\.message).map { String($0.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }) },
                       ["quantity 1: enter 100 or less.", "price 2: enter a number.", "date: enter a date as dd/mm/yyyy.", "name: this field is required."])
        XCTAssertEqual(value(doc, "total"), "126300.50", "without the line that can't be worked out")
        problems = await enter(doc, "price 2", "1")
        XCTAssertEqual(value(doc, "total"), "127300.50")

        // the saved file has the same rules, and totals that other readers fill in
        let out = try XCTUnwrap(doc.pdfData()), back = try XCTUnwrap(StudioDocument(data: out, name: "b.pdf"))
        XCTAssertFalse(widgets(back, "total")[0].isReadOnly)
        XCTAssertEqual(value(back, "total"), "127300.50")
        let before = await doc.formFields(), after = await back.formFields()
        XCTAssertEqual(after.map(\.rules), before.map(\.rules))
        problems = await back.checkForm()
        XCTAssertEqual(problems.map(\.name), ["quantity 1", "date", "name"])
        XCTAssertFalse(back.isFormStarted)
    }

    func testTheBoxThatIsTypedInIsLeftAlone() async throws {
        let doc = try open()
        _ = await doc.checkForm()
        var typing: PDFAnnotation? = widgets(doc, "price 1")[0]
        doc.typingIn = { typing }
        _ = await enter(doc, "quantity 1", "2")
        _ = await enter(doc, "price 1", "1.5")
        XCTAssertEqual(value(doc, "price 1"), "1.5")
        XCTAssertEqual(value(doc, "total"), "3.00", "totals are live")
        typing = nil
        _ = await doc.checkForm()
        XCTAssertEqual(value(doc, "price 1"), "1.50")
    }

    func testAnEntryMadeBeforeTheRulesWereRead() async throws {
        let doc = try open()
        _ = await enter(doc, "quantity 1", "4")
        XCTAssertTrue(doc.isFormStarted)
        _ = await enter(doc, "price 1", "2")
        XCTAssertEqual(value(doc, "total"), "8.00")
    }

    func testAFormIsOnlyOpened() async throws {
        let doc = try open()
        for (n, v) in [("quantity 1", "1,0"), ("total", "7")] { widgets(doc, n)[0].widgetStringValue = v }
        let back = try XCTUnwrap(StudioDocument(data: XCTUnwrap(doc.pdf.dataRepresentation()), name: "b.pdf"))
        _ = await back.checkForm()
        XCTAssertEqual(value(back, "total"), "7")
        XCTAssertEqual(value(back, "quantity 1"), "1,0")
        XCTAssertFalse(back.isFormStarted)
    }

    func testTogetherWithPageChangesAndUndo() async throws {
        let doc = try open()
        _ = await enter(doc, "quantity 1", "2")
        try doc.insertBlankPage(at: 0)
        try doc.editPages([.delete(page: 2)])
        _ = await enter(doc, "price 1", "4")
        XCTAssertEqual(value(doc, "total"), "8.00")
        XCTAssertEqual(doc.formProblems.map(\.page), [1])
        let out = try XCTUnwrap(doc.pdfData()), back = try XCTUnwrap(StudioDocument(data: out, name: "b.pdf"))
        _ = await enter(back, "price 1", "5")
        XCTAssertEqual(value(back, "total"), "10.00")
        XCTAssertEqual(try order(out), ["amount 1", "amount 2", "total"])
        doc.undo(); doc.undo()
        _ = await enter(doc, "price 1", "6")
        XCTAssertEqual(value(doc, "total"), "12.00")
        // the same form again, from another file
        try doc.insertPages(from: Self.invoice(), at: 2)
        _ = await enter(doc, "price 1", "7")
        XCTAssertEqual(value(doc, "total"), "14.00")
    }

    private func order(_ data: Data) throws -> [String] {
        let file = try XCTUnwrap(PDFFile(data)), form = file.resolve(file.object(file.root!)?.node["/AcroForm"])
        let boxes = Set(FormEditor.widgets(data).joined())
        return (file.resolve(form?["/CO"])?.items ?? []).map { boxes.contains($0.reference ?? 0) ? file.resolve(file.resolve($0)?["/T"])?.string ?? "?" : "not on a page" }
    }

    func testScriptsOfOtherProgramsSurviveAPageChange() throws {
        let file = try XCTUnwrap(PDFFile(Self.invoice())), n = try XCTUnwrap(FormEditor.widgets(Self.invoice()).first)[8]
        var node = try XCTUnwrap(file.object(n)?.node)
        let js = { (code: String) in PDFNode.dict([("/S", .raw("/JavaScript")), ("/JS", .raw("(\(code))"))]) }
        node.set("/AA", .dict([("/K", js("myCheck\\(\\);")), ("/Fo", js("app.beep\\(0\\);"))]))
        file.set(n, node)
        let doc = try XCTUnwrap(StudioDocument(data: XCTUnwrap(file.data()), name: "a.pdf"))
        try doc.insertBlankPage(at: 0)
        let out = try XCTUnwrap(PDFFile(XCTUnwrap(doc.pdfData()))), m = try XCTUnwrap(FormEditor.widgets(XCTUnwrap(doc.pdfData())).last { !$0.isEmpty })[8]
        let aa = out.resolve(out.object(m)?.node["/AA"])
        XCTAssertEqual(["/K", "/Fo"].map { out.resolve(out.resolve(aa?[$0])?["/JS"])?.string }, ["myCheck();", "app.beep(0);"])
    }

    func testTheBuilderShowsANewTotalAtOnce() async throws {
        let doc = try open()
        _ = await enter(doc, "quantity 1", "2")
        _ = await enter(doc, "price 1", "4")
        try await doc.changeField(field(doc, "total"), .init(name: "sum", rules: Self.total(.maximum, "quantity 1", "price 1")))
        _ = await doc.checkForm()
        XCTAssertEqual(value(doc, "sum"), "4.00")
        try await doc.changeField(field(doc, "price 1"), .init(name: "cost"))
        _ = await enter(doc, "cost", "9")
        XCTAssertEqual(value(doc, "sum"), "9.00")
        XCTAssertEqual(value(doc, "amount 1"), "18.00")
        // without the calculation it can be filled in
        try await doc.changeField(field(doc, "sum"), .init(rules: Self.two))
        _ = await doc.checkForm()
        XCTAssertFalse(widgets(doc, "sum")[0].isReadOnly)
        do { try await doc.changeField(field(doc, "cost"), .init(rules: Self.total(.sum, "amount 1"))); XCTFail("loop") } catch { XCTAssertEqual(error as? FormBuilderError, .calculationLoop) }
    }

    func testSettingsSaveOnlyWhatDiffers() async throws {
        let doc = try open(), all = await doc.formFields()
        for f in all { XCTAssertEqual(FormFieldDraft(f).change, FormFieldChange(), f.name) }
        var d = FormFieldDraft(try await field(doc, "quantity 2"))
        d.setOperation(.average)
        XCTAssertEqual(d.entry, .number)
        XCTAssertEqual(d.change.rules, FormRules(format: .number(decimals: 2)), "no fields yet")
        let names = d.possibleSources(all)
        XCTAssertEqual(names, ["total", "amount 1", "amount 2", "quantity 1", "price 1", "price 2", "name"], "not itself, not the date")
        d.setSource("price 1", true, of: names); d.setSource("amount 1", true, of: names); d.setSource("name", true, of: names); d.setSource("name", false, of: names)
        XCTAssertEqual(d.change.rules, Self.total(.average, "amount 1", "price 1"))
        d.minimum = "1,5"; d.maximum = "many"
        XCTAssertEqual(d.wrongLimit, "many")
        d.maximum = "1,250"
        XCTAssertEqual(d.change.rules.map { [$0.minimum, $0.maximum] }, [1.5, 1250])
        d.maximum = " "
        XCTAssertNil(d.wrongLimit)
        d.setEntry(.date)
        XCTAssertEqual(d.change.rules, FormRules(format: .date(pattern: "dd/mm/yyyy")))
        var q = FormFieldDraft(try await field(doc, "quantity 1"))
        q.maximum = ""
        XCTAssertEqual(q.change, FormFieldChange(rules: FormRules(format: .number(decimals: 0), minimum: 1)))
        q.setEntry(.text)
        XCTAssertEqual(q.change, FormFieldChange(rules: FormRules()))
    }

    func testAFieldInTwoPlaces() async throws {
        let e = try XCTUnwrap(FormEditor(Self.invoice()))
        let file = try XCTUnwrap(PDFFile(XCTUnwrap(e.data())))
        // "name" becomes a field with two boxes
        let boxes = try XCTUnwrap(FormEditor.widgets(XCTUnwrap(e.data())).first), n = boxes[4]
        var kid = try XCTUnwrap(file.object(n)?.node), parent = kid
        for k in ["/T", "/FT", "/AA"] { kid.remove(k) }
        for k in ["/Rect", "/Subtype", "/Type", "/P", "/F", "/AP"] { parent.remove(k) }
        kid.set("/Parent", file.reference(n))
        var second = kid
        second.set("/Rect", .array([200, 200, 280, 220].map { .raw("\($0)") }))
        let kids = [file.add(kid), file.add(second)]
        parent.set("/Kids", .array(kids))
        file.set(n, parent)
        var first = try XCTUnwrap(file.object(file.pages[0])?.node)
        first.set("/Annots", .array(boxes.enumerated().map { $0.offset == 4 ? kids[0] : file.reference($0.element) } + [kids[1]]))
        file.set(file.pages[0], first)
        let doc = try XCTUnwrap(StudioDocument(data: XCTUnwrap(file.data()), name: "two.pdf"))
        _ = await enter(doc, "quantity 1", "2")
        XCTAssertEqual(widgets(doc, "price 1").count, 2)
        widgets(doc, "price 1")[1].widgetStringValue = "3"
        _ = await doc.checkForm()
        XCTAssertEqual(widgets(doc, "price 1").map(\.widgetStringValue), ["3.00", "3.00"])
        XCTAssertEqual(value(doc, "total"), "6.00")
    }

    func testAProtectedFile() async throws {
        let plain = try Self.invoice()
        for kind in ["rc4-40", "rc4-128", "aes-128", "aes-256-r5", "aes-256"] {
            let protection = try XCTUnwrap(PDFProtection(data: Fixtures.data("encrypted/\(kind).pdf"), password: "user"))
            let protected = try XCTUnwrap(protection.protect(plain), kind)
            XCTAssertNil(FormEditor(protected), kind)
            XCTAssertEqual(FormEditor.scripts(protected, protection: protection), FormEditor.scripts(plain), kind)
            let doc = try XCTUnwrap(StudioDocument(data: protected, name: "p.pdf", password: "owner"), kind)
            _ = await enter(doc, "quantity 1", "2")
            _ = await enter(doc, "price 1", "3")
            XCTAssertEqual(value(doc, "total"), "6.00", kind)
        }
        XCTAssertFalse(FormEditor.scripts(plain) == FormEditor.Scripts())

        let restricted = try XCTUnwrap(PDFProtection(data: Fixtures.data("encrypted/restricted-aes-256.pdf"), password: "owner"))
        let data = try XCTUnwrap(restricted.protect(plain))
        let doc = try XCTUnwrap(StudioDocument(data: data, name: "p.pdf"))
        var problems = await doc.checkForm()
        XCTAssertEqual(problems, [], "it can't be filled in")
        XCTAssertTrue(doc.unlock(password: "owner"))
        problems = await doc.checkForm()
        XCTAssertEqual(problems.map(\.name), ["name"])
        XCTAssertTrue(widgets(doc, "total")[0].isReadOnly)
        XCTAssertFalse(widgets(doc, "name")[0].isReadOnly)
    }
}
