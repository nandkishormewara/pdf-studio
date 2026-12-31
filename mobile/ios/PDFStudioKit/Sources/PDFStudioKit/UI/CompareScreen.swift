#if os(iOS)
import PDFKit
import SwiftUI

/// Compares two documents: their text word by word, or one page laid on top of the other.
/// `PDFStudioEditor` opens it from its menu; apps can also present it themselves, for example in a `fullScreenCover`.
/// A protected `second` document is asked for its password.
public struct PDFStudioCompareView: View {
    @ObservedObject private var first: StudioDocument
    @ObservedObject private var second: StudioDocument
    @Environment(\.dismiss) private var dismiss
    @Environment(\.horizontalSizeClass) private var sizeClass
    @State private var overlay = false
    @State private var swapped = false
    @State private var ignoreCase = false
    @State private var texts: (first: [PageTextContent], second: [PageTextContent])?
    @State private var read = 0
    @State private var result: TextCompare.Result?
    @State private var active = 0
    /// the document shown where only one fits
    @State private var showsAfter = true

    public init(first: StudioDocument, second: StudioDocument) {
        self.first = first
        self.second = second
    }

    private var before: StudioDocument { swapped ? second : first }
    private var after: StudioDocument { swapped ? first : second }
    private var changes: [TextCompare.Change] { result?.changes ?? [] }

