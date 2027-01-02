#if canImport(UIKit)
import Combine
import PDFKit
import UIKit

public enum StudioTool: String, CaseIterable, Identifiable, Sendable {
    case select, highlight, underline, strikeout, freetext, note, ink, rect, ellipse, line, arrow, stamp, signature
    case distance, perimeter, area, redact, editText, buildForm

    public var id: String { rawValue }
    var kind: AnnotationKind? { AnnotationKind(rawValue: rawValue) }
    /// Tools that draw on the page with touches (as opposed to text selection or tapping annotations).
    var drawsOnPage: Bool { self != .select && self != .editText && !isTextMarkup }
    var isTextMarkup: Bool { self == .highlight || self == .underline || self == .strikeout }
    /// Distance, perimeter and area: new marks get the viewer's measurement scale.
    public var isMeasurement: Bool { self == .distance || self == .perimeter || self == .area }
    /// Perimeter and area: placed by tapping points, then finished (`StudioPDFView.finishMeasurement()`).
    public var placesPoints: Bool { self == .perimeter || self == .area }

    public var title: String {
        switch self {
        case .select: tr("Select"); case .highlight: tr("Highlight"); case .underline: tr("Underline"); case .strikeout: tr("Strikeout")
        case .freetext: tr("Text"); case .note: tr("Note"); case .ink: tr("Pen"); case .rect: tr("Rectangle"); case .ellipse: tr("Ellipse")
        case .line: tr("Line"); case .arrow: tr("Arrow"); case .stamp: tr("Stamp"); case .signature: tr("Signature"); case .redact: tr("Redact")
        case .distance: tr("Distance"); case .perimeter: tr("Perimeter"); case .area: tr("Area"); case .editText: tr("Edit text")
        case .buildForm: tr("Build a form")
        }
    }

    public var symbol: String {
        switch self {
        case .select: "hand.point.up.left"; case .highlight: "highlighter"; case .underline: "underline"; case .strikeout: "strikethrough"
        case .freetext: "textformat"; case .note: "note.text"; case .ink: "pencil.tip"; case .rect: "rectangle"; case .ellipse: "circle"
        case .line: "line.diagonal"; case .arrow: "arrow.up.right"; case .stamp: "seal"; case .signature: "signature"; case .redact: "rectangle.fill.badge.xmark"
        case .distance: "ruler"; case .perimeter: "point.3.connected.trianglepath.dotted"; case .area: "pentagon"; case .editText: "character.cursor.ibeam"
        case .buildForm: "rectangle.and.pencil.and.ellipsis"
        }
    }
}

public struct StudioToolStyle: Equatable, Sendable {
    public var color = "#e5484d"
    public var opacity = 1.0
    public var strokeWidth = 2.0
    public var fontSize = 14.0
    public var stampText = "APPROVED"
    public init() {}
}

/// PDFView that adds Highlight / Underline / Strikeout to the text-selection menu and can
/// suppress copying for secure viewing.
public final class StudioPDFKitView: PDFView {
    var onMarkup: ((AnnotationKind) -> Void)?
    var markupEnabled = true
    var copyEnabled = true

    public override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        if !copyEnabled {
            builder.remove(menu: .standardEdit)
            builder.remove(menu: .share)
            builder.remove(menu: .lookup)
        }
        guard markupEnabled, currentSelection?.string?.isEmpty == false else { return }
        let items: [(String, String, AnnotationKind)] = [(tr("Highlight"), "highlighter", .highlight), (tr("Underline"), "underline", .underline), (tr("Strikeout"), "strikethrough", .strikeout)]
        let actions = items.map { title, symbol, kind in
            UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in self?.onMarkup?(kind) }
        }
        builder.insertChild(UIMenu(options: .displayInline, children: actions), atStartOfMenu: .root)
    }

    public override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if !copyEnabled, [#selector(copy(_:)), #selector(selectAll(_:)), NSSelectorFromString("_share:"), NSSelectorFromString("_define:")].contains(action) {
            return false
        }
        return super.canPerformAction(action, withSender: sender)
    }
}

/// The interactive page surface: PDFKit for display plus an overlay for drawing tools.
public final class StudioPDFView: UIView, UIGestureRecognizerDelegate {
    public let pdfView = StudioPDFKitView()
    private let overlay = DrawingOverlay()
    /// What two fingers took hold of: the page, the spot on it, and the zoom then.
    private var held: (page: PDFPage, point: CGPoint, scale: CGFloat)?
    private let selectionLayer = CAShapeLayer()
    private var bag = Set<AnyCancellable>()
    private var scrollObservation: NSKeyValueObservation?

    public private(set) var document: StudioDocument?
    public var tool: StudioTool = .select { didSet { toolChanged() } }
    public var style = StudioToolStyle()
    public var author = "Me"
    /// PNG data URL used by the Signature tool.
    public var signatureImage: String?
    /// Viewer-only: no tools, no selecting or moving annotations, no markup menu.
    public var isReadOnly = false { didSet { toolChanged() } }
    /// When false, text can't be selected or copied (for protected documents).
    public var allowsTextSelection = true { didSet { applyTextSelectionPolicy() } }
    /// Asks the host for text (free text, notes). Call the completion with nil to cancel.
    public var requestText: ((_ title: String, _ initial: String, _ completion: @escaping (String?) -> Void) -> Void)?
    /// Called when a tool that places one item (note, stamp, signature) has been used.
    public var onToolFinished: (() -> Void)?
    public var onSelectionChanged: ((Bool) -> Void)?
    /// Scale given to new distance, perimeter and area measurements.
    public var measureScale = MeasureScaleSetting.default
    /// The perimeter or area being placed (points tapped so far), or nil.
    public private(set) var measureDraft: MeasureDraft? {
        didSet { if measureDraft != oldValue { updateOverlays(); onMeasureDraftChanged?(measureDraft) } }
    }
    public var onMeasureDraftChanged: ((MeasureDraft?) -> Void)?
    /// With the Edit text tool: a paragraph was tapped (also one that is `locked`), on this one of its lines.
    public var onEditText: ((_ page: Int, _ block: EditableBlock, _ line: EditableLine) -> Void)? {
        didSet { if (onEditText == nil) != (oldValue == nil) { forgetText(); updateEditableText() } }
    }
    /// The same line by line: used, and lines are outlined instead of paragraphs, while `onEditText` is nil.
    public var onEditLine: ((_ page: Int, _ line: EditableLine) -> Void)?
    /// With the Edit text tool: whether the page in view has text to edit.
    public var onEditableTextChanged: ((Bool) -> Void)?
    /// The Build a form tool: what drawing adds, the fields and the selected one.
    public var formBuilder = FormBuilder() { didSet { if formBuilder !== oldValue { followFormBuilder() } } }
    /// With the Build a form tool: the selected field was tapped again, or a field was activated with VoiceOver.
    public var onFieldSettings: ((FormFieldBox) -> Void)?
    private var formBag = Set<AnyCancellable>()
    private let fieldLayer = CAShapeLayer()
    private var fieldDrag: FieldDrag?
    /// Around the field whose problem is shown.
    private let problemLayer = CAShapeLayer()
    private var problem: FormProblem?
    /// What can be tapped: a paragraph with its lines, or one line.
    private struct EditableText {
        let block: EditableBlock?, lines: [EditableLine]
        var quad: [CGPoint] { block?.quad ?? lines[0].quad }
        var locked: EditableLine.Lock? { block?.locked ?? lines[0].locked }
        var label: String { lines.count > 1 ? tr("Edit paragraph: {text}", ["text": block?.text ?? ""]) : tr("Edit line: {text}", ["text": lines[0].text]) }
    }
    private var editableText: [Int: [EditableText]] = [:]
    private var readingPages = Set<Int>()
    /// kept while nothing moves: VoiceOver asks for them one by one
    private var lineButtons: [LineElement]?
    private var markElements: [String: MarkElement] = [:]
    private let linesLayer = CAShapeLayer(), lockedLinesLayer = CAShapeLayer()
    private let linkBlocker = LinkBlocker()
    private weak var hostDelegate: PDFViewDelegate?
    private let pointTap = UITapGestureRecognizer()
    private let draftLayer = CAShapeLayer()
    private let draftLabel = CATextLayer()

