#if canImport(UIKit)
import Combine
import PDFKit
import UIKit

public enum StudioTool: String, CaseIterable, Identifiable, Sendable {
    case select, highlight, underline, strikeout, freetext, note, ink, rect, ellipse, line, arrow, stamp, signature
    case distance, perimeter, area, redact, editText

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
        }
    }

    public var symbol: String {
        switch self {
        case .select: "hand.point.up.left"; case .highlight: "highlighter"; case .underline: "underline"; case .strikeout: "strikethrough"
        case .freetext: "textformat"; case .note: "note.text"; case .ink: "pencil.tip"; case .rect: "rectangle"; case .ellipse: "circle"
        case .line: "line.diagonal"; case .arrow: "arrow.up.right"; case .stamp: "seal"; case .signature: "signature"; case .redact: "rectangle.fill.badge.xmark"
        case .distance: "ruler"; case .perimeter: "point.3.connected.trianglepath.dotted"; case .area: "pentagon"; case .editText: "character.cursor.ibeam"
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
        document = doc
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
        guard let doc = document, let page = pdfView.currentPage else { return }
        doc.showsPage(doc.pdf.index(for: page))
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
        // a tap on the text of a link edits it instead of following the link
        if t == .editText, pdfView.delegate !== linkBlocker { hostDelegate = pdfView.delegate; pdfView.delegate = linkBlocker }
        if t != .editText, pdfView.delegate === linkBlocker { pdfView.delegate = hostDelegate }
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
        guard let doc = document, let page = pdfView.page(for: p, nearest: true) else { return nil }
        let index = doc.pdf.index(for: page)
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
        guard let doc = document, let page = pdfView.page(for: p, nearest: false) else { return nil }
        let pagePoint = pdfView.convert(p, to: page)
        if let hit = page.annotation(at: pagePoint), let id = doc.id(of: hit) { return id }
        // Thin shapes (lines, ink) are hard to hit exactly: fall back to a small radius around bounds.
        let index = doc.pdf.index(for: page)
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
        if let page = pdfView.currentPage, let found = editableText[doc.pdf.index(for: page)] { onEditableTextChanged?(!found.isEmpty) }
    }

    private func visiblePages(_ doc: StudioDocument) -> [Int] {
        pdfView.visiblePages.map { doc.pdf.index(for: $0) }.filter { $0 != NSNotFound }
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
            let index = doc.pdf.index(for: page)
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
final class DrawingOverlay: UIView {
    weak var host: StudioPDFView?
    private let preview = CAShapeLayer()
    private var page = 0
    private var start: Pt?
    private var path: [Pt] = []
    private var screenPath: [CGPoint] = []
    private var startScreen: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isMultipleTouchEnabled = false
        preview.fillColor = UIColor.clear.cgColor
        preview.lineCap = .round
        preview.lineJoin = .round
        layer.addSublayer(preview)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var accessibilityElements: [Any]? { get { host?.lineElements() ?? host?.marksForVoiceOver() } set {} }

    func resetPreview() { preview.path = nil; start = nil; path = []; screenPath = [] }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let host, let t = touches.first, let loc = host.pageLocation(t.location(in: host)) else { return }
        page = loc.0
        start = loc.1
        path = [loc.1]
        startScreen = t.location(in: self)
        screenPath = [startScreen]
        preview.strokeColor = UIColor(hex: host.style.color, alpha: host.style.opacity).cgColor
        preview.lineWidth = max(1, host.style.strokeWidth * host.zoom)
        preview.lineDashPattern = host.tool == .redact ? [6, 3] : nil
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let host, start != nil, let t = touches.first else { return }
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
        defer { resetPreview() }
        guard let host, let s = start, let t = touches.first else { return }
        if host.tool.placesPoints { return } // points are placed by `pointTap`
        let end = host.pageLocation(t.location(in: host)).flatMap { $0.0 == page ? $0.1 : nil } ?? path.last ?? s
        if let a = host.makeAnnotation(page: page, start: s, end: end, path: path) { host.commit(a) }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { resetPreview() }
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