    public var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(tr("How to compare"), selection: $overlay) {
                    Text(tr("Text")).tag(false)
                    Text(tr("Overlay")).tag(true)
                }
                .pickerStyle(.segmented).padding(.horizontal, 16).padding(.vertical, 8)
                if second.isLocked || first.isLocked { Spacer() }
                else if overlay { CompareOverlay(before: before, after: after).id(swapped) }
                else { textMode }
            }
            .navigationTitle(tr("Compare PDFs")).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Menu {
                        Button(tr("Swap before and after"), systemImage: "arrow.left.arrow.right") { swapped.toggle() }
                        Toggle(tr("Ignore capital letters"), isOn: $ignoreCase)
                    } label: { Label(tr("Options"), systemImage: "ellipsis.circle") }
                }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
            }
            .pdfPasswordPrompt(second)
        }
        .viewerLanguage()
        .task(id: second.isLocked) { await readText() }
        .task(id: Input(ready: texts != nil, swapped: swapped, ignoreCase: ignoreCase)) { await compare() }
    }

    private struct Input: Equatable { let ready: Bool, swapped: Bool, ignoreCase: Bool }

    /// Page by page, so the screen stays responsive (PDFKit's text is read on the main thread).
    private func readText() async {
        guard texts == nil, !first.isLocked, !second.isLocked else { return }
        read = 0
        func text(_ doc: StudioDocument) async -> [PageTextContent]? {
            var out: [PageTextContent] = []
            for i in 0..<doc.pageCount {
                if Task.isCancelled { return nil }
                out += doc.extractText(pages: [i])
                read += 1
                await Task.yield()
            }
            return out
        }
        guard let a = await text(first), let b = await text(second) else { return }
        texts = (a, b)
    }

    private func compare() async {
        guard let texts else { return }
        let (a, b) = swapped ? (texts.second, texts.first) : (texts.first, texts.second)
        let ignoreCase = ignoreCase
        let r = await Task.detached(priority: .userInitiated) { TextCompare.compare(a, b, ignoreCase: ignoreCase) }.value
        guard !Task.isCancelled else { return }
        result = r
        choose(0)
    }

    private func choose(_ i: Int) {
        active = i
        guard changes.indices.contains(i) else { return }
        showsAfter = !changes[i].after.marks.isEmpty
    }

    // MARK: text

    @ViewBuilder private var textMode: some View {
        if sizeClass == .regular {
            HStack(spacing: 0) {
                list.frame(width: 300)
                Divider()
                column(isAfter: false)
                Divider()
                column(isAfter: true)
            }
        } else {
            GeometryReader { g in
                VStack(spacing: 0) {
                    list.frame(height: g.size.height * 0.38)
                    Divider()
                    Picker(tr("Document"), selection: $showsAfter) {
                        Text(tr("Before")).tag(false)
                        Text(tr("After")).tag(true)
                    }
                    .pickerStyle(.segmented).padding(.horizontal, 16).padding(.top, 8)
                    column(isAfter: showsAfter)
                }
            }
        }
    }

    private func column(isAfter: Bool) -> some View {
        let doc = isAfter ? after : before
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                if sizeClass == .regular { CompareTag(isAfter: isAfter) }
                Text(doc.name).font(.footnote).lineLimit(1).truncationMode(.middle)
            }
            .padding(.vertical, 8)
            ComparePages(document: doc, isAfter: isAfter, changes: changes, active: active) { choose($0) }
                .id(ObjectIdentifier(doc))
        }
        .frame(maxWidth: .infinity)
    }

    private var list: some View {
        Group {
            if let result {
                VStack(spacing: 0) {
                    HStack {
                        VStack(alignment: .leading) {
                            Text(changes.isEmpty ? tr("No changes in the text") : changes.count == 1 ? tr("1 change") : tr("{n} changes", ["n": changes.count])).font(.headline)
                            if !changes.isEmpty { Text(tr("{added} words added, {removed} removed", ["added": result.added, "removed": result.removed])).font(.footnote).foregroundStyle(.secondary) }
                        }
                        .accessibilityElement(children: .combine)
                        Spacer()
                        if changes.count > 1 {
                            Button { choose((active + changes.count - 1) % changes.count) } label: { Image(systemName: "chevron.up").frame(width: 36, height: 36) }
                                .accessibilityLabel(tr("Previous change"))
                            Button { choose((active + 1) % changes.count) } label: { Image(systemName: "chevron.down").frame(width: 36, height: 36) }
                                .accessibilityLabel(tr("Next change"))
                        }
                    }
                    .padding(.horizontal, 16).padding(.bottom, 4)
                    ScrollViewReader { scroll in
                        List {
                            ForEach(Array(changes.enumerated()), id: \.offset) { i, c in row(i, c).id(i) }
                            Section { } footer: { notes(result) }
                        }
                        .listStyle(.plain)
                        .onChange(of: active) { _, i in withAnimation { scroll.scrollTo(i) } }
                    }
                }
            } else {
                let total = first.pageCount + second.pageCount
                ProgressView(value: Double(min(read, total)), total: Double(max(total, 1))) {
                    Text(texts == nil ? tr("Reading page {done} of {total}…", ["done": min(read + 1, total), "total": total]) : tr("Comparing…")).font(.footnote)
                }
                .padding(24).frame(maxHeight: .infinity)
            }
        }
    }

    private func row(_ i: Int, _ c: TextCompare.Change) -> some View {
        Button { choose(i) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(c.kind == .added ? tr("Added") : c.kind == .removed ? tr("Removed") : tr("Changed")).font(.footnote.bold())
                    Spacer()
                    Text(tr("Page {n}", ["n": (c.after.marks.isEmpty ? c.before : c.after).page + 1])).font(.footnote).foregroundStyle(.secondary)
                }
                if !c.before.text.isEmpty { part(c.before.text, isAfter: false).accessibilityLabel(tr("Before: {text}", ["text": c.before.text])) }
                if !c.after.text.isEmpty { part(c.after.text, isAfter: true).accessibilityLabel(tr("After: {text}", ["text": c.after.text])) }
            }
            .foregroundStyle(Color.primary)
        }
        .listRowBackground(i == active ? Color.accentColor.opacity(0.14) : Color.clear)
        .accessibilityAddTraits(i == active ? .isSelected : [])
    }

    private func part(_ text: String, isAfter: Bool) -> some View {
        Text(text).strikethrough(!isAfter).font(.subheadline).lineLimit(6).padding(.leading, 10)
            .overlay(alignment: .leading) { Rectangle().fill(CompareTag.color(isAfter)).frame(width: 3) }
    }

    private func notes(_ r: TextCompare.Result) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([(before.name, r.noTextBefore), (after.name, r.noTextAfter)].filter { !$0.1.isEmpty }, id: \.0) { name, pages in
                Label(tr("\"{name}\" has no text on page(s) {pages}, so they were not compared. Use Overlay, or recognise their text first.",
                         ["name": name, "pages": pages.prefix(8).map { String($0 + 1) }.joined(separator: ", ") + (pages.count > 8 ? "…" : "")]), systemImage: "exclamationmark.triangle")
            }
            Text(tr("Compares the text of the pages. Annotations, form entries and pictures are not compared."))
        }
        .font(.footnote)
    }
}

private struct CompareTag: View {
    let isAfter: Bool
    static func color(_ isAfter: Bool) -> Color { Color(uiColor: UIColor(hex: isAfter ? "#1455d9" : "#d6202b")) }
    var body: some View {
        Text(isAfter ? tr("After") : tr("Before")).font(.footnote.bold()).foregroundStyle(.white)
            .padding(.horizontal, 10).padding(.vertical, 3).background(Self.color(isAfter), in: Capsule())
    }
}

