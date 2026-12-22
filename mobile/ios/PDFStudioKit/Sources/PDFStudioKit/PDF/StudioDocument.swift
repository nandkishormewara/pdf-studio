import Combine
import Foundation
import PDFKit

/// An open document plus its editable annotations.
///
/// The annotation list (the shared JSON model) is the source of truth. Every model annotation is
/// mirrored by a live PDFKit annotation on its page, so PDFKit handles drawing, zooming and
/// hit-testing, and `pdfData()` writes real, editable PDF annotations.
@MainActor
public final class StudioDocument: ObservableObject {
    public enum SaveMode { case editable, flattened }

    public let pdf: PDFDocument
    public let name: String
    @Published public private(set) var annotations: [Annotation] = []
    @Published public var selectedID: String?
    /// Number of annotations found in the file when it was opened.
    public private(set) var importedCount = 0
    /// Goes up whenever pages are added, removed, moved or turned (including undo), so viewers can lay out again.
    @Published public private(set) var pagesVersion = 0

    /// Pages in order, with how far each is turned. PDFKit's page objects are kept, so undo puts back the same page
    /// with its text, links and form fields.
    private struct PageState: Equatable {
        let page: PDFPage
        let rotation: Int
        static func == (a: PageState, b: PageState) -> Bool { a.page === b.page && a.rotation == b.rotation }
    }
    private struct Snapshot {
        let annotations: [Annotation]
        let pages: [PageState]
    }
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    /// Files whose pages were inserted here: a PDFPage needs its document alive.
    private var sources: [PDFDocument] = []
    private var live: [String: PDFAnnotation] = [:]
    private static let historyLimit = 200

    public var canUndo: Bool { !past.isEmpty }
    public var canRedo: Bool { !future.isEmpty }
    public var pageCount: Int { pdf.pageCount }

    public init?(data: Data, name: String) {
        guard let pdf = PDFDocument(data: data) else { return nil }
        self.pdf = pdf
        self.name = name
        importExisting(names: AnnotationNames(data: data))
    }

