import PDFKit
import XCTest
@testable import PDFStudioKit

/// The form builder against what the web builder does (mobile/shared/form-builder.json).
final class FormBuilderTests: XCTestCase {
    private typealias JSON = [String: Any]
    private lazy var shared: JSON = try! JSONSerialization.jsonObject(with: Fixtures.data("form-builder.json")) as! JSON

    private func box(_ v: Any?) -> Box? { (v as? [String: Double]).map { Box(x: $0["x"]!, y: $0["y"]!, w: $0["w"]!, h: $0["h"]!) } }
    private func type(_ v: Any?) -> FormFieldType {
        switch v as? String { case "select": .dropdown; case "listbox": .list; case let s?: FormFieldType(rawValue: s)!; default: .text }
    }

    private func geometries(_ data: Data) throws -> [PageGeometry] {
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        return (0..<pdf.pageCount).map { PageGeometry(crop: pdf.page(at: $0)!.bounds(for: .cropBox), rotation: pdf.page(at: $0)!.rotation) }
    }

    private func boxes(_ data: Data) throws -> [FormFieldBox] { try XCTUnwrap(FormEditor(data)).boxes(geometries(data)) }

    /// As the web test writes them: without what is as usual.
    private func described(_ b: FormFieldBox) -> JSON {
        var d: JSON = ["type": b.type == .dropdown ? "select" : b.type == .list ? "listbox" : b.type.rawValue, "name": b.name]
        d["rect"] = [b.rect.x, b.rect.y, b.rect.w, b.rect.h].map { ($0 * 10 + 0.5).rounded(.down) / 10 }
        if b.page > 0 { d["page"] = b.page }
        if !b.label.isEmpty { d["label"] = b.label }
        for (k, v) in ["required": b.isRequired, "readOnly": b.isReadOnly, "border": b.hasBorder, "multiline": b.isMultiline, "comb": b.isComb, "signed": b.isSigned] where v { d[k] = true }
        if let m = b.maxLength { d["maxLen"] = m }
        if b.fontSize > 0 { d["fontSize"] = b.fontSize }
        if b.type == .dropdown || b.type == .list { d["options"] = zip(b.options, b.optionValues).map { $0 == $1 ? $0 as Any : [$1, $0] as Any } }
        if b.type == .radio { d["value"] = b.value }
        if let r = b.rules { d["rules"] = FormRulesTests.described(r) }
        if b.hasOwnScript { d["ownScript"] = true }
        return d
    }

    /// The scripts of a field as they are in the file, and the order of the calculations.
    private func scripts(_ data: Data) throws -> (fields: [String: [String: String]], order: [String]?) {
        let file = try XCTUnwrap(PDFFile(data)), form = file.resolve(file.object(file.root!)?.node["/AcroForm"])
        var out: [String: [String: String]] = [:], names: [Int: String] = [:]
        func walk(_ node: PDFNode, _ group: String) {
            guard let n = node.reference, let d = file.object(n)?.node else { return }
            let name = [group, file.resolve(d["/T"])?.string ?? ""].filter { !$0.isEmpty }.joined(separator: ".")
            names[n] = name
            for key in ["K", "F", "V", "C"] {
                guard out[name]?[key] == nil, let js = file.resolve(file.resolve(d["/AA"])?["/" + key])?["/JS"] else { continue }
                // the web test lists strings, not streams
                if let code = file.resolve(js)?.string { out[name, default: [:]][key] = code }
            }
            for kid in file.resolve(d["/Kids"])?.items ?? [] { walk(kid, name) }
        }
        for f in file.resolve(form?["/Fields"])?.items ?? [] { walk(f, "") }
        return (out, file.resolve(form?["/CO"])?.items?.map { $0.reference.flatMap { names[$0] } ?? "?" })
    }

