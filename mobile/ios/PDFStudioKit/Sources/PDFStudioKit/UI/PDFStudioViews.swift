#if canImport(UIKit)
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import UIKit

/// Read-only document view: the PDFKit equivalent of a read-only `PTDocumentController`.
///
/// ```swift
/// let doc = StudioDocument(data: pdfData, name: "checked-copy.pdf")!
/// try doc.mergeXFDF(reviewerXFDF)            // markup from the web viewer / API
/// PDFStudioViewer(document: doc, allowsTextSelection: false)
/// ```
public struct PDFStudioViewer: UIViewRepresentable {
    @ObservedObject public var document: StudioDocument
    public var allowsTextSelection: Bool
    public var displayMode: PDFDisplayMode

    public init(document: StudioDocument, allowsTextSelection: Bool = true, displayMode: PDFDisplayMode = .singlePageContinuous) {
        self.document = document
        self.allowsTextSelection = allowsTextSelection
        self.displayMode = displayMode
    }

    public func makeUIView(context: Context) -> StudioPDFView {
        let v = StudioPDFView()
        v.isReadOnly = true
        v.pdfView.displayMode = displayMode
        v.setDocument(document)
        v.allowsTextSelection = allowsTextSelection
        return v
    }

    public func updateUIView(_ v: StudioPDFView, context: Context) {
        v.setDocument(document)
        v.allowsTextSelection = allowsTextSelection
    }
}

extension View {
    /// Asks for the password of a protected document while it is locked, and for its owner password while `askOwner` is
    /// true. `PDFStudioEditor` does this itself; add it to screens that use `PDFStudioViewer`.
    public func pdfPasswordPrompt(_ document: StudioDocument, askOwner: Binding<Bool> = .constant(false)) -> some View {
        modifier(PasswordPrompt(document: document, askOwner: askOwner))
    }
}

private struct PasswordPrompt: ViewModifier {
    @ObservedObject var document: StudioDocument
    @Binding var askOwner: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var password = ""
    @State private var wrong = false
    @State private var asking = false

    func body(content: Content) -> some View {
        content
            .onAppear { asking = document.isLocked }
            .onChange(of: askOwner) { _, ask in if ask { asking = true } }
            .alert(tr("Password"), isPresented: $asking) {
                SecureField(tr("Password"), text: $password)
                Button(tr("Cancel"), role: .cancel) { finish(); if document.isLocked { dismiss() } }
                Button(tr("Open")) { submit() }
            } message: {
                Text(document.isLocked
                    ? (wrong ? tr("Incorrect password. Try again:") : tr("\"{name}\" is password protected. Enter password:", ["name": document.name]))
                    : (wrong ? tr("That is not the owner password. Try again:") : tr("The owner of this PDF doesn't allow this change. Enter the owner password to continue:")))
            }
    }

    private func submit() {
        let wasLocked = document.isLocked
        let ok = document.unlock(password: password) && (wasLocked || document.permissions.modify)
        password = ""
        if ok { finish(); return }
        wrong = true
        // an alert closes on every button: show it again once it has gone
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { asking = true }
    }

    private func finish() { password = ""; wrong = false; askOwner = false }
}

/// Bridges SwiftUI state to a `StudioPDFView`.
@MainActor
final class EditorController: ObservableObject {
    weak var view: StudioPDFView?
    @Published var hasTextSelection = false
    @Published var measureDraft: MeasureDraft?
    @Published var hasEditableText = true
    let formBuilder = FormBuilder()
}

struct StudioCanvas: UIViewRepresentable {
    @ObservedObject var document: StudioDocument
    var tool: StudioTool
    var style: StudioToolStyle
    var author: String
    var signature: String?
    var measureScale: MeasureScaleSetting
    let controller: EditorController
    var requestText: (String, String, @escaping (String?) -> Void) -> Void
    var onToolFinished: () -> Void
    var onEditText: (Int, EditableBlock, EditableLine) -> Void
    var onFieldSettings: (FormFieldBox) -> Void

    func makeUIView(context: Context) -> StudioPDFView {
        let v = StudioPDFView()
        controller.view = v
        v.formBuilder = controller.formBuilder
        v.setDocument(document)
        v.onSelectionChanged = { [weak controller] has in controller?.hasTextSelection = has }
        v.onMeasureDraftChanged = { [weak controller] d in controller?.measureDraft = d }
        v.onEditableTextChanged = { [weak controller] has in
            // can be called while SwiftUI updates the view
            DispatchQueue.main.async { if let controller, controller.hasEditableText != has { controller.hasEditableText = has } }
        }
        update(v)
        return v
    }

    func updateUIView(_ v: StudioPDFView, context: Context) { update(v) }

    private func update(_ v: StudioPDFView) {
        v.setDocument(document)
        let readOnly = document.isLocked || !document.canAnnotate
        if v.isReadOnly != readOnly { v.isReadOnly = readOnly }
        if v.tool != tool { v.tool = tool }
        v.style = style
        v.author = author
        v.signatureImage = signature
        v.measureScale = measureScale
        v.requestText = requestText
        v.onToolFinished = onToolFinished
        v.onEditText = onEditText
        v.onFieldSettings = onFieldSettings
    }
}