// MARK: overlay

/// Both pages on top of each other: what was removed in red, what was added in blue, the rest in grey.
private struct CompareOverlay: View {
    let before: StudioDocument
    let after: StudioDocument
    @State private var pages = Pages(before: 0, after: 0)
    @State private var shown: (image: UIImage, differs: Bool)?

    struct Pages: Hashable { var before: Int, after: Int }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button { step(-1) } label: { Image(systemName: "chevron.backward").frame(width: 36, height: 36) }
                    .accessibilityLabel(tr("Previous page")).disabled(pages.before == 0 && pages.after == 0)
                Spacer()
                picker(isAfter: false, before, $pages.before)
                picker(isAfter: true, after, $pages.after)
                Spacer()
                Button { step(1) } label: { Image(systemName: "chevron.forward").frame(width: 36, height: 36) }
                    .accessibilityLabel(tr("Next page")).disabled(pages.before == before.pageCount - 1 && pages.after == after.pageCount - 1)
            }
            .padding(.horizontal, 12)
            Text(shown.map { $0.differs ? tr("Red was removed, blue was added.") : tr("These two pages look the same.") } ?? tr("Comparing…"))
                .font(.footnote).foregroundStyle(.secondary)
            ZoomedImage(image: shown?.image).accessibilityLabel(tr("Both pages on top of each other"))
        }
        .task(id: pages) {
            shown = nil
            let a = await PageDrawing.image(before, pages.before, width: 1600), b = await PageDrawing.image(after, pages.after, width: 1600)
            guard !Task.isCancelled, let a, let b else { return }
            let r = await Task.detached(priority: .userInitiated) { PageDrawing.overlay(a, b) }.value
            guard !Task.isCancelled, let r else { return }
            shown = (UIImage(cgImage: r.image), r.differs)
        }
    }

    private func picker(isAfter: Bool, _ doc: StudioDocument, _ page: Binding<Int>) -> some View {
        HStack(spacing: 0) {
            CompareTag(isAfter: isAfter)
            Picker(isAfter ? tr("Page of the second PDF") : tr("Page of the first PDF"), selection: page) {
                ForEach(0..<doc.pageCount, id: \.self) { Text("\($0 + 1)").tag($0) }
            }
        }
    }

    private func step(_ d: Int) {
        pages = Pages(before: min(before.pageCount - 1, max(0, pages.before + d)), after: min(after.pageCount - 1, max(0, pages.after + d)))
    }
}