    /// The rest of what the web test lists, from the file itself.
    private func stored(_ data: Data) throws -> [Int: JSON] {
        let file = try XCTUnwrap(PDFObjects(data))
        var out: [Int: JSON] = [:]
        for page in file.pages() ?? [] {
            guard case .array(let list)? = file.resolve(file.object(page)?.node["/Annots"]) else { continue }
            for n in list.compactMap(\.reference) {
                let d = try XCTUnwrap(file.object(n)?.node)
                var o: JSON = [:]
                if file.resolve(d["/Kids"]) == nil, d["/T"] != nil { o["one"] = true }
                if let r = file.resolve(file.resolve(d["/MK"])?["/R"])?.int, r != 0 { o["turned"] = r }
                if case .dict(let states)? = file.resolve(file.resolve(d["/AP"])?["/N"]), file.resolve(d["/AP"]) != nil, !states.contains(where: { $0.0 == "/BBox" }) {
                    o["states"] = states.map { PDFNode.decodedName($0.0) }.filter { $0 != "Off" }
                    XCTAssertEqual(states.count, 2)
                    XCTAssertTrue(states.allSatisfy { file.resolve($0.1)?["/BBox"] != nil })
                }
                if let shown = d["/AS"]?.text { o["shown"] = PDFNode.decodedName(shown) }
                out[n] = o
            }
        }
        return out
    }

    private func check(_ data: Data, _ expected: Any?, _ at: String) throws {
        let found = try boxes(data), more = try stored(data), code = try scripts(data).fields, wanted = try XCTUnwrap(expected as? [JSON], at)
        XCTAssertEqual(found.count, wanted.count, at)
        for (i, (b, w)) in zip(found, wanted).enumerated() {
            var w = w
            w["filled"] = nil
            var now = described(b).merging(more[b.id] ?? [:]) { a, _ in a }
            if b.type == .text, let own = code[b.name] { now["scripts"] = own }
            XCTAssertEqual(now as NSDictionary, w as NSDictionary, "\(at), field \(i)")
        }
    }

    func testDoesWhatTheWebBuilderDoes() throws {
        let sources = shared["sources"] as! [String: String]
        for c in shared["cases"] as! [JSON] {
            let name = c["name"] as! String
            var data = try XCTUnwrap(Data(base64Encoded: sources[c["source"] as! String]!))
            let pages = try geometries(data)
            try check(data, c["start"], "\(name): start")
            for (i, step) in (c["steps"] as! [JSON]).enumerated() {
                let at = "\(name), step \(i + 1)", now = try boxes(data), editor = try XCTUnwrap(FormEditor(data))
                var made: Int?
                do {
                    if let a = step["add"] as? JSON {
                        made = try editor.add(NewFormField(page: 0, rect: box(a["rect"])!, type: type(a["type"]), name: a["name"] as! String, label: a["label"] as? String ?? "",
                                                           value: a["value"] as? String, group: a["group"] as? String, options: a["options"] as? [String] ?? []), pages[0])
                    } else if let n = step["change"] as? Int, let s = step["set"] as? JSON {
                        let b = n < now.count ? now[n] : nil
                        made = b?.id
                        try editor.change(b?.id ?? 99999, FormFieldChange(
                            rect: box(s["rect"]), name: s["name"] as? String, label: s["label"] as? String, isRequired: s["required"] as? Bool, isReadOnly: s["readOnly"] as? Bool, hasBorder: s["border"] as? Bool,
                            isMultiline: s["multiline"] as? Bool, maxLength: s["maxLen"].map { $0 as? Int ?? 0 }, fontSize: s["fontSize"] as? Double, options: s["options"] as? [String], value: s["value"] as? String, rules: (s["rules"] as? JSON).map(FormRulesTests.rules)), pages[b?.page ?? 0])
                    } else if let n = step["copy"] as? Int {
                        made = try editor.copy(now[n].id, page: now[n].page, rect: box(step["rect"])!, pages[now[n].page])
                    } else if let n = step["remove"] as? Int { try editor.remove(now[n].id) }
                } catch let e as FormBuilderError {
                    let codes: [FormBuilderError: String] = [.emptyName: "name-empty", .nameTaken: "name-taken", .emptyValue: "value-empty", .valueTaken: "value-taken", .noOptions: "no-options", .signed: "signed", .notFound: "not-found", .limits: "min-max", .calculationLoop: "calc-loop"]
                    XCTAssertEqual(codes[e], step["error"] as? String, at)
                    continue
                }
                XCTAssertNil(step["error"], at)
                data = try XCTUnwrap(editor.data())
                try check(data, step["fields"], at)
                XCTAssertEqual(try scripts(data).order, step["order"] as? [String], at)
                if let made { XCTAssertEqual(try boxes(data).firstIndex { $0.id == made }, step["at"] as? Int, at) }
                XCTAssertNotNil(PDFDocument(data: data), at)
            }
        }
    }