    public override init(frame: CGRect) {
        super.init(frame: frame)
        traitOverrides.layoutDirection = .leftToRight // pages and what is drawn on them don't mirror
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.pageShadowsEnabled = true
        pdfView.backgroundColor = .secondarySystemBackground
        pdfView.translatesAutoresizingMaskIntoConstraints = false
        overlay.translatesAutoresizingMaskIntoConstraints = false
        addSubview(pdfView)
        addSubview(overlay)
        for v in [pdfView, overlay] {
            NSLayoutConstraint.activate([
                v.leadingAnchor.constraint(equalTo: leadingAnchor), v.trailingAnchor.constraint(equalTo: trailingAnchor),
                v.topAnchor.constraint(equalTo: topAnchor), v.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
        }
        selectionLayer.fillColor = UIColor.clear.cgColor
        selectionLayer.strokeColor = UIColor.systemBlue.cgColor
        selectionLayer.lineWidth = 1.5
        selectionLayer.lineDashPattern = [5, 3]
        overlay.layer.addSublayer(selectionLayer)
        for l in [linesLayer, lockedLinesLayer] {
            l.lineWidth = 1
            l.strokeColor = UIColor.systemBlue.cgColor
            l.fillColor = UIColor.systemBlue.withAlphaComponent(0.08).cgColor
            overlay.layer.addSublayer(l)
        }
        lockedLinesLayer.strokeColor = UIColor.systemGray.cgColor
        lockedLinesLayer.fillColor = UIColor.clear.cgColor
        lockedLinesLayer.lineDashPattern = [4, 3]
        fieldLayer.lineWidth = 2
        fieldLayer.strokeColor = UIColor.systemBlue.cgColor
        fieldLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.2).cgColor
        overlay.layer.addSublayer(fieldLayer)
        problemLayer.lineWidth = 2
        problemLayer.strokeColor = UIColor.systemRed.cgColor
        problemLayer.fillColor = UIColor.clear.cgColor
        overlay.layer.addSublayer(problemLayer)
        for name in [UITextField.textDidBeginEditingNotification, UITextView.textDidBeginEditingNotification] {
            // PDFKit puts the field in its place only after it has become active
            NotificationCenter.default.publisher(for: name).receive(on: DispatchQueue.main).sink { [weak self] in self?.startedTyping($0.object as? UIView) }.store(in: &typing)
        }
        followFormBuilder()
        draftLayer.fillColor = UIColor.clear.cgColor
        draftLayer.lineCap = .round
        draftLayer.lineJoin = .round
        overlay.layer.addSublayer(draftLayer)
        draftLabel.fontSize = 12
        draftLabel.alignmentMode = .center
        draftLabel.backgroundColor = UIColor.white.withAlphaComponent(0.9).cgColor
        draftLabel.cornerRadius = 3
        draftLabel.contentsScale = UIScreen.main.scale
        draftLabel.isHidden = true
        overlay.layer.addSublayer(draftLabel)
        overlay.host = self
        overlay.clipsToBounds = true
        overlay.isUserInteractionEnabled = false
        // perimeter / area vertices: a recogniser also catches very quick taps that raw touches can lose
        pointTap.addTarget(self, action: #selector(handlePointTap(_:)))
        pointTap.isEnabled = false
        overlay.addGestureRecognizer(pointTap)
        // PDFKit's own zooming doesn't see touches on the overlay
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(twoFingers)), twoFingerPan = UIPanGestureRecognizer(target: self, action: #selector(twoFingers))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        for g in [pinch, twoFingerPan] {
            g.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
            g.delegate = overlay
            overlay.addGestureRecognizer(g)
        }

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
        tap.delegate = self
        pdfView.addGestureRecognizer(tap)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        pdfView.addGestureRecognizer(pan)
        movePan = pan
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.delegate = self
        pdfView.addGestureRecognizer(doubleTap)

        pdfView.onMarkup = { [weak self] kind in self?.applyMarkup(kind) }
        NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: pdfView)
            .merge(with: NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdfView))
            .sink { [weak self] _ in self?.updateOverlays(); self?.sharpenMarksSoon() }.store(in: &bag)
        NotificationCenter.default.publisher(for: .PDFViewSelectionChanged, object: pdfView)
            .sink { [weak self] _ in
                guard let self else { return }
                self.onSelectionChanged?(self.pdfView.currentSelection?.string?.isEmpty == false)
            }.store(in: &bag)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private weak var movePan: UIPanGestureRecognizer?
    private var typing = Set<AnyCancellable>()

    // MARK: - Filling in a form

    /// The box that is being typed in: PDFKit puts a text field over it.
    private func box(under field: UIView?) -> PDFAnnotation? {
        guard let field, field.isDescendant(of: pdfView) else { return nil }
        let middle = field.convert(CGPoint(x: field.bounds.midX, y: field.bounds.midY), to: pdfView)
        guard let page = pdfView.page(for: middle, nearest: true) else { return nil }
        let point = pdfView.convert(middle, to: page)
        return page.annotations.last { $0.type == "Widget" && $0.widgetFieldType != .button && $0.bounds.contains(point) }
    }

    private func typingField(in view: UIView) -> UIView? {
        if view.isFirstResponder, view is UITextField || view is UITextView { return view }
        for v in view.subviews { if let found = typingField(in: v) { return found } }
        return nil
    }

    private func startedTyping(_ field: UIView?) {
        guard let w = box(under: field), let (rules, isNumber) = document?.entry(in: w) else { return }
        if let field = field as? UITextField {
            if case .date(let pattern)? = rules?.format { field.placeholder = pattern }
            if isNumber, field.keyboardType != .numbersAndPunctuation { field.keyboardType = .numbersAndPunctuation; field.reloadInputViews() }
        } else if let field = field as? UITextView, isNumber, field.keyboardType != .numbersAndPunctuation {
            field.keyboardType = .numbersAndPunctuation
            field.reloadInputViews()
        }
    }