enum PageDrawing {
    /// A page `width` pixels wide with its form entries, without marks. The content is drawn off the main thread.
    @MainActor static func image(_ document: StudioDocument, _ index: Int, width: Int) async -> CGImage? {
        guard let page = document.pdf.page(at: index) else { return nil }
        let g = document.geometry(page: index), content = page.pageRef
        guard g.size.width > 0, g.size.height > 0 else { return nil }
        let scale = Double(width) / g.size.width, height = max(1, min(8192, Int((g.size.height * scale).rounded())))
        // PDF space to pixels, from where three points land
        let o = g.toPage(CGPoint.zero), ex = g.toPage(CGPoint(x: 1, y: 0)), ey = g.toPage(CGPoint(x: 0, y: 1))
        let toPixels = CGAffineTransform(a: scale * (ex.x - o.x), b: -scale * (ex.y - o.y), c: scale * (ey.x - o.x), d: -scale * (ey.y - o.y),
                                         tx: scale * o.x, ty: Double(height) - scale * o.y)
        let drawn = await Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let ctx = context(width, height) else { return nil }
            ctx.concatenate(toPixels)
            if let content { ctx.drawPDFPage(content) }
            return ctx.makeImage()
        }.value
        let fields = page.annotations.filter { $0.type == "Widget" && $0.shouldDisplay }
        guard let drawn, !fields.isEmpty, let ctx = context(width, height) else { return drawn }
        ctx.draw(drawn, in: CGRect(x: 0, y: 0, width: width, height: height))
        ctx.concatenate(toPixels)
        for f in fields { ctx.saveGState(); f.draw(with: .cropBox, in: ctx); ctx.restoreGState() }
        return ctx.makeImage()
    }

    private static func context(_ width: Int, _ height: Int, gray: Bool = false) -> CGContext? {
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: gray ? width : width * 4,
                            space: gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: gray ? CGImageAlphaInfo.none.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue)
        ctx?.setFillColor(gray: 1, alpha: 1)
        ctx?.fill(CGRect(x: 0, y: 0, width: width, height: height))
        return ctx
    }

    /// `a` in red and `b` in blue on white, what both have in grey, aligned at the top left. The same colours as the web app.
    static func overlay(_ a: CGImage, _ b: CGImage) -> (image: CGImage, differs: Bool)? {
        let w = max(a.width, b.width), h = max(a.height, b.height)
        guard let ga = context(w, h, gray: true), let gb = context(w, h, gray: true), let out = context(w, h) else { return nil }
        ga.draw(a, in: CGRect(x: 0, y: h - a.height, width: a.width, height: a.height))
        gb.draw(b, in: CGRect(x: 0, y: h - b.height, width: b.width, height: b.height))
        guard let pa = ga.data?.assumingMemoryBound(to: UInt8.self), let pb = gb.data?.assumingMemoryBound(to: UInt8.self),
              let po = out.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var differs = false
        for i in 0..<(w * h) {
            let ia = 255 - Int(pa[i]), ib = 255 - Int(pb[i])
            if ia == 0 && ib == 0 { continue }
            let both = min(ia, ib), onlyA = ia - both, onlyB = ib - both
            if onlyA > 64 || onlyB > 64 { differs = true }
            po[i * 4] = UInt8(max(0, 255 - (both * 45 + onlyA * 16 + onlyB * 92) / 100))
            po[i * 4 + 1] = UInt8(max(0, 255 - (both * 45 + onlyA * 87 + onlyB * 67) / 100))
            po[i * 4 + 2] = UInt8(max(0, 255 - (both * 45 + onlyA * 83 + onlyB * 15) / 100))
        }
        return out.makeImage().map { ($0, differs) }
    }
}

private struct ZoomedImage: UIViewRepresentable {
    let image: UIImage?

    final class View: UIScrollView, UIScrollViewDelegate {
        let picture = UIImageView()
        override init(frame: CGRect) {
            super.init(frame: frame)
            delegate = self
            maximumZoomScale = 6
            picture.isAccessibilityElement = true
            picture.accessibilityLabel = tr("Both pages on top of each other")
            addSubview(picture)
            traitOverrides.layoutDirection = .leftToRight
        }
        required init?(coder: NSCoder) { nil }
        func viewForZooming(in scrollView: UIScrollView) -> UIView? { picture }
        private var laidOut = CGSize.zero
        func show(_ image: UIImage?) {
            guard image !== picture.image else { return }
            picture.image = image
            laidOut = .zero
            setNeedsLayout()
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard laidOut != bounds.size, let size = picture.image?.size, size.width > 0 else { return }
            laidOut = bounds.size
            zoomScale = 1
            picture.frame = CGRect(x: 0, y: 0, width: bounds.width, height: bounds.width * size.height / size.width)
            contentSize = picture.frame.size
        }
    }

    func makeUIView(context: Context) -> View { View() }
    func updateUIView(_ view: View, context: Context) { view.show(image) }
}

// MARK: pages with their changes marked

private struct ComparePages: UIViewRepresentable {
    let document: StudioDocument
    let isAfter: Bool
    let changes: [TextCompare.Change]
    let active: Int
    let onPick: (Int) -> Void

    func makeUIView(context: Context) -> ComparePagesView { ComparePagesView(document: document) }
    func updateUIView(_ view: ComparePagesView, context: Context) {
        view.onPick = onPick
        view.show(changes.map { isAfter ? $0.after : $0.before }, active: active, isAfter: isAfter)
    }
}

/// The pages under each other, zoomable. Only pages near the visible part are drawn.
final class ComparePagesView: UIScrollView, UIScrollViewDelegate {
    private final class Page: UIView {
        let picture = UIImageView()
        var marks: [(change: Int, box: Box, view: UIView)] = []
        var drawing: Task<Void, Never>?
    }
    private let document: StudioDocument
    private let sizes: [CGSize]
    private let content = UIView()
    private var pages: [Page] = []
    private var sides: [TextCompare.Side] = []
    private var active = -1
    private var laidOut: CGFloat = 0
    private var goesToActive = false
    var onPick: (Int) -> Void = { _ in }