    public convenience init?(url: URL) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(data: data, name: url.lastPathComponent)
    }

    public func geometry(page index: Int) -> PageGeometry {
        guard let page = pdf.page(at: index) else { return PageGeometry(crop: .zero, rotation: 0) }
        return PageGeometry(crop: page.bounds(for: .cropBox), rotation: page.rotation)
    }

    public func annotation(id: String) -> Annotation? { annotations.first { $0.id == id } }

    /// Finds the model annotation behind a PDFKit annotation (e.g. from a hit test).
    public func id(of pdfAnnotation: PDFAnnotation) -> String? {
        live.first { $0.value === pdfAnnotation }?.key
    }

    // MARK: - Editing

    public func add(_ a: Annotation) {
        commit(annotations + [a])
        selectedID = a.id
    }

    public func update(_ id: String, live isLive: Bool = false, _ change: (inout Annotation) -> Void) {
        let next = annotations.map { a -> Annotation in
            guard a.id == id else { return a }
            var c = a
            change(&c)
            c.modifiedAt = Annotation.now()
            return c
        }
        if isLive { apply(next) } else { commit(next) }
    }

    public func remove(_ id: String) {
        commit(annotations.filter { $0.id != id })
        if selectedID == id { selectedID = nil }
    }

    /// Call before a series of `update(..., live: true)` calls (e.g. a drag) so it undoes in one step.
    public func checkpoint() {
        past.append(snapshot)
        if past.count > Self.historyLimit { past.removeFirst() }
        future.removeAll()
    }

    public func undo() {
        guard let prev = past.popLast() else { return }
        future.insert(snapshot, at: 0)
        restore(prev)
    }

    public func redo() {
        guard !future.isEmpty else { return }
        let next = future.removeFirst()
        past.append(snapshot)
        restore(next)
    }

    private var snapshot: Snapshot { Snapshot(annotations: annotations, pages: pageStates) }

    private var pageStates: [PageState] {
        (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }.map { PageState(page: $0, rotation: $0.rotation) }
    }

    private func restore(_ s: Snapshot) {
        if s.pages != pageStates { setPages(s.pages) }
        apply(s.annotations)
    }

    /// Makes the document's pages match `target`. Marks are taken off first; `apply` puts them back.
    private func setPages(_ target: [PageState]) {
        for (_, annot) in live { annot.page?.removeAnnotation(annot) }
        live.removeAll()
        // Insert before removing, so the document is never empty.
        for (i, state) in target.enumerated() {
            if state.page.rotation != state.rotation { state.page.rotation = state.rotation }
            if pdf.page(at: i) === state.page { continue }
            let at = (0..<pdf.pageCount).first { pdf.page(at: $0) === state.page }
            if let at { pdf.removePage(at: at) }
            pdf.insert(state.page, at: i)
        }
        while pdf.pageCount > target.count { pdf.removePage(at: pdf.pageCount - 1) }
        pagesVersion += 1
    }

    // MARK: - Pages

    /// Rotates, deletes and moves pages in one undoable step. Marks follow their page.
    public func editPages(_ ops: [PageOp]) throws {
        let current = pageStates
        let result = try PageEdits.apply(ops, geometries: current.indices.map { geometry(page: $0) }, annotations: annotations)
        let target = result.pages.map { PageState(page: current[$0.source].page, rotation: $0.geometry.rotation) }
        guard target != current else { return }
        checkpoint()
        setPages(target)
        apply(result.annotations)
    }

    /// Adds an empty page at `index` (the size of the page before it, or of the first page). Undoable.
    public func insertBlankPage(at index: Int) throws {
        guard (0...pdf.pageCount).contains(index) else { throw PageEditError.noSuchPage(index) }
        let size = geometry(page: max(0, index - 1)).size
        let page = PDFPage()
        page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
        page.setBounds(CGRect(origin: .zero, size: size), for: .cropBox)
        insert([page], marks: [], at: index)
    }

    /// Inserts every page of another PDF at `index`, with its editable marks. Undoable. Returns the number of pages.
    @discardableResult
    public func insertPages(from data: Data, at index: Int) throws -> Int {
        guard (0...pdf.pageCount).contains(index) else { throw PageEditError.noSuchPage(index) }
        guard let other = StudioDocument(data: data, name: "insert.pdf"), !other.pdf.isLocked, other.pageCount > 0 else {
            throw PageEditError.unreadable
        }
        let marks = other.annotations
        for (_, annot) in other.live { annot.page?.removeAnnotation(annot) }
        sources.append(other.pdf)
        // the same file can be inserted twice: its marks then need ids of their own
        let used = Set(annotations.map(\.id))
        insert((0..<other.pageCount).compactMap { other.pdf.page(at: $0)?.copy() as? PDFPage }, marks: marks.map { a in
            var a = a
            if used.contains(a.id) { a.id = Annotation.newID() }
            return a
        }, at: index)
        return other.pageCount
    }

    private func insert(_ pages: [PDFPage], marks: [Annotation], at index: Int) {
        var target = pageStates
        target.insert(contentsOf: pages.map { PageState(page: $0, rotation: $0.rotation) }, at: index)
        let shifted = annotations.map { a in var a = a; if a.page >= index { a.page += pages.count }; return a }
        let added = marks.map { a in var a = a; a.page += index; return a }
        checkpoint()
        setPages(target)
        apply(shifted + added)
    }

    /// A new PDF with only `pages` (0-based, in the given order) and their marks. This document is not changed.
    public func extractPages(_ pages: [Int]) throws -> Data {
        guard !pages.isEmpty else { throw PageEditError.lastPage }
        for p in pages where !(0..<pdf.pageCount).contains(p) { throw PageEditError.noSuchPage(p) }
        guard let data = pdfData(), let copy = StudioDocument(data: data, name: name) else { throw PageEditError.unreadable }
        let all = copy.pageStates
        var seen = Set<Int>()
        let order = pages.filter { seen.insert($0).inserted }
        let marks = order.enumerated().flatMap { new, old in
            copy.annotations.filter { $0.page == old }.map { a in var a = a; a.page = new; return a }
        }
        copy.setPages(order.map { all[$0] })
        copy.apply(marks)
        guard let out = copy.pdfData() else { throw PageEditError.unreadable }
        return out
    }

    private func commit(_ next: [Annotation]) {
        checkpoint()
        apply(next)
    }

    /// Makes PDFKit's annotations match `next`, touching only what changed.
    private func apply(_ next: [Annotation]) {
        let old = Dictionary(uniqueKeysWithValues: annotations.map { ($0.id, $0) })
        let keep = Set(next.map(\.id))
        for (id, annot) in live where !keep.contains(id) {
            annot.page?.removeAnnotation(annot)
            live[id] = nil
        }
        for a in next where old[a.id] != a || live[a.id] == nil {
            live[a.id]?.page?.removeAnnotation(live[a.id]!)
            materialize(a)
        }
        annotations = next
        if let s = selectedID, !keep.contains(s) { selectedID = nil }
    }

    private func materialize(_ a: Annotation) {
        guard let page = pdf.page(at: a.page) else { return }
        let annot = AnnotationBridge.makePDFAnnotation(a, geometry: geometry(page: a.page))
        page.addAnnotation(annot)
        live[a.id] = annot
    }

    // MARK: - Import / export

    /// Moves annotations we can edit from the file into the model (like the web SDK).
    private func importExisting(names: AnnotationNames) {
        var names = names
        var found: [Annotation] = []
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i) else { continue }
            let g = geometry(page: i)
            for annot in page.annotations where annot.type != "Popup" {
                // PDFKit before 27 drops /NM on read: put back the id the file has, so marks keep matching
                // the web, Android and XFDF copies.
                if annot.value(forAnnotationKey: .name) == nil,
                   let nm = (annot.value(forAnnotationKey: AnnotationBridge.nameCopyKey) as? String) ?? names.name(for: annot, page: i) {
                    annot.setValue(nm, forAnnotationKey: .name)
                }
                guard let a = AnnotationBridge.annotation(from: annot, page: i, geometry: g) else { continue }
                // A popup can share its parent's keys; never import the same annotation twice.
                if found.contains(where: { $0.id == a.id }) { page.removeAnnotation(annot); continue }
                page.removeAnnotation(annot)
                if let popup = annot.popup { page.removeAnnotation(popup) }
                found.append(a)
            }
        }
        importedCount = found.count
        for a in found { materialize(a) }
        annotations = found
    }

    public func exportJSON() throws -> Data {
        try AnnotationFile(file: name, annotations: annotations).encoded()
    }

    /// Adds annotations from a PDF Studio JSON file (skipping ids that already exist). Returns how many were added.
    @discardableResult
    public func importJSON(_ data: Data) throws -> Int {
        let file = try AnnotationFile.decode(data)
        let existing = Set(annotations.map(\.id))
        let fresh = file.annotations.filter { !existing.contains($0.id) && $0.page < pdf.pageCount }
        if !fresh.isEmpty { commit(annotations + fresh) }
        return fresh.count
    }

    /// Merges an XFDF document (e.g. reviewer markup from Apryse WebViewer or Acrobat):
    /// adds new annotations, replaces ones with the same id, applies `<delete>` and fills form fields.
    ///
    /// Merges are not undoable by default: they represent markup that came with the document.
    @discardableResult
    public func mergeXFDF(_ xml: String, undoable: Bool = false) throws -> XFDFImport {
        let pageCount = pdf.pageCount
        let geometries = (0..<pageCount).map { geometry(page: $0) }
        let result = try XFDF.parse(xml) { $0 >= 0 && $0 < pageCount ? geometries[$0] : nil }
        let deleted = Set(result.deletedIDs)
        var next = annotations.filter { !deleted.contains($0.id) }
        var fromFile = Set(next.map(\.id))
        for a in result.annotations {
            let i = next.firstIndex(where: { $0.id == a.id }) ?? next.firstIndex(where: { fromFile.contains($0.id) && XFDF.sameMark($0, a) })
            if let i { fromFile.remove(next[i].id); next[i] = a } else { next.append(a) }
        }
        if undoable { commit(next) } else { apply(next) }
        fillFormFields(result.fields)
        return result
    }

    /// All annotations (and optionally form values) as XFDF.
    public func exportXFDF(fields: [String: [String]] = [:]) -> String {
        let pageCount = pdf.pageCount
        let geometries = (0..<pageCount).map { geometry(page: $0) }
        return XFDF.export(annotations, geometry: { $0 >= 0 && $0 < pageCount ? geometries[$0] : nil }, fields: fields)
    }

    private func fillFormFields(_ fields: [String: [String]]) {
        guard !fields.isEmpty else { return }
        for i in 0..<pdf.pageCount {
            for w in pdf.page(at: i)?.annotations ?? [] where w.type == "Widget" {
                guard let name = w.fieldName, let value = fields[name]?.first else { continue }
                switch w.widgetFieldType {
                case .button:
                    let on = value == w.buttonWidgetStateString || ["On", "Yes", "true", "1"].contains(value)
                    w.buttonWidgetState = on ? .onState : .offState
                default:
                    w.widgetStringValue = value
                }
            }
        }
    }

    /// The document with annotations, either as editable PDF annotations or burned into the pages.
    public func pdfData(_ mode: SaveMode = .editable) -> Data? {
        pdfData(mode, redactionMarks: mode == .editable)
    }

    private func pdfData(_ mode: SaveMode, redactionMarks: Bool) -> Data? {
        for a in annotations {
            if let annot = live[a.id] { AnnotationBridge.attachJSON(a, to: annot) }
        }
        // Redaction marks are instructions, never page content: keep them out of flattened output.
        let marks = !redactionMarks ? annotations.filter { $0.kind == .redact }.compactMap { a in live[a.id].map { (a.page, $0) } } : []
        for (_, annot) in marks { annot.page?.removeAnnotation(annot) }
        defer { for (page, annot) in marks { pdf.page(at: page)?.addAnnotation(annot) } }
        switch mode {
        case .editable:
            return pdf.dataRepresentation().map(AnnotationNames.restoringNames(in:))
        case .flattened:
            // PDFKit's burn-in never calls our `draw`: it drops stamp-type marks and redraws free text from its own
            // contents. So the marks we draw ourselves are taken out, the rest is burned in by PDFKit, and each page
            // that had our marks is rebuilt with Core Graphics: its flattened content, then our marks on top.
            let drawn: [(PDFPage, StudioDrawnAnnotation)] = annotations.compactMap { a in
                guard let annot = live[a.id] as? StudioDrawnAnnotation, let page = annot.page else { return nil }
                return (page, annot)
            }
            for (page, annot) in drawn { page.removeAnnotation(annot) }
            defer { for (page, annot) in drawn { page.addAnnotation(annot) } }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pdf")
            defer { try? FileManager.default.removeItem(at: url) }
            guard pdf.write(to: url, withOptions: [.burnInAnnotationsOption: true]), let burned = try? Data(contentsOf: url) else { return nil }
            if drawn.isEmpty { return burned }
            return Self.drawing(drawn.map { (pdf.index(for: $0.0), $0.1) }, onto: burned)
        }
    }

    /// [flattened] with each mark drawn into its page (0-based index). Pages without marks are left as they are.
    private static func drawing(_ marks: [(Int, StudioDrawnAnnotation)], onto flattened: Data) -> Data? {
        guard let out = PDFDocument(data: flattened),
              let provider = CGDataProvider(data: flattened as CFData), let source = CGPDFDocument(provider) else { return nil }
        for (index, group) in Dictionary(grouping: marks, by: { $0.0 }) {
            guard let cgPage = source.page(at: index + 1), let old = out.page(at: index) else { continue }
            var media = cgPage.getBoxRect(.mediaBox)
            let buffer = NSMutableData()
            guard let consumer = CGDataConsumer(data: buffer), let ctx = CGContext(consumer: consumer, mediaBox: &media, nil) else { return nil }
            ctx.beginPDFPage(nil)
            ctx.drawPDFPage(cgPage)
            for (_, annot) in group {
                annot.drawsInUserSpace = true
                annot.draw(with: .mediaBox, in: ctx)
                annot.drawsInUserSpace = false
            }
            ctx.endPDFPage()
            ctx.closePDF()
            guard let page = PDFDocument(data: buffer as Data)?.page(at: 0) else { return nil }
            // keep what the page box, rotation and remaining annotations (links) were
            for box in [PDFDisplayBox.cropBox, .bleedBox, .trimBox, .artBox] { page.setBounds(old.bounds(for: box), for: box) }
            page.rotation = old.rotation
            for a in old.annotations { old.removeAnnotation(a); page.addAnnotation(a) }
            out.removePage(at: index)
            out.insert(page, at: index)
        }
        return out.dataRepresentation()
    }


    // MARK: - Redaction (server)

    /// Redaction marks that `applyRedactions` sends to the server.
    public var redactionMarks: [Annotation] { annotations.filter { $0.kind == .redact && $0.rect != nil } }

    /// The marks as the server's `regions`: one entry per page (in order of first mark), rectangles in PDF user space
    /// `[x1, y1, x2, y2]`, and a mark's `text` (e.g. from search) as text to remove near its rectangle. Same as the web.
    public func redactionRegions() -> [PDFStudioServer.RedactRegion] {
        var regions: [PDFStudioServer.RedactRegion] = []
        for m in redactionMarks {
            guard let rect = m.rect else { continue }
            let r = geometry(page: m.page).toPDF(rect)
            let box = [Double(r.minX), Double(r.minY), Double(r.maxX), Double(r.maxY)]
            var region = regions.first { $0.page == m.page } ?? PDFStudioServer.RedactRegion(page: m.page, rects: [])
            region.rects.append(box)
            if let t = m.text, !t.isEmpty { region.texts.append(.init(text: t, near: box)) }
            if let i = regions.firstIndex(where: { $0.page == m.page }) { regions[i] = region } else { regions.append(region) }
        }
        return regions
    }

    /// Sends the document (every other annotation kept as editable annotations, form values included) with its
    /// redaction marks to a PDF Studio server's `/redact`, and opens the result: content under the marks is
    /// removed for good, and with `sanitize` hidden information (metadata, scripts, attachments…) is cleaned too.
    /// This document is left unchanged; the returned one (named "…-redacted.pdf") is what to save or share.
    public func applyRedactions(using server: PDFStudioServer, sanitize: Bool = true,
                                ocrLanguages: [String] = []) async throws -> (document: StudioDocument, report: PDFStudioServer.RedactReport) {
        let regions = redactionRegions()
        guard !regions.isEmpty else { throw PDFStudioServerError(message: "There are no redaction marks to apply.") }
        guard let upload = pdfData(.editable, redactionMarks: false) else { throw PDFStudioServerError(message: "Couldn't write the document.") }
        let result = try await server.redact(pdf: upload, regions: regions, sanitize: sanitize, ocrLanguages: ocrLanguages)
        let base = name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
        guard let doc = StudioDocument(data: result.pdf, name: base + "-redacted.pdf") else {
            throw PDFStudioServerError(message: "The server returned a PDF that couldn't be opened.")
        }
        return (doc, result.report)
    }
}