    /// Goes to the field and outlines it. nil takes the outline away.
    func show(_ problem: FormProblem?) {
        self.problem = problem
        if let problem, let (index, box) = document?.place(of: problem), let page = document?.pdf.page(at: index) {
            pdfView.go(to: box.insetBy(dx: -20, dy: -60), on: page)
        }
        updateOverlays()
    }

    private func drawProblem() {
        guard let problem, let (index, box) = document?.place(of: problem), let doc = document, let r = viewRect(doc.geometry(page: index).toPage(box), page: index) else {
            if problemLayer.path != nil { problemLayer.path = nil }
            return
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        problemLayer.frame = overlay.bounds
        problemLayer.path = UIBezierPath(roundedRect: overlay.convert(r, from: self).insetBy(dx: -2, dy: -2), cornerRadius: 3).cgPath
        CATransaction.commit()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        if scrollObservation == nil, let scroll = pdfView.firstSubview(of: UIScrollView.self) {
            scrollObservation = scroll.observe(\.contentOffset) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.updateOverlays(); self?.sharpenMarksSoon() }
            }
            if let movePan { scroll.panGestureRecognizer.require(toFail: movePan) }
        }
        if startsAtTop, !bounds.isEmpty, pdfView.document != nil {
            startsAtTop = false
            // PDFView keeps its place while it fits the page to the width, and then starts below the top
            DispatchQueue.main.async { [weak self] in
                guard let self, let scroll = self.pdfView.firstSubview(of: UIScrollView.self), !scroll.isTracking else { return }
                scroll.setContentOffset(CGPoint(x: scroll.contentOffset.x, y: -scroll.adjustedContentInset.top), animated: false)
            }
        }
        updateOverlays()
    }

    public func setDocument(_ doc: StudioDocument?) {
        guard doc !== document else { return }
        document?.typingIn = nil
        document = doc
        problem = nil
        doc?.typingIn = { [weak self] in self.flatMap { $0.box(under: $0.typingField(in: $0.pdfView)) } }
        measureDraft = nil
        forgetText()
        // PDFView shows its own password field for a locked document, which would go past `unlock`
        pdfView.document = doc?.isLocked == true ? nil : doc?.pdf
        startsAtTop = true
        setNeedsLayout()
        bag.removeAll()
        doc?.$selectedID.sink { [weak self] _ in DispatchQueue.main.async { self?.updateOverlays() } }.store(in: &bag)
        // a protected document was unlocked: show its pages
        doc?.$isLocked.dropFirst().removeDuplicates().sink { [weak self, weak doc] _ in
            DispatchQueue.main.async {
                guard let self, let doc, self.document === doc else { return }
                self.pdfView.document = doc.pdf
                self.applyTextSelectionPolicy()
                self.updateOverlays()
            }
        }.store(in: &bag)
        doc?.$permissions.dropFirst().sink { [weak self] _ in DispatchQueue.main.async { self?.applyTextSelectionPolicy() } }.store(in: &bag)
        // pages added, removed, moved or turned: lay out again
        doc?.$pagesVersion.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.measureDraft = nil
                self.forgetText()
                if let doc = self.document, !doc.isLocked, self.pdfView.document !== doc.pdf { self.show(doc.pdf) }
                self.pdfView.layoutDocumentView()
                self.updateOverlays()
            }
        }.store(in: &bag)
        doc?.$annotations.sink { [weak self] _ in DispatchQueue.main.async { self?.updateOverlays(); self?.sharpenMarksSoon() } }.store(in: &bag)
        NotificationCenter.default.publisher(for: .PDFViewScaleChanged, object: pdfView)
            .merge(with: NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdfView))
            .sink { [weak self] _ in self?.updateOverlays(); self?.sharpenMarksSoon() }.store(in: &bag)
        NotificationCenter.default.publisher(for: .PDFViewSelectionChanged, object: pdfView)
            .sink { [weak self] _ in
                guard let self else { return }
                self.onSelectionChanged?(self.pdfView.currentSelection?.string?.isEmpty == false)
            }.store(in: &bag)
        // a shared document: tell the others which page this is, and show what they fill in
        NotificationCenter.default.publisher(for: .PDFViewPageChanged, object: pdfView)
            .sink { [weak self] _ in self?.tellPage() }.store(in: &bag)
        doc?.changedFields.sink { [weak self] page in self?.pdfView.annotationsChanged(on: page) }.store(in: &bag)
        tellPage()
        applyTextSelectionPolicy()
    }

    // MARK: - Sharp marks

    private var startsAtTop = false
    private var isSharpening = false

    /// PDFKit draws a mark that is added to a page in a layer of its own, with one pixel per point whatever the zoom and
    /// the screen: pen lines have steps. The layer draws itself again when its scale changes.
    private func sharpenMarksSoon() {
        guard !isSharpening else { return }
        isSharpening = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.sharpenMarks() }
        // PDFKit can make the layer a little later
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.isSharpening = false; self?.sharpenMarks() }
    }

    private func sharpenMarks() {
        guard let root = pdfView.documentView?.layer else { return }
        var marks: [CALayer] = []
        func find(_ l: CALayer) {
            if String(describing: type(of: l)).hasSuffix("AnnotationEffect") { marks.append(l) } else { l.sublayers?.forEach(find) }
        }
        find(root)
        let area = marks.reduce(0) { $0 + $1.bounds.width * $1.bounds.height }
        let scale = Self.markScale(area: area, wanted: pdfView.scaleFactor * traitCollection.displayScale)
        for l in marks where abs(l.contentsScale - scale) > scale * 0.1 {
            l.contentsScale = scale
            l.setNeedsDisplay()
        }
    }

    /// Pixels per point for marks that cover `area` square points together: at most 40 million pixels (160 MB).
    static func markScale(area: CGFloat, wanted: CGFloat) -> CGFloat {
        area > 0 ? max(1, min(wanted, (40_000_000 / area).squareRoot())) : max(1, wanted)
    }

    private func tellPage() {
        guard let doc = document, let index = pdfView.currentPage.flatMap(doc.pdf.position) else { return }
        doc.showsPage(index)
    }

    /// Another version of the same document, at the same place and zoom.
    private func show(_ pdf: PDFDocument) {
        let scale = pdfView.scaleFactor, auto = pdfView.autoScales
        let offset = pdfView.firstSubview(of: UIScrollView.self)?.contentOffset
        pdfView.highlightedSelections = nil
        pdfView.document = pdf
        if !auto { pdfView.scaleFactor = scale }
        pdfView.layoutDocumentView()
        if let offset, let scroll = pdfView.firstSubview(of: UIScrollView.self) { scroll.setContentOffset(offset, animated: false) }
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        updateBackGesture()
    }

    /// While drawing, a horizontal stroke must not trigger the navigation controller's swipe-back
    /// (on recent iOS versions it works from anywhere in the content, not just the screen edge).
    private func updateBackGesture() {
        var responder: UIResponder? = self
        while let r = responder, !(r is UIViewController) { responder = r.next }
        guard let nav = (responder as? UIViewController)?.navigationController else { return }
        let drawing = !isReadOnly && tool.drawsOnPage
        nav.interactivePopGestureRecognizer?.isEnabled = !drawing
        if #available(iOS 26.0, *) { nav.interactiveContentPopGestureRecognizer?.isEnabled = !drawing }
    }

    private func toolChanged() {
        let t = isReadOnly ? .select : tool
        if let d = measureDraft, d.kind.rawValue != t.rawValue { measureDraft = nil }
        updateBackGesture()
        overlay.isUserInteractionEnabled = t.drawsOnPage
        pointTap.isEnabled = t.placesPoints
        pdfView.markupEnabled = !isReadOnly
        // only when set: assigning publishes, and hosts set this from SwiftUI updates
        if isReadOnly, document?.selectedID != nil { document?.selectedID = nil }
        overlay.resetPreview()
        fieldDrag = nil
        if t != .buildForm, formBuilder.selectedID != nil { DispatchQueue.main.async { [formBuilder] in formBuilder.selectedID = nil } }
        // a tap on the text of a link edits it instead of following the link
        let keepsLinks = t != .editText && t != .buildForm
        if !keepsLinks, pdfView.delegate !== linkBlocker { hostDelegate = pdfView.delegate; pdfView.delegate = linkBlocker }
        if keepsLinks, pdfView.delegate === linkBlocker { pdfView.delegate = hostDelegate }
        updateEditableText()
    }

    private func applyTextSelectionPolicy() {
        pdfView.copyEnabled = allowsTextSelection && document?.permissions.copy != false
        pdfView.setLongPressEnabled(allowsTextSelection)
        if !allowsTextSelection { pdfView.clearSelection() }
    }

    // MARK: - Coordinates

    /// Page index and page-unit point under a point in this view.
    func pageLocation(_ viewPoint: CGPoint) -> (Int, Pt)? {
        let p = convert(viewPoint, to: pdfView)
        guard let doc = document, let page = pdfView.page(for: p, nearest: true), let index = doc.pdf.position(of: page) else { return nil }
        let pdfPoint = pdfView.convert(p, to: page)
        return (index, doc.geometry(page: index).toPage(pdfPoint))
    }

    /// Converts a page-unit box on `page` to this view's coordinates.
    func viewRect(_ box: Box, page index: Int) -> CGRect? {
        guard let doc = document, let page = doc.pdf.page(at: index) else { return nil }
        let r = pdfView.convert(doc.geometry(page: index).toPDF(box), from: page)
        return convert(r, from: pdfView)
    }

    /// Screen points per page unit at the current zoom.
    var zoom: CGFloat { pdfView.scaleFactor }

    // MARK: - Selecting, moving, editing

    private var dragStart: Pt?
    private var dragOriginal: Annotation?

    private func annotationID(at viewPoint: CGPoint) -> String? {
        let p = convert(viewPoint, to: pdfView)
        guard let doc = document, let page = pdfView.page(for: p, nearest: false), let index = doc.pdf.position(of: page) else { return nil }
        let pagePoint = pdfView.convert(p, to: page)
        if let hit = page.annotation(at: pagePoint), let id = doc.id(of: hit) { return id }
        // Thin shapes (lines, ink) are hard to hit exactly: fall back to a small radius around bounds.
        let pt = doc.geometry(page: index).toPage(pagePoint)
        let slop = 10 / max(zoom, 0.1)
        return doc.annotations.last { $0.page == index && $0.bounds.insetBy(-slop).contains(pt) }?.id
    }

    @objc private func handleTap(_ g: UITapGestureRecognizer) {
        guard !isReadOnly, let doc = document else { return }
        if tool == .editText {
            if let (page, text, line) = editableText(at: g.location(in: self)) { edit(page, text, line) }
            return
        }
        if tool == .buildForm { formBuilder.selectedID = nil }
        guard tool == .select else { return }
        doc.selectedID = annotationID(at: g.location(in: self))
    }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        guard !isReadOnly, tool == .select, let doc = document, let id = annotationID(at: g.location(in: self)),
              let a = doc.annotation(id: id) else { return }
        switch a.kind {
        case .freetext:
            requestText?(tr("Edit text"), a.text ?? "") { text in
                guard let text else { return }
                if text.isEmpty { doc.remove(id) } else { doc.update(id) { $0.text = text } }
            }
        default:
            requestText?(tr("Comment"), a.comment ?? "") { text in
                guard let text else { return }
                doc.update(id) { $0.comment = text.isEmpty ? nil : text }
            }
        }
    }

    @objc private func handlePan(_ g: UIPanGestureRecognizer) {
        guard let doc = document, let id = doc.selectedID, let loc = pageLocation(g.location(in: self)) else { return }
        switch g.state {
        case .began:
            dragStart = loc.1
            dragOriginal = doc.annotation(id: id)
            doc.checkpoint()
        case .changed:
            guard let s = dragStart, let o = dragOriginal, loc.0 == o.page else { return }
            doc.update(id, live: true) { $0 = o.translated(dx: loc.1.x - s.x, dy: loc.1.y - s.y) }
        default:
            dragStart = nil
            dragOriginal = nil
        }
    }

    public override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g === movePan else { return true }
        guard !isReadOnly, tool == .select, let doc = document, let id = doc.selectedID else { return false }
        return annotationID(at: g.location(in: self)) == id
    }

    public func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        g !== movePan
    }

    private func updateOverlays() {
        drawProblem()
        updateDraftPreview()
        updateEditableText()
        guard !isReadOnly, let doc = document, let id = doc.selectedID, let a = doc.annotation(id: id),
              let r = viewRect(a.bounds.insetBy(-3 / max(zoom, 0.1)), page: a.page) else {
            selectionLayer.path = nil
            return
        }
        selectionLayer.frame = overlay.bounds
        selectionLayer.path = UIBezierPath(roundedRect: overlay.convert(r, from: self), cornerRadius: 3).cgPath
    }

    // MARK: - Editing the text of the page

    private var editsText: Bool { !isReadOnly && tool == .editText }

    private func forgetText() { editableText = [:]; readingPages = [] }

    private func updateEditableText() {
        lineButtons = nil
        if buildsForm { drawFields(); return }
        if fieldLayer.path != nil { fieldLayer.path = nil }
        guard editsText, let doc = document else {
            if linesLayer.path != nil || lockedLinesLayer.path != nil { linesLayer.path = nil; lockedLinesLayer.path = nil }
            return
        }
        let free = CGMutablePath(), locked = CGMutablePath()
        for (page, text) in visibleText() {
            let corners = overlayCorners(text.quad, page: page), path = text.locked == nil ? free : locked
            path.addLines(between: corners)
            path.closeSubpath()
        }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        linesLayer.frame = overlay.bounds
        lockedLinesLayer.frame = overlay.bounds
        linesLayer.path = free
        lockedLinesLayer.path = locked
        CATransaction.commit()
        for index in visiblePages(doc) where editableText[index] == nil && readingPages.insert(index).inserted {
            let version = doc.pagesVersion, byBlock = onEditText != nil
            Task { [weak self] in
                let lines = await doc.textLines(page: index), blocks = byBlock ? await doc.textBlocks(page: index) : []
                guard let self, self.document === doc, doc.pagesVersion == version, byBlock == (self.onEditText != nil) else { return }
                self.readingPages.remove(index)
                self.editableText[index] = byBlock ? blocks.map { b in EditableText(block: b, lines: b.lines.map { lines[$0] }) } : lines.map { EditableText(block: nil, lines: [$0]) }
                self.updateEditableText()
                UIAccessibility.post(notification: .layoutChanged, argument: nil)
            }
        }
        if let index = pdfView.currentPage.flatMap(doc.pdf.position), let found = editableText[index] { onEditableTextChanged?(!found.isEmpty) }
    }

    private func visiblePages(_ doc: StudioDocument) -> [Int] {
        pdfView.visiblePages.compactMap(doc.pdf.position)
    }

    private func visibleText() -> [(page: Int, text: EditableText)] {
        guard editsText, let doc = document else { return [] }
        return visiblePages(doc).flatMap { index in (editableText[index] ?? []).map { (index, $0) } }
    }

    private func overlayCorners(_ quad: [CGPoint], page index: Int) -> [CGPoint] {
        guard let page = document?.pdf.page(at: index) else { return [] }
        return quad.map { overlay.convert(pdfView.convert($0, from: page), from: pdfView) }
    }

    private func edit(_ page: Int, _ text: EditableText, _ line: EditableLine) {
        if let block = text.block { onEditText?(page, block, line) } else { onEditLine?(page, line) }
    }

    private func editableText(at viewPoint: CGPoint) -> (Int, EditableText, EditableLine)? {
        let p = overlay.convert(viewPoint, from: self)
        // small text is hard to hit exactly
        let distance = { (quad: [CGPoint], page: Int) -> CGFloat in
            let path = CGMutablePath()
            path.addLines(between: self.overlayCorners(quad, page: page))
            path.closeSubpath()
            if path.contains(p) { return 0 }
            let box = path.boundingBox
            return hypot(max(box.minX - p.x, 0, p.x - box.maxX), max(box.minY - p.y, 0, p.y - box.maxY)) + 0.01
        }
        let hits = visibleText().compactMap { page, text -> (CGFloat, Int, EditableText, EditableLine)? in
            guard let (line, d) = text.lines.map({ ($0, distance($0.quad, page)) }).min(by: { $0.1 < $1.1 }) else { return nil }
            // the lines themselves come before the space inside a paragraph
            return (min(d, distance(text.quad, page) + 0.005), page, text, line)
        }
        return hits.filter { $0.0 < 12 }.min { $0.0 < $1.0 }.map { ($0.1, $0.2, $0.3) }
    }

    /// The paragraphs or lines as buttons for VoiceOver.
    fileprivate func lineElements() -> [Any]? {
        if buildsForm {
            if let lineButtons { return lineButtons }
            let made = fieldElements()
            lineButtons = made
            return made
        }
        guard editsText else { return nil }
        if let lineButtons { return lineButtons }
        let made = visibleText().compactMap { page, text -> LineElement? in
            let path = CGMutablePath()
            path.addLines(between: overlayCorners(text.quad, page: page))
            let frame = path.boundingBox
            guard frame.intersects(overlay.bounds) else { return nil }
            let e = LineElement(accessibilityContainer: overlay)
            e.accessibilityLabel = text.label
            e.accessibilityTraits = text.locked == nil ? .button : [.button, .notEnabled]
            e.accessibilityFrameInContainerSpace = frame
            e.activate = { [weak self] in self?.edit(page, text, text.lines[0]) }
            return e
        }
        lineButtons = made
        return made
    }

    // MARK: - Building a form

    private var buildsForm: Bool { !isReadOnly && tool == .buildForm }

    private enum FieldDrag {
        /// a new field
        case draw(page: Int, from: Pt, to: Pt)
        case move(FormFieldBox, from: Pt, now: Box, moved: Bool)
        case resize(FormFieldBox, from: Pt, now: Box)
        /// a tap that has done its work
        case done
    }

    private func followFormBuilder() {
        formBag.removeAll()
        formBuilder.objectWillChange.sink { [weak self] in DispatchQueue.main.async { self?.updateEditableText() } }.store(in: &formBag)
        if buildsForm { updateEditableText() }
    }

    private func visibleFields() -> [FormFieldBox] {
        guard let doc = document else { return [] }
        let pages = Set(visiblePages(doc))
        return formBuilder.fields.filter { pages.contains($0.page) }
    }

    /// Where a field is on the screen, in the overlay.
    private func frame(_ rect: Box, page: Int) -> CGRect? { viewRect(rect, page: page).map { overlay.convert($0, from: self) } }

    private func drawFields() {
        guard let doc = document else { return }
        formBuilder.follow(doc)
        let free = CGMutablePath(), signed = CGMutablePath(), chosen = CGMutablePath()
        for f in visibleFields() {
            var rect = f.rect
            switch fieldDrag {
            case .move(let g, _, let now, _), .resize(let g, _, let now): if g.id == f.id { rect = now }
            default: break
            }
            guard let r = frame(rect, page: f.page) else { continue }
            if f.id == formBuilder.selectedID {
                chosen.addRect(r)
                if !f.isSigned {
                    // beside a small box, which it would hide
                    let isSmall = min(r.width, r.height) < 30, d: CGFloat = isSmall ? 8 : 12, out: CGFloat = isSmall ? 5 : 0
                    chosen.addEllipse(in: CGRect(x: r.maxX + out - d / 2, y: r.maxY + out - d / 2, width: d, height: d))
                }
            } else { (f.isSigned ? signed : free).addRect(r) }
        }
        if case .draw(let page, let from, let to) = fieldDrag, let rect = newBox(page: page, from: from, to: to), let r = frame(rect, page: page) { free.addRect(r) }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        for (layer, path) in [(linesLayer, free), (lockedLinesLayer, signed), (fieldLayer, chosen)] { layer.frame = overlay.bounds; layer.path = path }
        CATransaction.commit()
    }

    private func newBox(page: Int, from: Pt, to: Pt) -> Box? {
        guard let kind = formBuilder.kind, let size = document?.geometry(page: page).size else { return nil }
        let others = formBuilder.fields.filter { $0.page == page }.map(\.rect)
        return FormDrawing.inside(FormDrawing.snap(FormDrawing.box(kind, from: from, to: to, page: size), to: others, tolerance: 5 / max(zoom, 0.1)), size)
    }

    private func field(at p: CGPoint) -> FormFieldBox? {
        // small boxes are hard to hit; while drawing, the space next to them is for new ones
        let slop: CGFloat = formBuilder.kind == nil ? 10 : 3
        return visibleFields().compactMap { f -> (CGFloat, FormFieldBox)? in
            guard let r = frame(f.rect, page: f.page), r.insetBy(dx: -slop, dy: -slop).contains(p) else { return nil }
            return (hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY)), f)
        }.reversed().min { $0.0 < $1.0 }?.1
    }

    private func isOnHandle(_ p: CGPoint) -> FormFieldBox? {
        guard let f = formBuilder.selected, !f.isSigned, let r = frame(f.rect, page: f.page) else { return nil }
        // outside the corner, so that a small field can still be moved
        return CGRect(x: r.maxX - min(8, r.width / 3), y: r.maxY - min(8, r.height / 3), width: 30, height: 30).contains(p) ? f : nil
    }

    /// Other touches scroll the page.
    fileprivate func takesTouch(at p: CGPoint) -> Bool {
        tool != .buildForm || formBuilder.kind != nil || isOnHandle(p) != nil || field(at: p) != nil
    }

    /// Two fingers zoom and move the page while a tool is on: the spot they took hold of stays between them.
    @objc private func twoFingers(_ g: UIGestureRecognizer) {
        let at = g.location(in: pdfView)
        switch g.state {
        case .began, .changed:
            guard g.numberOfTouches == 2 else { return }
            if held == nil || (g.state == .began && g is UIPinchGestureRecognizer) {
                guard let page = pdfView.page(for: at, nearest: true) else { return }
                held = (page, pdfView.convert(at, to: page), pdfView.scaleFactor)
            }
            guard let held else { return }
            if let pinch = g as? UIPinchGestureRecognizer {
                pdfView.scaleFactor = min(pdfView.maxScaleFactor, max(pdfView.minScaleFactor, held.scale * pinch.scale))
                pdfView.layoutIfNeeded()
            }
            guard let scroll = pdfView.firstSubview(of: UIScrollView.self) else { return }
            let now = pdfView.convert(held.point, from: held.page), inset = scroll.adjustedContentInset
            func kept(_ to: CGFloat, _ from: CGFloat, _ content: CGFloat, _ room: CGFloat, _ before: CGFloat, _ after: CGFloat) -> CGFloat {
                content + before + after <= room ? from : min(content + after - room, max(-before, to))
            }
            scroll.contentOffset = CGPoint(
                x: kept(scroll.contentOffset.x + now.x - at.x, scroll.contentOffset.x, scroll.contentSize.width, scroll.bounds.width, inset.left, inset.right),
                y: kept(scroll.contentOffset.y + now.y - at.y, scroll.contentOffset.y, scroll.contentSize.height, scroll.bounds.height, inset.top, inset.bottom))
        default: held = nil
        }
    }

    fileprivate func fieldTouchBegan(_ p: CGPoint) {
        guard formBuilder.isReady, let (page, at) = pageLocation(convert(p, from: overlay)) else { return }
        if let f = isOnHandle(p) { fieldDrag = .resize(f, from: at, now: f.rect) }
        else if let f = field(at: p) {
            if f.id == formBuilder.selectedID { fieldDrag = f.isSigned ? .done : .move(f, from: at, now: f.rect, moved: false) }
            else { formBuilder.selectedID = f.id; fieldDrag = .done; UISelectionFeedbackGenerator().selectionChanged() }
        } else if formBuilder.kind != nil { fieldDrag = .draw(page: page, from: at, to: at) }
        drawFields()
    }

    fileprivate func fieldTouchMoved(_ p: CGPoint) {
        guard let doc = document, let (page, at) = pageLocation(convert(p, from: overlay)) else { return }
        func others(_ f: FormFieldBox) -> [Box] { formBuilder.fields.filter { $0.page == f.page && $0.id != f.id }.map(\.rect) }
        let tolerance = 5 / max(zoom, 0.1)
        switch fieldDrag {
        case .draw(let on, let from, _) where on == page: fieldDrag = .draw(page: on, from: from, to: at)
        case .move(let f, let from, _, let moved) where f.page == page:
            guard moved || hypot(at.x - from.x, at.y - from.y) * zoom > 4 else { return }
            let to = Box(x: f.rect.x + at.x - from.x, y: f.rect.y + at.y - from.y, w: f.rect.w, h: f.rect.h)
            fieldDrag = .move(f, from: from, now: FormDrawing.inside(FormDrawing.snap(to, to: others(f), tolerance: tolerance), doc.geometry(page: page).size), moved: true)
        case .resize(let f, let from, _) where f.page == page:
            let size = doc.geometry(page: page).size, r = f.rect
            let to = Box(x: r.x, y: r.y, w: min(size.width - r.x, max(FormDrawing.minimum, r.w + at.x - from.x)), h: min(size.height - r.y, max(FormDrawing.minimum, r.h + at.y - from.y)))
            fieldDrag = .resize(f, from: from, now: FormDrawing.snap(to, to: others(f), tolerance: tolerance, resize: true))
        default: return
        }
        drawFields()
    }

    fileprivate func fieldTouchEnded(cancelled: Bool) {
        let drag = fieldDrag
        fieldDrag = nil
        defer { drawFields() }
        guard !cancelled else { return }
        switch drag {
        case .draw(let page, let from, let to): if let rect = newBox(page: page, from: from, to: to) { formBuilder.add(page: page, rect: rect) }
        case .move(let f, _, let now, let moved): if moved { formBuilder.place(f, at: now) } else { onFieldSettings?(f) }
        case .resize(let f, _, let now): if now != f.rect { formBuilder.place(f, at: now) }
        case .done, nil: break
        }
    }

    /// Adds a field where drawing isn't possible, such as with VoiceOver.
    public func addFieldInMiddle() {
        guard let doc = document, let kind = formBuilder.kind, let index = pdfView.currentPage.flatMap(doc.pdf.position) else { return }
        let size = doc.geometry(page: index).size, s = FormDrawing.defaultSize(kind)
        formBuilder.add(page: index, rect: FormDrawing.inside(Box(x: (size.width - s.w) / 2, y: (size.height - s.h) / 2, w: s.w, h: s.h), size))
    }

    /// The fields as buttons for VoiceOver.
    private func fieldElements() -> [LineElement] {
        visibleFields().compactMap { f in
            guard let r = frame(f.rect, page: f.page), r.intersects(overlay.bounds) else { return nil }
            let e = LineElement(accessibilityContainer: overlay)
            e.accessibilityLabel = [f.type.title, f.type == .radio ? "\(f.name): \(f.value)" : f.name, f.isRequired ? tr("Required") : ""].filter { !$0.isEmpty }.joined(separator: ", ")
            e.accessibilityTraits = f.id == formBuilder.selectedID ? [.button, .selected] : .button
            e.accessibilityFrameInContainerSpace = r.insetBy(dx: min(0, (r.width - 24) / 2), dy: min(0, (r.height - 24) / 2))
            e.activate = { [weak self] in
                guard let self else { return }
                self.formBuilder.selectedID = f.id
                if !f.isSigned { self.onFieldSettings?(f) }
            }
            return e
        }
    }

    /// The annotations on the pages in view for VoiceOver. Double tap selects one, as a tap does.
    fileprivate func marksForVoiceOver() -> [Any]? {
        guard let doc = document else { return nil }
        let pages = Set(visiblePages(doc))
        let marks = doc.annotations.filter { pages.contains($0.page) }.sorted { ($0.page, $0.bounds.y, $0.bounds.x) < ($1.page, $1.bounds.y, $1.bounds.x) }
        // the same element for the same mark, so VoiceOver keeps its place
        var kept: [String: MarkElement] = [:]
        let elements = marks.compactMap { a -> MarkElement? in
            guard let r = viewRect(a.bounds, page: a.page) else { return nil }
            // lines and small marks are thin: at least 24 points to find with a finger
            let frame = overlay.convert(r, from: self).insetBy(dx: min(0, (r.width - 24) / 2), dy: min(0, (r.height - 24) / 2))
            guard frame.intersects(overlay.bounds) else { return nil }
            let e = markElements[a.id] ?? MarkElement(accessibilityContainer: overlay)
            e.accessibilityLabel = a.spokenDescription
            let canSelect = !isReadOnly && tool == .select
            e.accessibilityTraits = !canSelect ? .staticText : doc.selectedID == a.id ? [.button, .selected] : .button
            e.accessibilityFrameInContainerSpace = frame
            e.activate = canSelect ? { [weak doc] in doc?.selectedID = a.id } : nil
            kept[a.id] = e
            return e
        }
        markElements = kept
        return elements
    }

    // MARK: - Measurements placed point by point

    /// Adds a vertex to the perimeter or area being placed (starting one if needed). Points on another page than
    /// the first are ignored.
    func addMeasurePoint(page: Int, _ p: Pt) {
        guard tool.placesPoints, let kind = tool.kind else { return }
        var d = measureDraft ?? MeasureDraft(kind: kind, page: page)!
        guard d.page == page else { return }
        d.add(p)
        measureDraft = d
    }

    @objc private func handlePointTap(_ g: UITapGestureRecognizer) {
        guard let (page, p) = pageLocation(g.location(in: self)) else { return }
        addMeasurePoint(page: page, p)
    }

    /// Adds the perimeter or area being placed to the document (when it has enough points) and starts over.
    public func finishMeasurement() {
        guard let d = measureDraft, d.canFinish, let doc = document else { return }
        measureDraft = nil
        if let a = d.annotation(scale: measureScale.measureScale, color: style.color, strokeWidth: style.strokeWidth, author: author) {
            doc.add(a)
        }
    }

    public func cancelMeasurement() { measureDraft = nil }

    public func removeLastMeasurePoint() {
        guard var d = measureDraft else { return }
        d.removeLast()
        measureDraft = d.points.isEmpty ? nil : d
    }

    /// Page-unit point on `page` in this view's coordinates.
    func viewPoint(_ p: Pt, page index: Int) -> CGPoint? {
        guard let doc = document, let page = doc.pdf.page(at: index) else { return nil }
        return convert(pdfView.convert(doc.geometry(page: index).toPDF(p), from: page), from: pdfView)
    }

    private func updateDraftPreview() {
        guard let d = measureDraft, !d.points.isEmpty else {
            draftLayer.path = nil
            draftLabel.isHidden = true
            return
        }
        let pts = d.points.compactMap { viewPoint($0, page: d.page) }.map { overlay.convert($0, from: self) }
        let path = UIBezierPath()
        path.move(to: pts[0])
        pts.dropFirst().forEach { path.addLine(to: $0) }
        if d.kind == .area, pts.count > 2 { path.close() }
        for p in pts { path.append(UIBezierPath(ovalIn: CGRect(x: p.x - 3, y: p.y - 3, width: 6, height: 6))) }
        let color = UIColor(hex: style.color)
        draftLayer.frame = overlay.bounds
        draftLayer.strokeColor = color.cgColor
        draftLayer.fillColor = d.kind == .area && pts.count > 2 ? color.withAlphaComponent(0.15).cgColor : UIColor.clear.cgColor
        draftLayer.lineWidth = max(1, style.strokeWidth * zoom)
        draftLayer.path = path.cgPath
        draftLabel.isHidden = d.points.count < 2
        guard d.points.count >= 2 else { return }
        let label = d.label(scale: measureScale.measureScale)
        draftLabel.string = label
        draftLabel.foregroundColor = color.cgColor
        let anchor = pts.last!
        let w = CGFloat(label.count) * 7 + 10
        CATransaction.begin(); CATransaction.setDisableActions(true)
        draftLabel.frame = CGRect(x: anchor.x - w / 2, y: anchor.y - 28, width: w, height: 17)
        CATransaction.commit()
    }

    // MARK: - Text markup

    func applyMarkup(_ kind: AnnotationKind) {
        guard let doc = document, let sel = pdfView.currentSelection else { return }
        for page in sel.pages {
            guard let index = doc.pdf.position(of: page) else { continue }
            let g = doc.geometry(page: index)
            let rects = sel.selectionsByLine().filter { $0.pages.contains(page) }.map { g.toPage($0.bounds(for: page)) }
                .filter { $0.w > 0.5 && $0.h > 0.5 }
            guard !rects.isEmpty else { continue }
            let isHighlight = kind == .highlight
            doc.add(Annotation(page: index, kind: kind, color: isHighlight ? "#ffd84d" : style.color,
                               opacity: isHighlight ? 0.4 : 1, strokeWidth: isHighlight ? 0 : max(1, style.strokeWidth),
                               rects: rects, author: author))
        }
        pdfView.clearSelection()
    }

    /// Applies the active markup tool to the current text selection (used by a toolbar button).
    public func applyMarkupToSelection() {
        guard tool.isTextMarkup, let kind = tool.kind else { return }
        applyMarkup(kind)
    }

    // MARK: - Creating annotations from the overlay

    func makeAnnotation(page: Int, start: Pt, end: Pt, path: [Pt]) -> Annotation? {
        let r = Box.spanning(start, end)
        let tiny = r.w < 4 && r.h < 4
        var a = Annotation(page: page, kind: .rect, color: style.color, opacity: style.opacity, strokeWidth: style.strokeWidth, author: author)
        switch tool {
        case .rect, .ellipse:
            guard !tiny else { return nil }
            a.kind = tool == .rect ? .rect : .ellipse; a.rect = r
        case .line, .arrow:
            guard !tiny else { return nil }
            a.kind = tool == .line ? .line : .arrow; a.points = [start, end]
        case .ink:
            guard path.count > 1 else { return nil }
            a.kind = .ink; a.paths = [path]
        case .stamp:
            a.kind = .stamp; a.text = style.stampText; a.strokeWidth = 2.5
            a.rect = tiny ? Box(x: start.x, y: start.y, w: max(90, Double(style.stampText.count) * 13), h: 34) : r
        case .signature:
            guard let img = signatureImage else { return nil }
            a.kind = .signature; a.image = img; a.color = "#000000"; a.opacity = 1
            a.rect = tiny ? Box(x: start.x, y: start.y, w: 160, h: 60) : r
        case .distance:
            return Measure.distance(page: page, from: start, to: end, scale: measureScale.measureScale, color: style.color,
                                    strokeWidth: style.strokeWidth, author: author)
        case .redact:
            guard !tiny else { return nil }
            a.kind = .redact; a.rect = r; a.color = "#e5484d"; a.opacity = 1; a.strokeWidth = 1
        case .freetext:
            a.kind = .freetext; a.fontSize = style.fontSize; a.opacity = 1
            a.rect = tiny ? Box(x: start.x, y: start.y, w: 180, h: style.fontSize * 1.6 + 8) : r
        case .note:
            a.kind = .note; a.color = "#ffd84d"; a.opacity = 1; a.rect = Box(x: start.x, y: start.y, w: 22, h: 22)
        default:
            return nil
        }
        return a
    }

    func commit(_ a: Annotation) {
        guard let doc = document else { return }
        switch a.kind {
        case .freetext:
            requestText?(tr("Text"), "") { text in
                guard let text, !text.isEmpty else { return }
                var c = a
                c.text = text
                let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
                let longest = lines.map(\.count).max() ?? 4
                let size = a.fontSize ?? 14
                c.rect?.w = max(a.rect?.w ?? 0, Double(longest) * size * 0.55 + 8)
                c.rect?.h = Double(lines.count) * size * 1.2 + 10
                doc.add(c)
            }
        case .note:
            requestText?(tr("Note"), "") { [weak self] text in
                guard let text else { return }
                var c = a
                c.comment = text
                doc.add(c)
                self?.onToolFinished?()
            }
        default:
            doc.add(a)
            if a.kind == .stamp || a.kind == .signature { onToolFinished?() }
        }
    }
}