    func testHelpWithDrawing() {
        let words = (shared["words"] as! [JSON]).map { TextWord(text: $0["str"] as! String, box: box($0["rect"])!) }
        for l in shared["labels"] as! [JSON] { XCTAssertEqual(FormDrawing.nearbyLabel(words, box(l["box"])!, type(l["type"])), l["label"] as? String, "\(l)") }
        for s in shared["snaps"] as! [JSON] {
            let others = (s["others"] as! [Any]).map { box($0)! }
            XCTAssertEqual(FormDrawing.snap(box(s["box"])!, to: others, tolerance: s["tolerance"] as! Double, resize: s["resize"] as! Bool), box(s["to"]), "\(s)")
        }
    }
}

/// Changing the form of an open document: filled values, undo and saved copies.
@MainActor final class FormBuilderDocumentTests: XCTestCase {
    private func open(_ name: String = "built-form.pdf") throws -> StudioDocument { try XCTUnwrap(StudioDocument(data: Fixtures.data(name), name: name)) }
    private func widgets(_ doc: StudioDocument, _ name: String) -> [PDFAnnotation] {
        (0..<doc.pageCount).flatMap { doc.pdf.page(at: $0)!.annotations }.filter { $0.type == "Widget" && $0.fieldName == name }
    }
    private func field(_ doc: StudioDocument, _ name: String, _ i: Int = 0) async throws -> FormFieldBox {
        let found = await doc.formFields().filter { $0.name == name }
        return try XCTUnwrap(found.indices.contains(i) ? found[i] : nil, name)
    }
    private func saved(_ doc: StudioDocument) throws -> StudioDocument { try XCTUnwrap(StudioDocument(data: XCTUnwrap(doc.pdfData()), name: "saved.pdf")) }

    func testWhatIsFilledInStays() async throws {
        let doc = try open()
        widgets(doc, "Full name")[0].widgetStringValue = "Asha Rao"
        widgets(doc, "address.country")[0].widgetStringValue = "Oman"
        widgets(doc, "Choice")[1].buttonWidgetState = .onState
        widgets(doc, "I agree to the terms")[0].buttonWidgetState = .onState

        try await doc.changeField(field(doc, "Full name"), FormFieldChange(name: "applicant.name"))
        try await doc.changeField(field(doc, "Choice"), FormFieldChange(name: "Mode", value: "At home"))
        try await doc.changeField(field(doc, "I agree to the terms"), FormFieldChange(name: "agree"))
        XCTAssertEqual(widgets(doc, "applicant.name").first?.widgetStringValue, "Asha Rao")
        XCTAssertEqual(widgets(doc, "Mode").map(\.buttonWidgetState), [.offState, .onState])
        XCTAssertEqual(widgets(doc, "agree").first?.buttonWidgetState, .onState)

        // a choice that is gone is cleared, and comes back with undo
        try await doc.changeField(field(doc, "address.country"), FormFieldChange(options: ["India", "Nepal"]))
        XCTAssertEqual(widgets(doc, "address.country")[0].widgetStringValue ?? "", "")
        widgets(doc, "applicant.name")[0].widgetStringValue = "Asha R."
        doc.undo()
        XCTAssertEqual(widgets(doc, "address.country")[0].widgetStringValue, "Oman")
        XCTAssertEqual(widgets(doc, "applicant.name")[0].widgetStringValue, "Asha R.")
        doc.redo()
        XCTAssertEqual(widgets(doc, "address.country")[0].widgetStringValue ?? "", "")
        for _ in 0..<4 { doc.undo() }
        XCTAssertFalse(doc.canUndo)
        XCTAssertEqual(widgets(doc, "Full name")[0].widgetStringValue, "Asha R.")
        XCTAssertEqual(widgets(doc, "Choice").map(\.buttonWidgetState), [.offState, .onState])
        for _ in 0..<4 { doc.redo() }

        let back = try saved(doc)
        XCTAssertEqual(widgets(back, "applicant.name").first?.widgetStringValue, "Asha R.")
        XCTAssertEqual(widgets(back, "Mode").map(\.buttonWidgetState), [.offState, .onState])
        XCTAssertEqual(widgets(back, "agree").first?.buttonWidgetState, .onState)
    }