    init(document: StudioDocument) {
        self.document = document
        sizes = (0..<document.pageCount).map { document.geometry(page: $0).size }
        super.init(frame: .zero)
        delegate = self
        maximumZoomScale = 5
        backgroundColor = .secondarySystemBackground
        addSubview(content)
        traitOverrides.layoutDirection = .leftToRight // the frames below are page coordinates
        pages = sizes.indices.map { i in
            let p = Page()
            p.backgroundColor = .white
            p.isAccessibilityElement = true
            p.accessibilityLabel = tr("Page {n}", ["n": i + 1])
            p.addSubview(p.picture)
            content.addSubview(p)
            return p
        }
        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    }
    required init?(coder: NSCoder) { nil }

    func show(_ next: [TextCompare.Side], active index: Int, isAfter: Bool) {
        let changed = next != sides
        guard changed || index != active else { return }
        sides = next
        active = index
        if changed {
            let color = UIColor(hex: isAfter ? "#1455d9" : "#d6202b")
            for p in pages { p.marks.forEach { $0.view.removeFromSuperview() }; p.marks = [] }
            for (i, s) in sides.enumerated() {
                for m in s.marks where pages.indices.contains(m.page) {
                    let v = UIView()
                    v.backgroundColor = color.withAlphaComponent(0.25)
                    v.isUserInteractionEnabled = false
                    pages[m.page].addSubview(v)
                    pages[m.page].marks.append((i, m.box, v))
                }
            }
            laidOut = 0
        }
        for m in pages.flatMap(\.marks) {
            m.view.layer.borderWidth = m.change == active ? 1.5 : 0
            m.view.layer.borderColor = UIColor.black.cgColor
        }
        goesToActive = true
        setNeedsLayout()
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { content }
    func scrollViewDidScroll(_ scrollView: UIScrollView) { drawNearby() }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.width > 40 else { return }
        if laidOut != bounds.width {
            laidOut = bounds.width
            zoomScale = 1
            var y: CGFloat = 12
            let width = bounds.width - 24
            for (i, p) in pages.enumerated() {
                let scale = width / max(sizes[i].width, 1)
                p.frame = CGRect(x: 12, y: y, width: width, height: sizes[i].height * scale)
                p.picture.frame = p.bounds
                for m in p.marks { m.view.frame = CGRect(x: m.box.x * scale, y: m.box.y * scale, width: m.box.w * scale, height: m.box.h * scale).insetBy(dx: -1, dy: -1) }
                y = p.frame.maxY + 12
            }
            content.frame = CGRect(x: 0, y: 0, width: bounds.width, height: y)
            contentSize = content.frame.size
        }
        if goesToActive { goesToActive = false; goToActive() }
        drawNearby()
    }

    /// Brings the chosen change into the upper third.
    private func goToActive() {
        guard sides.indices.contains(active), pages.indices.contains(sides[active].page) else { return }
        let side = sides[active], p = pages[side.page]
        let y = (p.frame.minY + side.y / max(sizes[side.page].height, 1) * p.frame.height) * zoomScale - bounds.height / 3
        var x = contentOffset.x
        if zoomScale > 1, let m = side.marks.first {
            x = min(max(0, (p.frame.minX + m.box.x / max(sizes[side.page].width, 1) * p.frame.width) * zoomScale - 24), max(0, contentSize.width - bounds.width))
        }
        setContentOffset(CGPoint(x: x, y: min(max(0, y), max(0, contentSize.height - bounds.height))), animated: false)
    }

    private func drawNearby() {
        let near = bounds.insetBy(dx: 0, dy: -bounds.height)
        for (i, p) in pages.enumerated() {
            guard p.convert(p.bounds, to: self).intersects(near) else {
                p.drawing?.cancel(); p.drawing = nil; p.picture.image = nil
                continue
            }
            guard p.drawing == nil else { continue }
            // sharp at twice the size too
            let width = min(2400, Int(p.bounds.width * max(1, traitCollection.displayScale) * 1.5))
            p.drawing = Task { [weak self, weak p] in
                guard let document = self?.document, let image = await PageDrawing.image(document, i, width: width), !Task.isCancelled else { return }
                p?.picture.image = UIImage(cgImage: image)
            }
        }
    }

    @objc private func tapped(_ g: UITapGestureRecognizer) {
        for p in pages {
            let at = g.location(in: p)
            if let hit = p.marks.first(where: { $0.view.frame.insetBy(dx: -6, dy: -6).contains(at) }) { return onPick(hit.change) }
        }
    }
}
#endif
