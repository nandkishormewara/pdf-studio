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

    /// The open document. For a protected file, an unprotected copy in memory once it is unlocked.
    public private(set) var pdf: PDFDocument
    public let name: String
    @Published public private(set) var annotations: [Annotation] = []
    @Published public var selectedID: String?
    /// Number of annotations found in the file when it was opened.
    public private(set) var importedCount = 0
    /// True for a password-protected file until `unlock` is called with one of its passwords.
    @Published public private(set) var isLocked = false
    /// What the owner of a protected file allows; everything for other files.
    @Published public private(set) var permissions = PDFPermissions()
    /// Goes up whenever pages are added, removed, moved or turned (including undo), so viewers can lay out again.
    @Published public private(set) var pagesVersion = 0
    /// Set while the document is one that several people have open (`openShared`), and after that has ended.
    @Published public internal(set) var sharing: Sharing?
    private(set) var session: SharedSession?
    private var form: SharedForm?
    private var formTimer: Timer?
    /// What is missing or wrong in the form, in the order of the document: required fields that are empty, and entries
    /// that don't follow the rules of their field. Kept up to date while the form is filled in.
    @Published public private(set) var formProblems: [FormProblem] = []
    /// Something was entered since the document was opened.
    @Published public private(set) var isFormStarted = false
    private var filledForm: FilledForm?
    private var ruleTimer: Timer?
    private var readingRules: Task<Void, Never>?
    private let ruleBoxes = NSMapTable<PDFAnnotation, FilledForm.Box>.weakToStrongObjects()
    /// Calculated fields: the form fills them in, not the user. Only read-only on screen.
    private var totals: [PDFAnnotation] = []
    /// The box that is being typed in, from the view.
    var typingIn: (() -> PDFAnnotation?)?
    private var remoteVersion = 0
    var wake: NSObjectProtocol?

    /// Marks can be added, changed and deleted.
    public var canAnnotate: Bool { permissions.annotate && sharing?.isViewOnly != true }
    /// Pages and their text can't change while the document is shared, as everyone has the same file.
    var isShared: Bool { sharing?.isActive == true }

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
        /// editing the text of a page makes a new document; undo goes back to the one before
        let pdf: PDFDocument
    }
    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    /// Files whose pages were inserted here: a PDFPage needs its document alive.
    private var sources: [PDFDocument] = []
    private var live: [String: PDFAnnotation] = [:]
    private static let historyLimit = 200

    public var canUndo: Bool { !past.isEmpty && sharing?.isViewOnly != true }
    public var canRedo: Bool { !future.isEmpty && sharing?.isViewOnly != true }
    public var pageCount: Int { pdf.pageCount }

    /// How the file is protected, to protect saved copies the same way. Nil for a protected file it can't be read from.
    private var protection: PDFProtection?
    private var isProtected = false
    /// The file was opened with a password, or its owner limits what may be done with it.
    public var isPasswordProtected: Bool { isProtected }
    /// The file as it was opened.
    var fileData: Data? { protectedData ?? openedData }
    /// A protected file's bytes, for its encryption settings (PDFKit doesn't give them).
    private var protectedData: Data?
    /// The file as opened, without protection: for the drawings of its checkboxes.
    private var openedData: Data?
    /// Form fields made read-only because the owner doesn't allow filling them in.
    private var heldFields: [PDFAnnotation] = []
    /// The marks as opened: a file whose owner forbids marks can still be saved with the ones it has.
    private var opened: [Annotation] = []
    /// For a signed file: how to add changes after its signature.
    private var revision: PDFRevision?
    private var origins: [String: PDFRevision.Origin] = [:]
    private var openedPages: [PageState] = []
    private var openedFields: [[String]] = []

    /// The file has a digital signature that is still valid for it (whether the signer is trusted is not checked).
    public var isSigned: Bool { revision != nil }
    /// Saving editable now leaves the signature valid: marks and form entries are added after it. Page changes, and
    /// changes that a certified document forbids, write a new file without a valid signature.
    public var keepsSignatures: Bool {
        guard let revision, pageStates == openedPages else { return false }
        return (revision.allowsMarks || annotations == opened) && (revision.allowsForms || fieldStates == openedFields)
    }

    /// Opens a PDF. With a password-protected file and no (or a wrong) `password`, the document `isLocked`: ask for
    /// the password and call `unlock`.
    public init?(data: Data, name: String, password: String? = nil) {
        guard let pdf = PDFDocument(data: data) else { return nil }
        self.pdf = pdf
        self.name = name
        guard pdf.isEncrypted else {
            openedData = data
            keepExact(data)
            revision = PDFRevision(signed: data)
            importExisting(names: AnnotationNames(data: data))
            opened = annotations
            if revision != nil { openedPages = pageStates; openedFields = fieldStates }
            followForm()
            return
        }
        isProtected = true
        protectedData = data
        isLocked = true
        // files that only restrict changes have an empty user password
        if let password, unlock(password: password) { return }
        if !pdf.isLocked { _ = unlock(password: "") }
    }

    deinit {
        formTimer?.invalidate()
        ruleTimer?.invalidate()
        if let wake { NotificationCenter.default.removeObserver(wake) }
        // the last changes are still sent
        if let session { Task { @MainActor in session.leave() } }
    }

    public convenience init?(url: URL, password: String? = nil) {
        guard let data = try? Data(contentsOf: url) else { return nil }
        self.init(data: data, name: url.lastPathComponent, password: password)
    }

    /// Opens a protected file with its user or owner password. Can be called again with the owner password, to allow
    /// what the owner forbids. False when the password is wrong.
    @discardableResult
    public func unlock(password: String) -> Bool {
        guard let data = protectedData else { return true }
        let found = PDFProtection(data: data, password: password)
        guard isLocked else {
            guard let found, found.isOwner else { return found != nil }
            protection = found
            permissions = found.permissions
            for w in heldFields { w.isReadOnly = false }
            heldFields = []
            followForm()
            return true
        }
        guard !pdf.isLocked || pdf.unlock(withPassword: password) else { return false }
        protection = found
        permissions = found?.permissions ?? PDFPermissions(
            modify: pdf.allowsDocumentChanges, annotate: pdf.allowsCommenting, fillForms: pdf.allowsFormFieldEntry,
            assemble: pdf.allowsDocumentAssembly, copy: pdf.allowsCopying)
        // From here on work with a copy without protection: PDFKit won't add or draw marks in a restricted file, and
        // doesn't flatten protected ones. Copies are protected again when they are saved.
        if var open = pdf.dataRepresentation().flatMap({ PDFProtection.open($0, passwords: [password, ""]) }) {
            // PDFKit of iOS 26 / macOS 26 leaves out the scripts of the form, which carry its rules
            if let found, !widgets.isEmpty { open = FormEditor.repaired(open, original: nil, scripts: FormEditor.scripts(data, protection: found)) }
            if let copy = PDFDocument(data: open), !copy.isLocked, copy.pageCount == pdf.pageCount {
                pdf = copy
                openedData = open
                keepExact(open)
            }
        }
        holdFields()
        importExisting(names: AnnotationNames(data: data, password: password))
        opened = annotations
        isLocked = false
        followForm()
        return true
    }

    private func holdFields() {
        guard !permissions.fillForms else { return }
        hold(widgets.filter { !$0.isReadOnly })
    }

    private func hold(_ fields: [PDFAnnotation]) {
        for w in fields { w.isReadOnly = true }
        heldFields += fields
    }

    private var widgets: [PDFAnnotation] {
        (0..<pdf.pageCount).flatMap { pdf.page(at: $0)?.annotations ?? [] }.filter { $0.type == "Widget" }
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
        guard canAnnotate else { return }
        commit(annotations + [a])
        selectedID = a.id
    }

    public func update(_ id: String, live isLive: Bool = false, _ change: (inout Annotation) -> Void) {
        guard canAnnotate else { return }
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
        guard canUndo, let prev = past.popLast() else { return }
        future.insert(snapshot, at: 0)
        restore(prev)
    }

    public func redo() {
        guard canRedo else { return }
        let next = future.removeFirst()
        past.append(snapshot)
        restore(next)
    }

    private var snapshot: Snapshot { Snapshot(annotations: annotations, pages: pageStates, pdf: pdf) }

    private var pageStates: [PageState] {
        (0..<pdf.pageCount).compactMap { pdf.page(at: $0) }.map { PageState(page: $0, rotation: $0.rotation) }
    }

    private func restore(_ s: Snapshot) {
        followEntries()
        if s.pdf !== pdf { switchTo(s.pdf, isNew: false) }
        if s.pages != pageStates { setPages(s.pages) }
        followForm()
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

    // MARK: - Text

    private let textEditor = TextEditor()
    /// The exact bytes of the opened document and of those that editing text made. PDFKit before 27 draws pages anew when it writes them, which
    /// loses how some letters read, so the next edit starts from these as long as the pages are the same.
    private final class Written {
        let data: Data, pages: [PageState]
        init(_ data: Data, _ pages: [PageState]) { self.data = data; self.pages = pages }
    }
    private let written = NSMapTable<PDFDocument, Written>.weakToStrongObjects()
    private var writtenData: Data? { written.object(forKey: pdf).flatMap { $0.pages == pageStates ? $0.data : nil } }
    private func keepExact(_ data: Data) { written.setObject(Written(data, pageStates), forKey: pdf) }
    private var textKey: TextEditor.Key { .init(document: ObjectIdentifier(pdf), version: pagesVersion) }

    /// The lines of text on a page (0-based) that `replaceText` can change. Empty for a scan, and for a file that can't
    /// be read closely enough.
    public func textLines(page: Int) async -> [EditableLine] {
        await readText(page) { [textEditor] in await textEditor.lines(page: page, key: $0) }
    }

    /// The paragraphs of a page (0-based), and the lines that belong to none. Otherwise like `textLines`.
    public func textBlocks(page: Int) async -> [EditableBlock] {
        await readText(page) { [textEditor] in await textEditor.blocks(page: page, key: $0) }
    }

    private func readText<T>(_ page: Int, _ found: (TextEditor.Key) async -> [T]?) async -> [T] {
        guard !isLocked, (0..<pdf.pageCount).contains(page) else { return [] }
        let key = textKey
        if let known = await found(key) { return known }
        guard key == textKey, let data = writtenData ?? pdf.dataRepresentation() else { return [] }
        if await !textEditor.read(data, key: key), key == textKey, writtenData != nil {
            // a damaged file that only PDFKit can read: go on with what it makes of it
            written.removeObject(forKey: pdf)
            if let data = pdf.dataRepresentation() { await textEditor.read(data, key: key) }
        }
        return await found(key) ?? []
    }

    /// Changes one line of the page's own text (from `textLines`); an empty `text` removes it. Undoable. The old text is
    /// gone from saved copies, and a digital signature is no longer valid. Throws `EditTextError`.
    @discardableResult
    public func replaceText(page: Int, line: EditableLine, with text: String) async throws -> TextEditResult {
        try await changeText(page) { [textEditor] in try await textEditor.replace($0, page: page, line: line, with: text) }
    }

    /// Changes the text of a paragraph (from `textBlocks`), its look, or both. The words go into lines anew from the change
    /// on, a line break in `text` stays one, and the paragraph may grow into free space below it. Otherwise like the
    /// change of a line. Without `text` only the look changes.
    @discardableResult
    public func replaceText(page: Int, block: EditableBlock, with text: String? = nil, look: TextLook = TextLook()) async throws -> TextEditResult {
        try await changeText(page) { [textEditor] in try await textEditor.replace($0, page: page, block: block, with: text ?? block.text, look: look) }
    }

    private func changeText(_ page: Int, _ change: (Data) async throws -> (Data, TextEditResult)) async throws -> TextEditResult {
        guard !isShared else { throw SharedDocumentError() }
        guard !isLocked, permissions.modify else { throw EditTextError.notAllowed }
        guard (0..<pdf.pageCount).contains(page) else { throw EditTextError.changed }
        return try await rewrite(unreadable: EditTextError.notEditable, changed: EditTextError.changed, change)
    }

    /// Goes on with the document that `change` makes of this one's bytes, as one undoable step.
    /// `calculating`: fields whose calculation is new, to be worked out at once.
    func rewrite<T>(unreadable: Error, changed: Error, calculating: Set<String> = [], _ change: (Data) async throws -> (Data, T)) async throws -> T {
        let key = textKey
        guard let data = editableData else { throw unreadable }
        let (out, result) = try await change(data)
        let boxes = await Task.detached { (FormEditor.widgets(data), FormEditor.widgets(out)) }.value
        guard key == textKey else { throw changed }
        guard let next = PDFDocument(data: out), next.pageCount == pdf.pageCount else { throw unreadable }
        let marks = annotations
        followEntries()
        checkpoint()
        match(next, boxes.0, boxes.1)
        switchTo(next, isNew: true)
        removeImported()
        keepExact(out)
        buttonSource.setObject(out as NSData, forKey: next)
        holdFields()
        followForm(calculating: calculating)
        apply(marks)
        return result
    }

    /// The bytes that text and form changes start from. The same until the pages change, so the ids of form fields stay.
    var editableData: Data? {
        if let writtenData { return writtenData }
        if let rewritten, rewritten.key == textKey { return rewritten.data }
        guard let data = pageData().map(correctingForm) else { return nil }
        rewritten = (textKey, data)
        return data
    }
    private var rewritten: (key: TextEditor.Key, data: Data)?
    /// Changes with the pages and with each `rewrite`.
    var contentKey: TextEditor.Key { textKey }

    /// A damaged file that only PDFKit can read: go on with what it makes of it. False when that is what is used already.
    func leaveExactData() -> Bool {
        guard writtenData != nil else { return false }
        written.removeObject(forKey: pdf)
        return true
    }

    /// Takes the marks that `importExisting` made part of the model off the pages: the bytes of the opened file still have them.
    private func removeImported() {
        for i in 0..<pdf.pageCount {
            guard let page = pdf.page(at: i) else { continue }
            let g = geometry(page: i)
            for annot in page.annotations where annot.type != "Popup" && AnnotationBridge.annotation(from: annot, page: i, geometry: g) != nil {
                page.removeAnnotation(annot)
                if let popup = annot.popup { page.removeAnnotation(popup) }
            }
        }
    }

    /// The document without the marks of the model, which are put on again later.
    private func pageData() -> Data? {
        let marks = annotations.compactMap { a in live[a.id].flatMap { m in m.page.map { ($0, m) } } }
        for (page, mark) in marks { page.removeAnnotation(mark) }
        for w in heldFields + totals { w.isReadOnly = false }
        defer {
            for (page, mark) in marks { page.addAnnotation(mark) }
            for w in heldFields + totals { w.isReadOnly = true }
        }
        return pdf.dataRepresentation()
    }

    // The boxes of the form in every version of the document that undo can go back to: the same number is the same box.
    // Names don't tell, because a field can be renamed.
    private let boxNumbers = NSMapTable<PDFAnnotation, NSNumber>.weakToStrongObjects()
    private var lastBox = 0
    /// What a version was filled in with when it was made.
    private final class Filled { let values: [Int: String]; init(_ values: [Int: String]) { self.values = values } }
    private let filled = NSMapTable<PDFDocument, Filled>.weakToStrongObjects()
    /// Where the drawings of checkboxes and radio buttons are, for versions made here.
    private let buttonSource = NSMapTable<PDFDocument, NSData>.weakToStrongObjects()

    private func number(_ w: PDFAnnotation) -> Int {
        if let n = boxNumbers.object(forKey: w) { return n.intValue }
        lastBox += 1
        boxNumbers.setObject(NSNumber(value: lastBox), forKey: w)
        return lastBox
    }

    private static func value(_ w: PDFAnnotation) -> String {
        w.widgetFieldType == .button ? "\(w.buttonWidgetState.rawValue)" : w.widgetStringValue ?? ""
    }

    /// Finds the form's boxes again in `next`, by their object numbers in the bytes of both versions.
    private func match(_ next: PDFDocument, _ before: [[Int]], _ after: [[Int]]) {
        let boxes = { (d: PDFDocument, i: Int) in (d.page(at: i)?.annotations ?? []).filter { $0.type == "Widget" } }
        var known: [Int: Int] = [:], names: [String: Int] = [:]
        let name = { (w: PDFAnnotation) in "\(w.fieldName ?? "")|\(w.widgetFieldType.rawValue)|\(w.buttonWidgetStateString)" }
        for i in 0..<pdf.pageCount {
            let old = boxes(pdf, i)
            for w in old where names[name(w)] == nil { names[name(w)] = number(w) }
            guard before.indices.contains(i), before[i].count == old.count else { continue }
            for (n, w) in zip(before[i], old) { known[n] = number(w) }
        }
        for i in 0..<next.pageCount {
            let new = boxes(next, i), listed = after.indices.contains(i) && after[i].count == new.count ? after[i] : nil
            for (k, w) in new.enumerated() {
                if let n = listed.map({ known[$0[k]] }) ?? names[name(w)] { boxNumbers.setObject(NSNumber(value: n), forKey: w) }
            }
        }
    }

    /// Goes on with another version of the document. What was filled into the form stays; `apply` puts the marks on.
    /// `isNew`: made from this one just now. Otherwise the version was open before, and only what was filled in since counts.
    private func switchTo(_ next: PDFDocument, isNew: Bool) {
        for (_, annot) in live { annot.page?.removeAnnotation(annot) }
        live.removeAll()
        let from = Dictionary(widgets.map { (number($0), $0) }, uniquingKeysWith: { a, _ in a })
        let since = isNew ? nil : filled.object(forKey: pdf)?.values
        pdf = next
        var ticks: [(PDFAnnotation, PDFWidgetCellState)] = []
        for w in widgets {
            guard let old = from[number(w)], w.widgetFieldType == old.widgetFieldType, w.widgetFieldType != .signature else { continue }
            let value = Self.value(old)
            if value == Self.value(w) || since?[number(w)] == value { continue }
            if w.widgetFieldType == .button { ticks.append((w, old.buttonWidgetState)); continue }
            // a choice that is no longer offered goes
            if w.widgetFieldType == .choice, Self.offers(old, value), !Self.offers(w, value) { continue }
            w.widgetStringValue = value
        }
        // clearing one radio button clears its group
        for (w, state) in ticks where state != .onState { w.buttonWidgetState = state }
        for (w, state) in ticks where state == .onState { w.buttonWidgetState = state }
        if isNew { filled.setObject(Filled(Dictionary(widgets.map { (number($0), Self.value($0)) }, uniquingKeysWith: { a, _ in a })), forKey: pdf) }
        pagesVersion += 1
    }

    private static func offers(_ w: PDFAnnotation, _ value: String) -> Bool {
        w.choices?.contains(value) == true || w.values?.contains(value) == true
    }

    // MARK: - Pages

    /// Rotates, deletes and moves pages in one undoable step. Marks follow their page.
    public func editPages(_ ops: [PageOp]) throws {
        guard !isShared else { throw SharedDocumentError() }
        guard permissions.assemble else { throw PageEditError.notAllowed }
        let current = pageStates
        let result = try PageEdits.apply(ops, geometries: current.indices.map { geometry(page: $0) }, annotations: annotations)
        let target = result.pages.map { PageState(page: current[$0.source].page, rotation: $0.geometry.rotation) }
        guard target != current else { return }
        checkpoint()
        setPages(target)
        followForm()
        apply(result.annotations)
    }

    /// Adds an empty page at `index` (the size of the page before it, or of the first page). Undoable.
    public func insertBlankPage(at index: Int) throws {
        guard !isShared else { throw SharedDocumentError() }
        guard permissions.assemble else { throw PageEditError.notAllowed }
        guard (0...pdf.pageCount).contains(index) else { throw PageEditError.noSuchPage(index) }
        let size = geometry(page: max(0, index - 1)).size
        let page = PDFPage()
        page.setBounds(CGRect(origin: .zero, size: size), for: .mediaBox)
        page.setBounds(CGRect(origin: .zero, size: size), for: .cropBox)
        insert([page], marks: [], at: index)
    }

    /// Inserts every page of another PDF at `index`, with its editable marks. Undoable. Returns the number of pages.
    @discardableResult
    public func insertPages(from data: Data, at index: Int, password: String? = nil) throws -> Int {
        guard !isShared else { throw SharedDocumentError() }
        guard permissions.assemble else { throw PageEditError.notAllowed }
        guard (0...pdf.pageCount).contains(index) else { throw PageEditError.noSuchPage(index) }
        guard let other = StudioDocument(data: data, name: "insert.pdf", password: password), !other.isLocked, other.pageCount > 0 else {
            throw PageEditError.unreadable
        }
        let marks = other.annotations
        for (_, annot) in other.live { annot.page?.removeAnnotation(annot) }
        sources.append(other.pdf)
        if !other.widgets.isEmpty { addedScripts.append(other.scripts(other.openedData)) }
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
        followForm()
        apply(shifted + added)
    }

    /// A new PDF with only `pages` (0-based, in the given order) and their marks. This document is not changed.
    public func extractPages(_ pages: [Int]) throws -> Data {
        guard permissions.assemble else { throw PageEditError.notAllowed }
        guard !pages.isEmpty else { throw PageEditError.lastPage }
        for p in pages where !(0..<pdf.pageCount).contains(p) { throw PageEditError.noSuchPage(p) }
        guard let data = openData(.editable, redactionMarks: true), let copy = StudioDocument(data: data, name: name) else { throw PageEditError.unreadable }
        let all = copy.pageStates
        var seen = Set<Int>()
        let order = pages.filter { seen.insert($0).inserted }
        let marks = order.enumerated().flatMap { new, old in
            copy.annotations.filter { $0.page == old }.map { a in var a = a; a.page = new; return a }
        }
        copy.setPages(order.map { all[$0] })
        copy.apply(marks)
        guard let out = copy.pdfData().flatMap(protected) else { throw PageEditError.unreadable }
        return out
    }

    private func commit(_ next: [Annotation]) {
        guard canAnnotate else { return }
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
        pushShared()
    }

    // MARK: - Sharing (see Sharing/SharedDocument.swift)

    /// From here on the file stays as it is, and its marks are those of the shared document.
    func startSharing(_ s: SharedSession) {
        endSession()
        past = []; future = []
        apply([])
        remoteVersion = 0
        session = s
        sharing = Sharing()
        form = SharedForm(widgets)
        holdSharedFields()
        guard form?.isEmpty == false else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pushForm() }
        }
        RunLoop.main.add(timer, forMode: .common)
        formTimer = timer
    }

    func endSession() {
        pushForm()
        formTimer?.invalidate()
        formTimer = nil
        if let wake { NotificationCenter.default.removeObserver(wake) }
        wake = nil
        session = nil
        form = nil
        releaseFields()
        followForm()
    }

    /// With a viewing link, nobody can type into the form.
    func holdSharedFields() {
        releaseTotals()
        if sharing?.isViewOnly == true { hold(widgets.filter { !$0.isReadOnly }) } else { releaseFields() }
        followForm()
    }

    private func releaseFields() {
        guard permissions.fillForms else { return }
        for w in heldFields { w.isReadOnly = false }
        heldFields = []
    }

    func pushForm() {
        followEntries()
        if form?.readChanges() == true { pushShared() }
    }

    private func pushShared() {
        session?.push(annotations, form?.values ?? [:], version: remoteVersion)
    }

    /// Someone else's changes: not ours to undo.
    func applyRemote(_ b: RemoteBatch) {
        // what was typed just before is ours, and must not look like part of theirs
        pushForm()
        let (lists, keepPast, keepFuture) = RemoteMarks.rebase(past.map(\.annotations) + [annotations] + future.map(\.annotations), now: past.count, b.marks)
        let steps = past + [snapshot] + future
        func step(_ i: Int) -> Snapshot { Snapshot(annotations: lists[i], pages: steps[i].pages, pdf: steps[i].pdf) }
        let now = past.count
        past = keepPast.map(step)
        future = keepFuture.map(step)
        remoteVersion = b.version
        for w in form?.apply(b.fields) ?? [] { if let page = w.page { changedFields.send(page) } }
        // the totals of what both sides entered at the same time
        followEntries(isOwn: false)
        apply(lists[now])
    }

    // MARK: - The rules of the form (see Forms/FilledForm.swift)

    /// Reads the rules of the form where they aren't known yet, and follows what is filled in from here on.
    private func followForm(calculating: Set<String> = []) {
        filledForm = nil
        releaseTotals()
        let all = (0..<pdf.pageCount).flatMap { i in (pdf.page(at: i)?.annotations ?? []).filter { $0.type == "Widget" }.map { (widget: $0, page: i) } }
        guard !isLocked, permissions.fillForms, sharing?.isViewOnly != true, !all.isEmpty else { stopFollowing(); return }
        if all.allSatisfy({ ruleBoxes.object(forKey: $0.widget) != nil }) { start(all, nil, calculating); return }
        let values = Dictionary(all.map { (ObjectIdentifier($0.widget), FilledForm.state($0.widget)) }, uniquingKeysWith: { a, _ in a })
        let key = contentKey
        readingRules = Task { [weak self] in
            guard let self, key == self.contentKey, let data = self.editableData else { return }
            let pages = (0..<self.pageCount).map { self.geometry(page: $0) }
            let (boxes, listed) = await Task.detached { (FormEditor(data)?.boxes(pages) ?? [], FormEditor.widgets(data)) }.value
            // whoever changed the document since reads its form again
            guard key == self.contentKey, !Task.isCancelled else { return }
            self.remember(all, boxes, listed)
            self.start(all, values, calculating)
        }
    }

    private func releaseTotals() {
        for w in totals { w.isReadOnly = false }
        totals = []
    }

    private func remember(_ all: [(widget: PDFAnnotation, page: Int)], _ boxes: [FormFieldBox], _ listed: [[Int]]) {
        let byID = Dictionary(boxes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), byName = Dictionary(boxes.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        for (page, widgets) in Dictionary(grouping: all, by: \.page) {
            let numbers = listed.indices.contains(page) && listed[page].count == widgets.count ? listed[page] : nil
            for (i, (w, _)) in widgets.enumerated() {
                let box = numbers.map { byID[$0[i]] } ?? w.fieldName.flatMap { byName[$0] }
                ruleBoxes.setObject(.init(box.map {
                    RuledField(name: $0.name, type: $0.type, value: "", rules: $0.rules, isRequired: $0.isRequired, isReadOnly: $0.isReadOnly, label: $0.label)
                }), forKey: w)
            }
        }
    }

    private func start(_ all: [(widget: PDFAnnotation, page: Int)], _ values: [ObjectIdentifier: String]?, _ calculating: Set<String>) {
        guard let form = FilledForm(all.map { ($0.widget, $0.page, ruleBoxes.object(forKey: $0.widget)) }, start: values) else { stopFollowing(); return }
        filledForm = form
        totals = form.totals.filter { !$0.isReadOnly }
        for w in totals { w.isReadOnly = true }
        followEntries(calculating: calculating)
        formProblems = form.problems
        guard ruleTimer == nil else { return }
        let timer = Timer(timeInterval: 0.4, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.followEntries() } }
        RunLoop.main.add(timer, forMode: .common)
        ruleTimer = timer
    }

    private func stopFollowing() {
        ruleTimer?.invalidate()
        ruleTimer = nil
        if !formProblems.isEmpty { formProblems = [] }
    }

    /// Takes in what was entered: writes it the field's own way, and calculates.
    private func followEntries(isOwn: Bool = true, calculating: Set<String> = []) {
        guard let filledForm else { return }
        let (written, isEntered) = filledForm.follow(typing: typingIn?(), isOwn: isOwn, force: calculating)
        for page in Set(written.compactMap(\.page)) { changedFields.send(page) }
        if isEntered, isOwn, !isFormStarted { isFormStarted = true }
        let problems = filledForm.problems
        if problems != formProblems { formProblems = problems }
    }

    /// Brings the form up to date and returns what is missing or wrong in it, also right after the document was opened.
    /// An empty form that has required fields has problems: ask only when the form is meant to be complete.
    public func checkForm() async -> [FormProblem] {
        await readingRules?.value
        followEntries()
        return formProblems
    }

    /// What a box asks of its entry, and whether that is a number: also when a calculation uses it.
    func entry(in w: PDFAnnotation) -> (rules: FormRules?, isNumber: Bool)? {
        guard let filledForm, let field = ruleBoxes.object(forKey: w)?.field else { return nil }
        if case .number? = field.rules?.format { return (field.rules, true) }
        return (field.rules, field.type == .text && filledForm.isCounted(field.name))
    }

    /// Where a field of the form is: its first box.
    func place(of problem: FormProblem) -> (page: Int, box: CGRect)? {
        guard let w = filledForm?.boxes(of: problem.name).first, let page = w.page.flatMap(pdf.position) else { return nil }
        return (page, w.bounds)
    }

    /// Pages whose form fields were filled in by someone else or calculated, for the view to draw again.
    let changedFields = PassthroughSubject<PDFPage, Never>()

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
                if revision != nil, let type = annot.type {
                    origins[a.id] = .init(page: i, subtype: type, rect: annot.bounds, name: annot.value(forAnnotationKey: .name) as? String)
                }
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
        followEntries()
        fillFormFields(result.fields)
        followEntries(isOwn: false)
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

    /// The document with annotations, either as editable PDF annotations or burned into the pages. A protected file's
    /// copy keeps its passwords and permissions. Nil while locked, or when the owner doesn't allow the change
    /// (flattening needs `permissions.modify`, changed marks need `permissions.annotate`).
    public func pdfData(_ mode: SaveMode = .editable) -> Data? {
        followEntries()
        guard !isLocked, mode == .editable ? permissions.annotate || annotations == opened : permissions.modify else { return nil }
        if !permissions.annotate, !permissions.fillForms { return protectedData } // nothing can have changed
        guard let data = openData(mode, redactionMarks: mode == .editable) else { return nil }
        if mode == .editable, keepsSignatures, let signed = revision?.appending(changes, from: data) { return signed }
        return protected(data)
    }

    /// What differs from the file as it was opened.
    private var changes: PDFRevision.Changes {
        let before = Dictionary(opened.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let now = Dictionary(annotations.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var out = PDFRevision.Changes()
        out.removed = opened.filter { now[$0.id] != $0 }.compactMap { origins[$0.id] }
        out.added = annotations.filter { before[$0.id] != $0 }.map { ($0.page, $0.id) }
        for (page, (was, current)) in zip(openedFields, fieldStates).enumerated() {
            out.widgets += zip(was, current).enumerated().filter { $0.element.0 != $0.element.1 }.map { (page, $0.offset) }
        }
        return out
    }

    /// The value of every form widget, by page.
    private var fieldStates: [[String]] {
        (0..<pdf.pageCount).map { i in
            (pdf.page(at: i)?.annotations ?? []).filter { $0.type == "Widget" }.map { "\($0.buttonWidgetState.rawValue)|\($0.widgetStringValue ?? "")" }
        }
    }

    /// PDFKit's copy of the document with its whole form, and checkboxes and radio buttons as other readers expect them.
    private func correctingForm(in saved: Data) -> Data {
        guard !widgets.isEmpty else { return saved }
        let original = buttonSource.object(forKey: pdf).map { $0 as Data } ?? openedData
        let saved = FormEditor.repaired(saved, original: original, scripts: scripts(original))
        var hasButtons = false
        let ticked = (0..<pdf.pageCount).map { i in
            (pdf.page(at: i)?.annotations ?? []).filter { $0.type == "Widget" }.map { w in
                guard w.widgetFieldType == .button, w.widgetControlType != .pushButtonControl else { return false }
                hasButtons = true
                return w.buttonWidgetState == .onState
            }
        }
        return hasButtons ? PDFRevision.correctingButtons(in: saved, ticked: ticked, original: original) : saved
    }

    private final class Scripts { let value: FormEditor.Scripts; init(_ value: FormEditor.Scripts) { self.value = value } }
    /// The scripts in the forms of each version of the document, read once.
    private let formScripts = NSMapTable<PDFDocument, Scripts>.weakToStrongObjects()
    private var addedScripts: [FormEditor.Scripts] = []

    private func scripts(_ original: Data?) -> FormEditor.Scripts {
        let own = formScripts.object(forKey: pdf) ?? Scripts(original.map { FormEditor.scripts($0) } ?? .init())
        formScripts.setObject(own, forKey: pdf)
        return addedScripts.reduce(into: own.value) { $0.add($1) }
    }

    /// `plain` protected like the file that was opened.
    private func protected(_ plain: Data) -> Data? {
        guard isProtected else { return plain }
        return protection?.protect(plain)
    }

    /// The document's bytes without password protection, whatever the file had.
    private func openData(_ mode: SaveMode, redactionMarks: Bool) -> Data? {
        for w in heldFields + totals { w.isReadOnly = false }
        defer { for w in heldFields + totals { w.isReadOnly = true } }
        for a in annotations {
            if let annot = live[a.id] { AnnotationBridge.attachJSON(a, to: annot) }
        }
        // Redaction marks are instructions, never page content: keep them out of flattened output.
        let marks = !redactionMarks ? annotations.filter { $0.kind == .redact }.compactMap { a in live[a.id].map { (a.page, $0) } } : []
        for (_, annot) in marks { annot.page?.removeAnnotation(annot) }
        defer { for (page, annot) in marks { pdf.page(at: page)?.addAnnotation(annot) } }
        switch mode {
        case .editable:
            return pdf.dataRepresentation().map { PDFFile.withLengths(correctingForm(in: AnnotationNames.restoringNames(in: $0))) }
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
        guard !regions.isEmpty else { throw PDFStudioServerError(message: tr("There are no redaction marks to apply.")) }
        guard !isShared else { throw SharedDocumentError() }
        guard permissions.modify else { throw PDFStudioServerError(message: tr("The owner of this PDF doesn't allow changes. The owner password is needed.")) }
        guard let upload = openData(.editable, redactionMarks: false) else { throw PDFStudioServerError(message: tr("Couldn't write the document.")) }
        let result = try await server.redact(pdf: upload, regions: regions, sanitize: sanitize, ocrLanguages: ocrLanguages)
        let base = name.lowercased().hasSuffix(".pdf") ? String(name.dropLast(4)) : name
        guard let doc = StudioDocument(data: result.pdf, name: base + "-redacted.pdf") else {
            throw PDFStudioServerError(message: tr("The server returned a PDF that couldn't be opened."))
        }
        // copies of the redacted document stay protected too
        doc.isProtected = isProtected
        doc.protection = protection
        return (doc, result.report)
    }

    /// True when some page has no text at all: a scan, or a page of pictures.
    public var hasPagesWithoutText: Bool {
        (0..<pdf.pageCount).contains { (pdf.page(at: $0)?.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Sends the document with its marks to a PDF Studio server's `/ocr`, and opens the result: scanned pages can then be
    /// searched and copied from. This document is left unchanged. `languages` are Tesseract codes ("eng", "hin").
    public func recognizeText(using server: PDFStudioServer, languages: [String] = ["eng"]) async throws -> (document: StudioDocument, report: PDFStudioServer.OcrReport) {
        guard !isShared else { throw SharedDocumentError() }
        guard permissions.modify else { throw PDFStudioServerError(message: tr("The owner of this PDF doesn't allow changes. The owner password is needed.")) }
        guard let upload = openData(.editable, redactionMarks: true) else { throw PDFStudioServerError(message: tr("Couldn't write the document.")) }
        let result = try await server.recognizeText(pdf: upload, languages: languages)
        guard let doc = StudioDocument(data: result.pdf, name: name) else { throw PDFStudioServerError(message: tr("The server returned a PDF that couldn't be opened.")) }
        doc.isProtected = isProtected
        doc.protection = protection
        return (doc, result.report)
    }
}