private typealias MarkElement = LineElement

private final class LineElement: UIAccessibilityElement {
    var activate: (() -> Void)?
    override func accessibilityActivate() -> Bool { activate?(); return activate != nil }
}

/// Keeps PDFView from following links.
private final class LinkBlocker: NSObject, PDFViewDelegate {
    func pdfViewWillClick(onLink sender: PDFView, with url: URL) {}
}

/// Transparent view that receives touches for drawing tools and shows a live preview.
final class DrawingOverlay: UIView, UIGestureRecognizerDelegate {
    weak var host: StudioPDFView?
    private let preview = CAShapeLayer()
    private var page = 0
    private var start: Pt?
    private var path: [Pt] = []
    private var screenPath: [CGPoint] = []
    private var startScreen: CGPoint = .zero
    /// The finger or pencil that draws.
    private var drawing: UITouch?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = true
        preview.fillColor = UIColor.clear.cgColor
        preview.lineCap = .round
        preview.lineJoin = .round
        layer.addSublayer(preview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var accessibilityElements: [Any]? { get { host?.lineElements() ?? host?.marksForVoiceOver() } set {} }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        let hit = super.hitTest(point, with: event)
        return hit === self && drawing == nil && host?.takesTouch(at: point) == false ? nil : hit
    }

    func resetPreview() { preview.path = nil; start = nil; path = []; screenPath = [] }