    func testAFormFromNothing() async throws {
        let doc = try XCTUnwrap(StudioDocument(data: Fixtures.pdf(pages: 2, rotation: 90), name: "a.pdf"))
        let note = Annotation(page: 0, kind: .rect, color: "#ff0000", rect: Box(x: 10, y: 10, w: 40, h: 40), author: "A")
        doc.add(note)
        let new: [NewFormField] = [
            .init(page: 0, rect: Box(x: 40, y: 100, w: 180, h: 22), type: .text, name: "Full name", label: "Full name"),
            .init(page: 0, rect: Box(x: 40, y: 140, w: 14, h: 14), type: .checkbox, name: "agree"),
            .init(page: 0, rect: Box(x: 40, y: 170, w: 14, h: 14), type: .radio, name: "Mode", value: "Online"),
            .init(page: 0, rect: Box(x: 40, y: 190, w: 14, h: 14), type: .radio, name: "Mode", value: "हाँ", group: "Mode"),
            .init(page: 1, rect: Box(x: 40, y: 100, w: 160, h: 22), type: .dropdown, name: "Country", options: ["India", "भारत"]),
            .init(page: 1, rect: Box(x: 40, y: 200, w: 180, h: 48), type: .signature, name: "Sign"),
        ]
        for f in new {
            let made = try await doc.addField(f)
            XCTAssertEqual(made.rect.x, f.rect.x, accuracy: 0.1)
            XCTAssertEqual(made.rect.h, f.rect.h, accuracy: 0.1)
            XCTAssertEqual(made.type, f.type)
        }
        XCTAssertEqual(doc.annotations.map(\.id), [note.id])
        widgets(doc, "Full name")[0].widgetStringValue = "Asha Rao"
        widgets(doc, "agree")[0].buttonWidgetState = .onState
        widgets(doc, "Mode")[1].buttonWidgetState = .onState
        widgets(doc, "Country")[0].widgetStringValue = "India"

        let out = try XCTUnwrap(doc.pdfData())
        if let to = ProcessInfo.processInfo.environment["FORM_OUT"] { try out.write(to: URL(fileURLWithPath: to)) }
        let back = try XCTUnwrap(StudioDocument(data: out, name: "b.pdf"))
        let fields = await back.formFields()
        XCTAssertEqual(fields.map(\.type), new.map(\.type))
        XCTAssertEqual(fields.filter { $0.type == .radio }.map(\.value), ["Online", "हाँ"])
        XCTAssertEqual(widgets(back, "Mode").map(\.buttonWidgetState), [.offState, .onState])
        XCTAssertEqual(widgets(back, "agree").first?.buttonWidgetState, .onState)
        XCTAssertEqual(widgets(back, "Full name").first?.widgetStringValue, "Asha Rao")
        // the drawings of buttons made here are in the saved copy too
        let file = try XCTUnwrap(PDFObjects(out))
        for n in FormEditor.widgets(out).joined() {
            let node = try XCTUnwrap(file.object(n)?.node)
            guard node["/AS"] != nil, case .dict(let looks)? = file.resolve(file.resolve(node["/AP"])?["/N"]) else { continue }
            XCTAssertEqual(looks.count, 2)
        }
    }

    func testTogetherWithPageAndTextChanges() async throws {
        let doc = try open()
        widgets(doc, "Full name")[0].widgetStringValue = "Asha Rao"
        widgets(doc, "Choice")[0].buttonWidgetState = .onState
        try doc.insertBlankPage(at: 0)
        let first = try await field(doc, "Full name")
        XCTAssertEqual(first.page, 1)
        try await doc.changeField(first, FormFieldChange(name: "Name", hasBorder: false))
        try await doc.addField(.init(page: 0, rect: Box(x: 40, y: 40, w: 14, h: 14), type: .checkbox, name: "new"))
        widgets(doc, "new")[0].buttonWidgetState = .onState
        XCTAssertEqual(widgets(doc, "Name").first?.widgetStringValue, "Asha Rao")
        XCTAssertEqual(widgets(doc, "Choice").map(\.buttonWidgetState), [.onState, .offState])
        let line = await doc.textLines(page: 1).first
        if let line { try await doc.replaceText(page: 1, line: line, with: "New") }
        XCTAssertEqual(widgets(doc, "new").first?.buttonWidgetState, .onState)
        let copy = try await doc.copyField(field(doc, "Choice", 1), to: Box(x: 300, y: 300, w: 14, h: 14))
        XCTAssertEqual(copy.name, "Choice")
        try await doc.removeField(field(doc, "Name"))
        let back = try saved(doc)
        XCTAssertEqual(widgets(back, "Choice").map(\.buttonWidgetState), [.onState, .offState, .offState])
        XCTAssertEqual(widgets(back, "new").first?.buttonWidgetState, .onState)
        XCTAssertTrue(widgets(back, "Name").isEmpty)
        while doc.canUndo { doc.undo() }
        XCTAssertEqual(widgets(doc, "Full name").first?.widgetStringValue, "Asha Rao")
        XCTAssertEqual(doc.pageCount, try open().pageCount)
    }