/// A complete annotation editor: tools (including distance, perimeter and area measurements), colours, undo/redo,
/// search, comments, thumbnails, signatures and export (editable PDF, flattened PDF, XFDF, JSON).
///
/// With a `server`, redaction marks can be applied: the document goes to the PDF Studio server's `/redact` and the
/// editor switches to the redacted copy (also passed to `onDocumentChange`, e.g. to save it). "Recognise text…" does the
/// same with `/ocr` for scanned pages, and "Sign digitally…" with `/sign`.
public struct PDFStudioEditor: View {
    @ObservedObject var document: StudioDocument
    let author: String
    let server: PDFStudioServer?
    let onDocumentChange: ((StudioDocument) -> Void)?
    @State private var replacement: StudioDocument?

    public init(document: StudioDocument, author: String = "Me", server: PDFStudioServer? = nil,
                onDocumentChange: ((StudioDocument) -> Void)? = nil) {
        self.document = document
        self.author = author
        self.server = server
        self.onDocumentChange = onDocumentChange
    }

    public var body: some View {
        EditorContent(document: replacement ?? document, author: author, server: server) { doc in
            replacement = doc
            onDocumentChange?(doc)
        }
    }
}

struct EditorContent: View {
    @ObservedObject var document: StudioDocument
    let author: String
    let server: PDFStudioServer?
    let onRedacted: (StudioDocument) -> Void

    @StateObject private var controller = EditorController()
    @State private var tool: StudioTool = .select
    @State private var style = StudioToolStyle()
    @State private var signature: String? = UserDefaults.standard.string(forKey: "pdfstudio.signature")
    @State private var showSignaturePad = false
    @State private var showSearch = false
    @State private var showComments = false
    @State private var showThumbnails = false
    @State private var showPages = false
    @State private var outline: [OutlineEntry]?
    @State private var textPrompt: TextPrompt?
    @State private var share: ShareItem?
    @State private var measureScale = EditorContent.savedScale()
    @State private var showScale = false
    @State private var confirmRedaction = false
    @State private var showOcr = false
    @State private var signing: SigningPage?
    @State private var showSignatures = false
    @State private var pickCompare = false
    @State private var comparison: Comparison?
    @State private var busy: String?
    @State private var notice: String?
    @State private var failure: String?
    @State private var askOwner = false
    @State private var textEdit: TextEdit?
    @State private var signedEdit: TextEdit?
    @State private var fieldSettings: FormFieldBox?
    @State private var signedForm: SignedFormChange?
    @State private var showPeople = false
    /// The field whose problem is shown, and what to do although the form isn't complete.
    @State private var shownProblem: String?
    @State private var unfinished: StudioDocument.SaveMode?

    /// Everyone has the same file open, so the file itself can't change while it is shared.
    private var isShared: Bool { document.sharing?.isActive == true }

    static let colors = ["#ffd84d", "#7ee081", "#5ab0ff", "#ff7aa8", "#e5484d", "#1f6feb", "#111111", "#7c3aed"]
    static let colorNames = ["#ffd84d": trKey("Yellow"), "#7ee081": trKey("Light green"), "#5ab0ff": trKey("Light blue"), "#ff7aa8": trKey("Pink"), "#e5484d": trKey("Red"), "#1f6feb": trKey("Blue"), "#111111": trKey("Black"), "#7c3aed": trKey("Purple")]
    static let stamps = ["APPROVED", "REJECTED", "DRAFT", "CONFIDENTIAL", "REVIEWED", "स्वीकृत"]

    static func savedScale() -> MeasureScaleSetting {
        UserDefaults.standard.data(forKey: "pdfstudio.scale").flatMap { try? JSONDecoder().decode(MeasureScaleSetting.self, from: $0) } ?? .default
    }

    // The view is in parts because Swift compilers up to Xcode 26 give up on one long body.
    var body: some View {
        withForms(withDialogs(withSheets(withSharing(content.pdfPasswordPrompt(document, askOwner: $askOwner).toolbar { toolbar })))).viewerLanguage()
    }

    private var content: some View {
        VStack(spacing: 0) {
            if let sharing = document.sharing, sharing.isActive { SharingBar(sharing: sharing) { showPeople = true } }
            canvas
            if showThumbnails { thumbnails }
            if !document.isLocked { bottomBar }
        }
        .onChange(of: busy) { _, text in announce(text) }
        .onChange(of: notice) { _, text in announce(text) }
    }

