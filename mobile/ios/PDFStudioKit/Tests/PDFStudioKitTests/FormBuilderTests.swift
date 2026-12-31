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
        return d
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
        let found = try boxes(data), more = try stored(data), wanted = try XCTUnwrap(expected as? [JSON], at)
        XCTAssertEqual(found.count, wanted.count, at)
        for (i, (b, w)) in zip(found, wanted).enumerated() {
            var w = w
            w["filled"] = nil
            let now = described(b).merging(more[b.id] ?? [:]) { a, _ in a }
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
                            isMultiline: s["multiline"] as? Bool, maxLength: s["maxLen"].map { $0 as? Int ?? 0 }, fontSize: s["fontSize"] as? Double, options: s["options"] as? [String], value: s["value"] as? String), pages[b?.page ?? 0])
                    } else if let n = step["copy"] as? Int {
                        made = try editor.copy(now[n].id, page: now[n].page, rect: box(step["rect"])!, pages[now[n].page])
                    } else if let n = step["remove"] as? Int { try editor.remove(now[n].id) }
                } catch let e as FormBuilderError {
                    let codes: [FormBuilderError: String] = [.emptyName: "name-empty", .nameTaken: "name-taken", .emptyValue: "value-empty", .valueTaken: "value-taken", .noOptions: "no-options", .signed: "signed", .notFound: "not-found"]
                    XCTAssertEqual(codes[e], step["error"] as? String, at)
                    continue
                }
                XCTAssertNil(step["error"], at)
                data = try XCTUnwrap(editor.data())
                try check(data, step["fields"], at)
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