    /// PDFKit alone leaves the boxes out of the form.
    func testSavedAfterAPageChange() async throws {
        let doc = try open()
        let before = await doc.formFields()
        try doc.insertBlankPage(at: 0)
        widgets(doc, "Choice")[1].buttonWidgetState = .onState
        let out = try XCTUnwrap(doc.pdfData()), g = (0..<2).map { doc.geometry(page: $0) }
        let editor = try XCTUnwrap(FormEditor(out))
        XCTAssertFalse(editor.isRepaired)
        XCTAssertEqual(editor.boxes(g).map(\.name), before.map(\.name))
        XCTAssertEqual(editor.boxes(g).map(\.value), before.map(\.value))
        XCTAssertEqual(try widgets(saved(doc), "Choice").map(\.buttonWidgetState), [.offState, .onState])
        XCTAssertEqual(try widgets(saved(doc), "address.country").count, 1)
    }

    /// PDFKit 26 saves a group of buttons without the list of their values and with its flags only on the boxes.
    func testWhatPDFKit26LeavesOutOfAGroupOfButtons() throws {
        let page = PageGeometry(crop: CGRect(x: 0, y: 0, width: 300, height: 400), rotation: 0), first = try XCTUnwrap(FormEditor(Fixtures.pdf(pages: 1)))
        let values = ["Online", "हाँ", "Later"]
        for (i, v) in values.enumerated() {
            _ = try first.add(.init(page: 0, rect: Box(x: 40, y: 100 + 30 * Double(i), w: 14, h: 14), type: .radio, name: "Mode", value: v, group: i == 0 ? nil : "Mode"), page)
        }
        let original = try XCTUnwrap(first.data())
        XCTAssertEqual(FormEditor.repaired(original, original: original), original)
        let file = try XCTUnwrap(PDFFile(original))
        for box in try XCTUnwrap(FormEditor.widgets(original).first) {
            var node = try XCTUnwrap(file.object(box)?.node)
            let group = try XCTUnwrap(node["/Parent"]?.reference)
            node.set("/Ff", .raw("32768"))
            file.set(box, node)
            node = try XCTUnwrap(file.object(group)?.node)
            node.remove("/Ff")
            node.remove("/Opt")
            file.set(group, node)
        }
        let saved = try XCTUnwrap(file.data())
        XCTAssertNotEqual(FormEditor(saved)?.boxes([page]).map(\.value), values)
        let boxes = FormEditor(FormEditor.repaired(saved, original: original))?.boxes([page])
        XCTAssertEqual(boxes?.map(\.value), values)
        XCTAssertEqual(boxes?.map(\.type), [.radio, .radio, .radio])
    }

    func testRules() async throws {
        let doc = try open()
        let a = try await field(doc, "Full name")
        do { try await doc.changeField(a, FormFieldChange(name: "address")); XCTFail("taken") } catch { XCTAssertEqual(error as? FormBuilderError, .nameTaken) }
        XCTAssertFalse(doc.canUndo)
        XCTAssertTrue(doc.canBuildForm)
        XCTAssertEqual(FormDrawing.box(.text, from: Pt(x: 390, y: 5), to: Pt(x: 391, y: 5), page: CGSize(width: 400, height: 300)), Box(x: 220, y: 0, w: 180, h: 22))
        XCTAssertEqual(FormDrawing.placeForCopy(Box(x: 10, y: 270, w: 50, h: 20), page: CGSize(width: 400, height: 300)).y, 242)
    }
}