    private var canvas: some View {
        ZStack(alignment: .top) {
            StudioCanvas(document: document, tool: tool, style: style, author: author, signature: signature,
                         measureScale: measureScale, controller: controller, requestText: { title, initial, done in
                             textPrompt = TextPrompt(title: title, text: initial, done: done)
                         }, onToolFinished: { tool = .select }, onEditText: editText, onFieldSettings: showFieldSettings)
                .ignoresSafeArea(edges: .bottom)
            if tool.isTextMarkup {
                hintPill(controller.hasTextSelection ? nil : tr("Select text, then tap {tool}", ["tool": tool.title])) {
                    controller.view?.applyMarkupToSelection()
                }
            }
            if tool.placesPoints { measurePill }
            if tool == .distance { notePill(tr("Drag between two points to measure.")) }
            if tool == .editText, busy == nil, notice == nil {
                notePill(controller.hasEditableText ? tr("Tap a paragraph or line to change its text.") : tr("There is no text to edit on this page. The text of a scan is part of the picture."))
            }
            if tool == .buildForm, busy == nil, notice == nil { FormGroupHint(builder: controller.formBuilder) }
            if redacting { redactionHint }
            if tool == .select, !redacting, busy == nil, notice == nil, document.isFormStarted, !document.formProblems.isEmpty { formPill }
            if let busy {
                ProgressView(busy).padding(16).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12)).padding(.top, 80)
            } else if let notice {
                notePill(notice).onTapGesture { self.notice = nil }
                    .accessibilityAddTraits(.isButton).accessibilityHint(tr("Closes this message"))
            }
        }
    }

    /// Messages over the page come and go by themselves, so VoiceOver has to be told.
    private func announce(_ text: String?) {
        if let text { UIAccessibility.post(notification: .announcement, argument: text) }
    }

    private var formPill: some View {
        let problems = document.formProblems, shown = problems.firstIndex { $0.name == shownProblem }
        return HStack(spacing: 10) {
            Text(shown.map { problems[$0].message } ?? tr("{n} field(s) to complete or correct", ["n": problems.count])).font(.footnote)
            Button(shown != nil && problems.count > 1 ? tr("Next field") : tr("Show field")) { showProblem(shown.map { $0 + 1 } ?? 0) }.font(.footnote.bold())
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        // not see-through: in dark mode the white page behind it would make the button hard to read
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 16)).shadow(color: .black.opacity(0.2), radius: 3, y: 1)
        .padding(.top, 8).padding(.horizontal, 12)
        .onChange(of: problems) { _, now in if !now.contains(where: { $0.name == shownProblem }) { shownProblem = nil; controller.view?.show(nil) } }
    }

    private func showProblem(_ i: Int) {
        let problems = document.formProblems
        guard !problems.isEmpty else { return }
        let p = problems[i % problems.count]
        shownProblem = p.name
        controller.view?.show(p)
        announce(p.message)
    }

    private var redacting: Bool {
        if tool == .redact { return true }
        guard let id = document.selectedID else { return false }
        return document.annotation(id: id)?.kind == .redact
    }

    @ViewBuilder private var redactionHint: some View {
        if isShared {
            notePill(tr("Drag over content to remove. Marks can be applied once the document is no longer shared."))
        } else if server != nil, !document.redactionMarks.isEmpty, busy == nil {
            Button(tr("Apply {n} redaction(s)…", ["n": document.redactionMarks.count]), systemImage: "eraser.line.dashed") { confirmRedaction = true }
                .font(.footnote.bold()).buttonStyle(.borderedProminent).tint(.red).clipShape(Capsule()).padding(.top, 8)
        } else if busy == nil {
            notePill(tr("Drag over content to remove. Nothing is removed until the marks are applied."))
        }
    }

    private var thumbnails: some View {
        HStack(spacing: 0) {
            ThumbnailStrip(pdfView: controller.view?.pdfView)
            if document.permissions.assemble, !isShared { Button { showPages = true } label: { Label(tr("Edit"), systemImage: "rectangle.stack").labelStyle(.titleAndIcon) }
                .font(.footnote).padding(.horizontal, 12).accessibilityLabel(tr("Edit pages")) }
        }
        .frame(height: 96).background(Color(uiColor: .secondarySystemBackground))
    }

    @ViewBuilder private var bottomBar: some View {
        if document.canAnnotate {
            if let id = document.selectedID, let a = document.annotation(id: id) { selectionBar(a) }
            if tool == .buildForm { FormFieldBar(builder: controller.formBuilder, showSettings: showFieldSettings) }
            toolPalette
        } else if document.permissions.annotate {
            Text(document.sharing?.role == nil ? tr("Getting the marks…") : tr("You can look at this shared document. Changing it needs an editing link."))
                .font(.footnote).frame(maxWidth: .infinity).padding(.horizontal, 16).padding(.vertical, 12).background(.bar)
        } else {
            ownerBar
        }
    }

    private func withSharing(_ view: some View) -> some View {
        view
        .sheet(isPresented: $showPeople) {
            PeopleSheet(document: document) { if let page = document.pdf.page(at: $0) { controller.view?.pdfView.go(to: page) } } onLeave: { document.leaveSharing() }
        }
        .onChange(of: document.sharing) { _, now in
            guard let now else { return }
            if let why = now.refused {
                failure = tr("A change could not be shared and was undone: {msg}", ["msg": why])
                document.sharing?.refused = nil
            }
            if now.isActive {
                if tool == .editText || tool == .buildForm || now.isViewOnly, tool != .select { tool = .select }
            } else {
                showPeople = false
                if now.status == .full { failure = tr("Too many people have this document open. Try again later.") } else {
                    notice = tr("This document is no longer shared. What is on your screen stays until you close it.")
                }
                document.sharing = nil
            }
        }
    }

    private func withSheets(_ view: some View) -> some View {
        view
        .sheet(isPresented: $showSignaturePad) {
            SignaturePad { png in
                signature = png
                UserDefaults.standard.set(png, forKey: "pdfstudio.signature")
                tool = .signature
            }
        }
        .sheet(isPresented: $showSearch) { SearchSheet(document: document, pdfView: controller.view?.pdfView) }
        .sheet(isPresented: $showComments) { CommentsSheet(document: document, pdfView: controller.view?.pdfView) }
        .sheet(isPresented: $showPages) {
            PagesSheet(document: document) { index in
                if let page = document.pdf.page(at: index) { controller.view?.pdfView.go(to: page) }
            } onExtract: { data in
                // after the Pages sheet has closed, or the share sheet can't open
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { exportData(data, suffix: "pages") }
            }
        }
        .sheet(isPresented: Binding(get: { outline != nil }, set: { if !$0 { outline = nil } })) {
            OutlineSheet(entries: outline ?? []) { controller.view?.pdfView.open($0, in: document) }
        }
        .sheet(isPresented: $showOcr) { if let server { OcrSheet(server: server) { recognize($0) } } }
        .sheet(item: $signing) { at in
            if let server { SignSheet(server: server, document: document, page: at.id, author: author, handwritten: signature.flatMap(PDFStudioServer.png)) { sign($0) } }
        }
        .sheet(isPresented: $showSignatures) { if let server { SignaturesSheet(server: server, document: document) } }
    }

    private func withForms(_ view: some View) -> some View {
        view
        .alert(tr("{n} field(s) are empty or not right yet. Save anyway?", ["n": document.formProblems.count]),
               isPresented: Binding(get: { unfinished != nil }, set: { if !$0 { unfinished = nil } }), presenting: unfinished) { mode in
            Button(tr("Continue")) { write(mode) }
            Button(tr("Show field")) { tool = .select; showProblem(0) }
            Button(tr("Cancel"), role: .cancel) {}
        }
        .sheet(item: $fieldSettings) { FormFieldSheet(builder: controller.formBuilder, field: $0) }
        .alert(tr("Change signed document?"), isPresented: Binding(get: { signedForm != nil }, set: { if !$0 { signedForm = nil } }), presenting: signedForm) { change in
            Button(tr("Continue")) { change.goOn() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in Text(tr("This document is digitally signed. Changing its form makes the signature invalid. Continue?")) }
        .onReceive(controller.formBuilder.$problem.compactMap { $0 }) { failure = $0; controller.formBuilder.problem = nil }
        .onAppear { controller.formBuilder.confirmSigned = { signedForm = SignedFormChange(goOn: $0) } }
    }

    private func showFieldSettings(_ f: FormFieldBox) {
        controller.formBuilder.whenAgreed { fieldSettings = f }
    }

    private func withDialogs(_ view: some View) -> some View {
        view
        .sheet(item: $textEdit) { edit in
            TextEditSheet(document: document, edit: edit) { result, restyled in
                // another font was asked for with a change of the look
                if let font = result.substitute, !restyled {
                    notice = tr("The PDF's own font lacks some of these characters, so part of the text is in {font}.",
                                ["font": font.components(separatedBy: ", ").map { tr($0) }.joined(separator: ", ")])
                } else { notice = result.narrowed < 1 ? tr("The text was made narrower to fit.") : nil }
            }
        }
        .alert(tr("Change signed document?"), isPresented: Binding(get: { signedEdit != nil }, set: { if !$0 { signedEdit = nil } }), presenting: signedEdit) { edit in
            Button(tr("Continue")) { textEdit = edit }
            Button(tr("Cancel"), role: .cancel) {}
        } message: { _ in Text(tr("This document is digitally signed. Changing its text makes the signature invalid. Continue?")) }
        .sheet(item: $share) { item in ActivityView(items: [item.url]) }
        .fileImporter(isPresented: $pickCompare, allowedContentTypes: [.pdf]) { result in
            guard case .success(let url) = result else { return }
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            if let other = StudioDocument(url: url) { comparison = Comparison(other: other) } else { failure = tr("Couldn't open \"{name}\".", ["name": url.lastPathComponent]) }
        }
        .fullScreenCover(item: $comparison) { PDFStudioCompareView(first: document, second: $0.other) }
        .sheet(isPresented: $showScale) {
            ScaleSheet(scale: $measureScale, selected: document.selectedID.flatMap(document.annotation(id:))) { next, factor in
                // like the web: changing the scale re-scales the selected measurement too
                if let id = document.selectedID, document.annotation(id: id)?.measure != nil {
                    var m = next.measureScale
                    if let factor { m.factor = factor }
                    document.update(id) { $0.measure = m }
                }
            }
        }
        .onChange(of: measureScale) { _, s in
            if let d = try? JSONEncoder().encode(s) { UserDefaults.standard.set(d, forKey: "pdfstudio.scale") }
        }
        .confirmationDialog(tr("Apply {n} redaction(s)?", ["n": document.redactionMarks.count]), isPresented: $confirmRedaction, titleVisibility: .visible) {
            Button(tr("Apply redactions"), role: .destructive) { applyRedactions() }
            Button(tr("Cancel"), role: .cancel) {}
        } message: {
            Text(tr("The document is sent to the PDF Studio server, which permanently removes the text, images and drawings under the marks and cleans hidden information. You then get a redacted copy; this document is not changed."))
        }
        .alert(tr("Something went wrong"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button(tr("OK"), role: .cancel) {}
        } message: { Text(failure ?? "") }
        .alert(textPrompt?.title ?? "", isPresented: Binding(get: { textPrompt != nil }, set: { if !$0 { textPrompt = nil } })) {
            TextField("", text: Binding(get: { textPrompt?.text ?? "" }, set: { textPrompt?.text = $0 }), axis: .vertical)
            Button(tr("Cancel"), role: .cancel) { textPrompt?.done(nil); textPrompt = nil }
            Button(tr("OK")) { textPrompt?.done(textPrompt?.text ?? ""); textPrompt = nil }
        }
    }

    // MARK: pieces

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .topBarTrailing) {
            Button { document.undo() } label: { Label(tr("Undo"), systemImage: "arrow.uturn.backward") }.disabled(!document.canUndo)
            Button { document.redo() } label: { Label(tr("Redo"), systemImage: "arrow.uturn.forward") }.disabled(!document.canRedo)
            Button { showSearch = true } label: { Label(tr("Search"), systemImage: "magnifyingglass") }
            Button { showComments = true } label: { Label(tr("Comments"), systemImage: "text.bubble") }
            Button { showThumbnails.toggle() } label: { Label(tr("Pages"), systemImage: "square.grid.2x2") }
            Menu {
                // shown only with a server and marks to apply (in this menu so it stays reachable on narrow screens)
                if server != nil, !document.redactionMarks.isEmpty, !isShared {
                    Button(tr("Apply {n} redaction(s)…", ["n": document.redactionMarks.count]), systemImage: "eraser.line.dashed") { confirmRedaction = true }
                        .disabled(busy != nil)
                    Divider()
                }
                if document.pdf.outlineRoot != nil { Button(tr("Outline…"), systemImage: "list.bullet.indent") { outline = document.outline } }
                Button(tr("Compare with another PDF…"), systemImage: "rectangle.split.2x1") { pickCompare = true }
                Button(tr("Edit pages…"), systemImage: "rectangle.stack") { showPages = true }.disabled(!document.permissions.assemble || isShared)
                if server != nil {
                    Button(tr("Recognise text…"), systemImage: "text.viewfinder") { showOcr = true }.disabled(busy != nil || !document.permissions.modify || isShared)
                    Button(tr("Sign digitally…"), systemImage: "signature") {
                        let view = controller.view?.pdfView
                        signing = SigningPage(id: view?.currentPage.flatMap(document.pdf.position) ?? 0)
                    }.disabled(busy != nil || document.isPasswordProtected || isShared)
                    Button(tr("Check signatures…"), systemImage: "checkmark.seal") { showSignatures = true }
                }
                Divider()
                if document.isSigned {
                    Text(document.keepsSignatures ? tr("The signature stays valid in the editable copy") : tr("These changes break the signature"))
                }
                Button(tr("Share PDF (editable annotations)"), systemImage: "square.and.arrow.up") { export(.editable) }
                Button(tr("Share flattened PDF"), systemImage: "doc.richtext") { export(.flattened) }.disabled(!document.permissions.modify)
                Button(tr("Export XFDF"), systemImage: "chevron.left.forwardslash.chevron.right") { exportText(document.exportXFDF(), ext: "xfdf") }
                Button(tr("Export JSON"), systemImage: "curlybraces") {
                    if let d = try? document.exportJSON() { exportText(String(decoding: d, as: UTF8.self), ext: "json") }
                }
            } label: { Label(tr("Share and more"), systemImage: "square.and.arrow.up") }.disabled(document.isLocked)
        }
    }

    /// Shown instead of the tools when the owner of a protected PDF forbids marks.
    private var ownerBar: some View {
        HStack {
            Text(tr("The owner of this PDF doesn't allow changes.")).font(.footnote)
            Spacer()
            Button(tr("Owner password…")) { askOwner = true }.font(.footnote)
        }
        .padding(.horizontal, 16).padding(.vertical, 12).background(.bar)
    }

    private var toolPalette: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(StudioTool.allCases.filter { $0 != .editText && $0 != .buildForm || !isShared }) { t in
                        Button {
                            choose(t)
                        } label: {
                            Image(systemName: t.symbol)
                                .font(.system(size: 18))
                                .frame(width: 40, height: 36)
                                .background(tool == t ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .accessibilityLabel(t.title)
                        .accessibilityAddTraits(tool == t ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 12)
            }
            if tool == .buildForm { FormKindsBar(builder: controller.formBuilder) { controller.view?.addFieldInMiddle() } } else { styleBar }
        }
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var styleBar: some View {
        ScrollView(.horizontal, showsIndicators: false) { HStack(spacing: 10) {
            ForEach(Self.colors, id: \.self) { c in
                Circle().fill(Color(uiColor: UIColor(hex: c)))
                    .frame(width: 24, height: 24)
                    .overlay(Circle().strokeBorder(Color.primary.opacity(0.3))) // black on a dark screen
                    .overlay(Circle().stroke(Color.primary, lineWidth: style.color == c ? 2 : 0).padding(-3))
                    .onTapGesture { setColor(c) }
                    .accessibilityLabel(Self.colorNames[c].map { tr($0) } ?? tr("Colour {name}", ["name": c]))
                    .accessibilityAddTraits(style.color == c ? [.isButton, .isSelected] : .isButton)
            }
            Spacer(minLength: 12)
            if tool == .stamp {
                Menu(style.stampText) { ForEach(Self.stamps, id: \.self) { s in Button(s) { style.stampText = s } } }
                    .font(.footnote.bold())
            }
            if tool == .signature {
                Button(signature == nil ? tr("Create") : tr("Change")) { showSignaturePad = true }.font(.footnote)
            }
            if tool.isMeasurement || document.selectedID.flatMap(document.annotation(id:))?.measure != nil {
                Button { showScale = true } label: { Label { Text(measureScale.summary).leftToRight() } icon: { Image(systemName: "ruler") } }
                    .font(.footnote).accessibilityLabel(tr("Measurement scale: {scale}", ["scale": measureScale.summary]))
            }
            if [.ink, .rect, .ellipse, .line, .arrow, .distance, .perimeter, .area].contains(tool) {
                Stepper(value: $style.strokeWidth, in: 0.5...12, step: 0.5) { Text("\(style.strokeWidth, specifier: "%.1f")").font(.footnote.monospacedDigit()).accessibilityLabel(tr("Line width")) }
                    .fixedSize()
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 4) } // room for the ring round the chosen colour
    }

    private func selectionBar(_ a: Annotation) -> some View {
        HStack {
            Text(a.kind.title).font(.footnote.bold())
            if a.kind.isMeasurement { Text(Measure.label(a)).font(.footnote.monospacedDigit()).leftToRight() }
            Text(tr("p.{page} · {author}", ["page": a.page + 1, "author": a.author])).accessibilityLabel(tr("{name}, page {n}", ["name": a.author, "n": a.page + 1])).font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button(tr("Comment")) {
                textPrompt = TextPrompt(title: tr("Comment"), text: a.comment ?? "") { t in
                    guard let t else { return }
                    document.update(a.id) { $0.comment = t.isEmpty ? nil : t }
                }
            }
            Button(role: .destructive) { document.remove(a.id) } label: { Image(systemName: "trash") }.accessibilityLabel(tr("Delete"))
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.thinMaterial)
    }

    private func hintPill(_ text: String?, action: @escaping () -> Void) -> some View {
        Group {
            if let text {
                Text(text).font(.footnote).padding(.horizontal, 12).padding(.vertical, 6).background(.thinMaterial, in: Capsule())
            } else {
                Button(tool.title, systemImage: tool.symbol, action: action)
                    .buttonStyle(.borderedProminent).clipShape(Capsule())
            }
        }
        .padding(.top, 8)
    }

    private var measurePill: some View {
        let d = controller.measureDraft
        return HStack(spacing: 8) {
            if let d, !d.points.isEmpty {
                Text(d.points.count >= 2 ? d.label(scale: measureScale.measureScale) : tr("Tap the next point")).font(.footnote.monospacedDigit())
                Button { controller.view?.removeLastMeasurePoint() } label: { Image(systemName: "arrow.uturn.backward") }
                    .accessibilityLabel(tr("Remove last point"))
                Button(tr("Cancel")) { controller.view?.cancelMeasurement() }.font(.footnote)
                Button(tr("Finish")) { controller.view?.finishMeasurement() }
                    .font(.footnote.bold()).buttonStyle(.borderedProminent).disabled(!d.canFinish)
            } else {
                Text(tool == .area ? tr("Tap points to measure an area, then Finish") : tr("Tap points to measure a perimeter, then Finish")).font(.footnote)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.thinMaterial, in: Capsule())
        .padding(.top, 8)
    }

    private func notePill(_ text: String) -> some View {
        Text(text).font(.footnote).multilineTextAlignment(.center)
            .padding(.horizontal, 12).padding(.vertical, 6).background(.thinMaterial, in: Capsule()).padding(.top, 8)
    }

    private func applyRedactions() {
        guard let server else { return }
        busy = tr("Redacting…")
        Task {
            defer { busy = nil }
            do {
                let (doc, r) = try await document.applyRedactions(using: server)
                tool = .select
                onRedacted(doc)
                let cleaned = r.sanitized.isEmpty ? "—" : r.sanitized.joined(separator: ", ")
                notice = tr("Redacted {regions} area(s) on {pages} page(s); removed {removed} overlapping annotation(s); hidden information cleaned: {cleaned}. Share to save the redacted file.",
                            ["regions": r.regions, "pages": r.pages.count, "removed": r.annotationsRemoved, "cleaned": cleaned])
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private struct SigningPage: Identifiable { let id: Int }

    private func sign(_ options: PDFStudioServer.SignOptions) {
        guard let server else { return }
        busy = tr("Signing…")
        Task {
            defer { busy = nil }
            do {
                let (doc, r) = try await document.sign(using: server, options: options)
                tool = .select
                onRedacted(doc)
                notice = r.development ? tr("Signed by {signer} (development certificate). Share to save the signed file.", ["signer": r.signer])
                    : tr("Signed by {signer}. Share to save the signed file.", ["signer": r.signer])
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func recognize(_ languages: [String]) {
        guard let server else { return }
        busy = tr("Recognising text…")
        Task {
            defer { busy = nil }
            do {
                let (doc, r) = try await document.recognizeText(using: server, languages: languages)
                guard !r.ocrPages.isEmpty else { notice = tr("Every page already contains text; nothing to recognise."); return }
                tool = .select
                onRedacted(doc)
                notice = tr("Text recognised on {n} page(s). You can search and copy it now.", ["n": r.ocrPages.count])
            } catch {
                failure = error.localizedDescription
            }
        }
    }

    private func editText(_ page: Int, _ block: EditableBlock, _ line: EditableLine) {
        notice = block.locked == nil ? nil : tr("This text can't be edited, because the PDF doesn't say which letters it shows.")
        guard block.locked == nil else { return }
        let edit = TextEdit(page: page, block: block, line: line)
        if document.keepsSignatures { signedEdit = edit } else { textEdit = edit }
    }

    private func choose(_ t: StudioTool) {
        if t == .editText || t == .buildForm, !document.permissions.modify { askOwner = true; return }
        notice = nil
        tool = t
        document.selectedID = nil
        switch t {
        case .highlight: style.color = "#ffd84d"
        case .underline, .strikeout: style.color = "#e5484d"
        case .signature where signature == nil: showSignaturePad = true
        default: if style.color == "#ffd84d" { style.color = "#e5484d" }
        }
    }

    private func setColor(_ c: String) {
        style.color = c
        if let id = document.selectedID { document.update(id) { $0.color = c } }
    }

    private func export(_ mode: StudioDocument.SaveMode) {
        controller.view?.endEditing(true)
        Task {
            // a form that was only looked at is saved as it is
            let problems = await document.checkForm()
            if document.isFormStarted, !problems.isEmpty { unfinished = mode } else { write(mode) }
        }
    }

    private func write(_ mode: StudioDocument.SaveMode) {
        guard let data = document.pdfData(mode) else { failure = tr("This document couldn't be saved."); return }
        exportData(data, suffix: mode == .editable ? "annotated" : "flattened")
    }

    private func exportData(_ data: Data, suffix: String) {
        let base = (document.name as NSString).deletingPathExtension
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(base)-\(suffix).pdf")
        try? data.write(to: url)
        share = ShareItem(url: url)
    }

    private func exportText(_ text: String, ext: String) {
        let base = (document.name as NSString).deletingPathExtension
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(base)-annotations.\(ext)")
        try? text.write(to: url, atomically: true, encoding: .utf8)
        share = ShareItem(url: url)
    }
}

/// Scale for new measurements (web measure bar): paper length = real-world length, precision, and calibrating
/// from a selected distance measurement drawn over a known length.
struct ScaleSheet: View {
    @Binding var scale: MeasureScaleSetting
    let selected: Annotation?
    /// The new setting, and the exact factor when calibrated.
    var onChange: (MeasureScaleSetting, Double?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var realLength = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField(tr("Paper"), value: value(\.paperValue), format: .number).keyboardType(.decimalPad)
                        Picker("", selection: binding(\.paperUnit)) { ForEach(MeasureScaleSetting.paperUnitNames, id: \.self) { Text($0) } }.labelsHidden()
                    }
                    HStack {
                        Text("=")
                        TextField(tr("Real world"), value: value(\.worldValue), format: .number).keyboardType(.decimalPad)
                        Picker("", selection: binding(\.worldUnit)) { ForEach(MeasureScaleSetting.worldUnits, id: \.self) { Text($0) } }.labelsHidden()
                    }
                    Picker(tr("Precision"), selection: binding(\.precision)) { ForEach(0...3, id: \.self) { Text("\($0)") } }
                } header: {
                    Text(selected?.measure != nil ? tr("Scale (also applied to the selected measurement)") : tr("Scale"))
                } footer: {
                    Text(tr("Length on the page = length in the real world, e.g. 1 in = 10 ft."))
                }
                if let a = selected, a.kind == .distance {
                    Section {
                        HStack {
                            TextField(tr("Real length in {unit}", ["unit": scale.worldUnit]), text: $realLength).keyboardType(.decimalPad)
                            Button(tr("Calibrate")) {
                                guard let v = Double(realLength.replacingOccurrences(of: ",", with: ".")),
                                      let (next, factor) = scale.calibrated(to: a, realLength: v) else { return }
                                scale = next
                                onChange(next, factor)
                                realLength = ""
                            }
                        }
                    } footer: {
                        Text(tr("Enter the real length of the selected distance measurement to set the scale from it."))
                    }
                }
            }
            .navigationTitle(tr("Measurement scale"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Reset")) { set(.default) } }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
        .viewerLanguage()
    }

    private func set(_ next: MeasureScaleSetting) {
        scale = next
        onChange(next, nil)
    }

    private func binding<T>(_ key: WritableKeyPath<MeasureScaleSetting, T>) -> Binding<T> {
        Binding(get: { scale[keyPath: key] }, set: { var n = scale; n[keyPath: key] = $0; set(n) })
    }

    /// Positive numbers only, as the web's inputs.
    private func value(_ key: WritableKeyPath<MeasureScaleSetting, Double>) -> Binding<Double> {
        Binding(get: { scale[keyPath: key] }, set: { v in guard v > 0 else { return }; var n = scale; n[keyPath: key] = v; set(n) })
    }
}

struct TextPrompt {
    var title: String
    var text: String
    var done: (String?) -> Void
}

/// A change of the form that waits until it is agreed that the signature becomes invalid.
struct SignedFormChange {
    let goOn: () -> Void
}

struct Comparison: Identifiable {
    let id = UUID()
    let other: StudioDocument
}

struct ShareItem: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController { UIActivityViewController(activityItems: items, applicationActivities: nil) }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct ThumbnailStrip: UIViewRepresentable {
    weak var pdfView: PDFView?
    func makeUIView(context: Context) -> PDFThumbnailView {
        let v = PDFThumbnailView()
        v.layoutMode = .horizontal
        v.thumbnailSize = CGSize(width: 44, height: 60) // the current page is drawn half as large again
        v.backgroundColor = .secondarySystemBackground
        v.pdfView = pdfView
        v.traitOverrides.layoutDirection = .leftToRight // the pages keep their order
        return v
    }
    func updateUIView(_ v: PDFThumbnailView, context: Context) { v.pdfView = pdfView }
}

// MARK: - Sheets

struct SearchSheet: View {
    @ObservedObject var document: StudioDocument
    weak var pdfView: PDFView?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [PDFSelection] = []

    var body: some View {
        NavigationStack {
            List(Array(results.enumerated()), id: \.offset) { _, sel in
                Button {
                    pdfView?.go(to: sel)
                    pdfView?.setCurrentSelection(sel, animate: true)
                    dismiss()
                } label: {
                    VStack(alignment: .leading) {
                        Text(tr("Page {n}", ["n": (sel.pages.first.flatMap(document.pdf.position) ?? 0) + 1])).font(.caption).foregroundStyle(.secondary)
                        Text(context(sel)).lineLimit(2)
                    }
                }
            }
            .overlay { if !query.isEmpty && results.isEmpty { ContentUnavailableView(tr("No results for \"{text}\"", ["text": query]), systemImage: "magnifyingglass") } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always))
            .onChange(of: query) { _, q in
                results = q.count < 2 ? [] : document.pdf.findString(q, withOptions: [.caseInsensitive, .diacriticInsensitive])
                pdfView?.highlightedSelections = results
                if q.count >= 2 { UIAccessibility.post(notification: .announcement, argument: tr("{n} results", ["n": results.count])) }
            }
            .navigationTitle(query.count < 2 ? tr("Search") : tr("{n} results", ["n": results.count]))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Done")) { dismiss() } }
        }
        .viewerLanguage()
    }

    private func context(_ sel: PDFSelection) -> String {
        guard let s = sel.copy() as? PDFSelection else { return sel.string ?? "" }
        s.extend(atStart: 30)
        s.extend(atEnd: 40)
        return (s.string ?? "").replacingOccurrences(of: "\n", with: " ")
    }
}

struct CommentsSheet: View {
    @ObservedObject var document: StudioDocument
    weak var pdfView: PDFView?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(document.annotations.sorted { ($0.page, $0.createdAt) < ($1.page, $1.createdAt) }) { a in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Circle().fill(Color(uiColor: UIColor(hex: a.color))).frame(width: 10, height: 10)
                            Text(a.kind.title).bold()
                            Text(tr("p.{page} · {author}", ["page": a.page + 1, "author": a.author])).accessibilityLabel(tr("{name}, page {n}", ["name": a.author, "n": a.page + 1])).font(.caption).foregroundStyle(.secondary)
                            Spacer()
                            Button { go(a) } label: { Image(systemName: "arrow.forward.circle") }.buttonStyle(.borderless).accessibilityLabel(tr("Go to page {n}", ["n": a.page + 1]))
                        }
                        if let t = a.text, a.kind == .freetext { Text(t).font(.callout).foregroundStyle(.secondary) }
                        if a.kind.isMeasurement { Text(Measure.label(a)).leftToRight().font(.callout).foregroundStyle(.secondary) }
                        TextField(tr("Add a comment"), text: Binding(
                            get: { a.comment ?? "" },
                            set: { v in document.update(a.id) { $0.comment = v.isEmpty ? nil : v } }
                        ), axis: .vertical)
                        Picker(tr("Status"), selection: Binding(get: { a.status }, set: { s in document.update(a.id) { $0.status = s } })) {
                            ForEach(ReviewStatus.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                    }
                    .padding(.vertical, 4)
                }
                .onDelete { idx in
                    let sorted = document.annotations.sorted { ($0.page, $0.createdAt) < ($1.page, $1.createdAt) }
                    idx.map { sorted[$0].id }.forEach(document.remove)
                }
            }
            .overlay { if document.annotations.isEmpty { ContentUnavailableView(tr("No annotations"), systemImage: "text.bubble") } }
            .navigationTitle(tr("Annotations"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button(tr("Done")) { dismiss() } }
        }
        .viewerLanguage()
    }

    private func go(_ a: Annotation) {
        document.selectedID = a.id
        if let page = document.pdf.page(at: a.page) {
            pdfView?.go(to: document.geometry(page: a.page).toPDF(a.bounds), on: page)
        }
        dismiss()
    }
}

/// Draw a signature with a finger or Apple Pencil.
struct SignaturePad: View {
    var onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var strokes: [[CGPoint]] = []
    @State private var current: [CGPoint] = []
    @State private var ink = Color(red: 0.1, green: 0.17, blue: 0.43)

    var body: some View {
        NavigationStack {
            VStack {
                Canvas { ctx, _ in
                    for s in strokes + [current] where s.count > 1 {
                        var p = Path(); p.addLines(s)
                        ctx.stroke(p, with: .color(ink), style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                    }
                }
                .frame(height: 220)
                .background(Color.white, in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [5])))
                .gesture(DragGesture(minimumDistance: 0)
                    .onChanged { current.append($0.location) }
                    .onEnded { _ in strokes.append(current); current = [] })
                .leftToRight() // points are drawn and saved as they were touched
                .padding()
                Text(tr("Sign above")).font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            .navigationTitle(tr("Signature"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() } }
                ToolbarItem(placement: .principal) { ColorPicker(tr("Ink"), selection: $ink).labelsHidden() }
                ToolbarItem(placement: .destructiveAction) { Button(tr("Clear")) { strokes = []; current = [] }.disabled(strokes.isEmpty) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(tr("Use")) { if let png = render() { onDone(png) }; dismiss() }.disabled(strokes.isEmpty)
                }
            }
        }
        .presentationDetents([.medium])
        .viewerLanguage()
    }

    /// Renders the strokes cropped to their bounds, at 3x, as a PNG data URL.
    private func render() -> String? {
        let pts = strokes.flatMap { $0 }
        guard let minX = pts.map(\.x).min(), let maxX = pts.map(\.x).max(),
              let minY = pts.map(\.y).min(), let maxY = pts.map(\.y).max() else { return nil }
        let pad: CGFloat = 6
        let size = CGSize(width: maxX - minX + pad * 2, height: maxY - minY + pad * 2)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            let c = ctx.cgContext
            c.setStrokeColor(UIColor(ink).cgColor)
            c.setLineWidth(3); c.setLineCap(.round); c.setLineJoin(.round)
            for s in strokes where s.count > 1 {
                c.addLines(between: s.map { CGPoint(x: $0.x - minX + pad, y: $0.y - minY + pad) })
                c.strokePath()
            }
        }
        return img.cgImage.flatMap(pngDataURL)
    }
}
#endif