    /// A second finger soon after the first one means zooming. Later it is a resting hand, as is any finger beside a pencil.
    static func startsZoom(pencil: Bool, moved: CGFloat) -> Bool { !pencil && moved < 12 }

    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        g.view === self && (g is UIPinchGestureRecognizer || g is UIPanGestureRecognizer) ? drawing == nil : super.gestureRecognizerShouldBegin(g)
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        (g is UIPinchGestureRecognizer && other is UIPanGestureRecognizer) || (g is UIPanGestureRecognizer && other is UIPinchGestureRecognizer)
    }

    private func drop() {
        drawing = nil
        if let host, host.tool == .buildForm { host.fieldTouchEnded(cancelled: true) }
        resetPreview()
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        let pencil = touches.first { $0.type == .pencil }
        if let first = drawing {
            let at = first.location(in: self)
            guard pencil != nil && first.type != .pencil || Self.startsZoom(pencil: first.type == .pencil, moved: hypot(at.x - startScreen.x, at.y - startScreen.y)) else { return }
            drop()
        }
        let fingers = event?.allTouches?.filter { $0.type != .pencil && $0.phase != .ended && $0.phase != .cancelled }.count ?? 1
        guard let t = pencil ?? (fingers < 2 ? touches.first : nil) else { return }
        drawing = t
        startScreen = t.location(in: self)
        if let host, host.tool == .buildForm { host.fieldTouchBegan(startScreen); return }
        guard let host, let loc = host.pageLocation(t.location(in: host)) else { return }
        page = loc.0
        start = loc.1
        path = [loc.1]
        screenPath = [startScreen]
        preview.strokeColor = UIColor(hex: host.style.color, alpha: host.style.opacity).cgColor
        preview.lineWidth = max(1, host.style.strokeWidth * host.zoom)
        preview.lineDashPattern = host.tool == .redact ? [6, 3] : nil
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = drawing, touches.contains(t) else { return }
        if let host, host.tool == .buildForm { host.fieldTouchMoved(t.location(in: self)); return }
        guard let host, start != nil else { return }
        let all = (event?.coalescedTouches(for: t) ?? [t])
        for c in all {
            screenPath.append(c.location(in: self))
            if let loc = host.pageLocation(c.location(in: host)), loc.0 == page { path.append(loc.1) }
        }
        let cur = t.location(in: self)
        let p = UIBezierPath()
        switch host.tool {
        case .ink:
            p.move(to: screenPath[0]); screenPath.dropFirst().forEach { p.addLine(to: $0) }
        case .line, .arrow, .distance:
            p.move(to: startScreen); p.addLine(to: cur)
        case .perimeter, .area:
            return
        case .ellipse:
            p.append(UIBezierPath(ovalIn: CGRect(x: min(startScreen.x, cur.x), y: min(startScreen.y, cur.y), width: abs(cur.x - startScreen.x), height: abs(cur.y - startScreen.y))))
        default:
            p.append(UIBezierPath(rect: CGRect(x: min(startScreen.x, cur.x), y: min(startScreen.y, cur.y), width: abs(cur.x - startScreen.x), height: abs(cur.y - startScreen.y))))
        }
        preview.path = p.cgPath
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let t = drawing, touches.contains(t) else { return }
        drawing = nil
        if let host, host.tool == .buildForm { host.fieldTouchEnded(cancelled: false); return }
        defer { resetPreview() }
        guard let host, let s = start else { return }
        if host.tool.placesPoints { return } // points are placed by `pointTap`
        let end = host.pageLocation(t.location(in: host)).flatMap { $0.0 == page ? $0.1 : nil } ?? path.last ?? s
        if let a = host.makeAnnotation(page: page, start: s, end: end, path: path) { host.commit(a) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        if let t = drawing, touches.contains(t) { drop() }
    }
}

extension UIView {
    func firstSubview<T: UIView>(of type: T.Type) -> T? {
        for v in subviews {
            if let t = v as? T { return t }
            if let t = v.firstSubview(of: type) { return t }
        }
        return nil
    }

    /// Enables/disables long-press recognisers (text selection) in this view tree.
    func setLongPressEnabled(_ enabled: Bool) {
        gestureRecognizers?.filter { $0 is UILongPressGestureRecognizer }.forEach { $0.isEnabled = enabled }
        subviews.forEach { $0.setLongPressEnabled(enabled) }
    }
}
#endif
