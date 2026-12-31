import CoreGraphics
import Foundation

/// One change to a document's pages. Page numbers are 0-based and refer to the document as it stands when the
/// operation runs: in `[.delete(page: 0), .rotate(page: 0)]` the rotation turns the page that was second.
public enum PageOp: Hashable, Sendable {
    /// Turns a page a quarter turn, clockwise as displayed (or counter-clockwise).
    case rotate(page: Int, clockwise: Bool = true)
    /// Removes a page and the marks on it. A document keeps at least one page.
    case delete(page: Int)
    /// Moves a page so that it ends up at index `to` (`.move(from: 3, to: 0)` makes the fourth page the first).
    case move(from: Int, to: Int)
}

public enum PageEditError: LocalizedError, Equatable {
    case noSuchPage(Int)
    case lastPage
    case unreadable
    /// the owner of a protected PDF forbids it (see `StudioDocument.permissions`)
    case notAllowed

    public var errorDescription: String? {
        switch self {
        case .noSuchPage(let n): tr("There is no page {n}.", ["n": n + 1])
        case .lastPage: tr("A document needs at least one page.")
        case .unreadable: tr("This file can't be opened as a PDF.")
        case .notAllowed: tr("The owner of this PDF doesn't allow this change.")
        }
    }
}

/// Page operations on the model: which source page ends up where, how far it is turned, and the annotations carried
/// along. Same rules as the web and Android SDKs: deleting a page drops its marks and renumbers later pages; a move
/// renumbers; a rotation turns each mark with the page, while text boxes, notes, stamps and signatures keep their
/// size and stay upright, with their centre turned with the page.
public enum PageEdits {
    public struct Page: Equatable, Sendable {
        /// Index in the original document.
        public let source: Int
        public let geometry: PageGeometry
        public static func == (a: Page, b: Page) -> Bool {
            a.source == b.source && a.geometry.crop == b.geometry.crop && a.geometry.rotation == b.geometry.rotation
        }
    }

    public static func apply(_ ops: [PageOp], geometries: [PageGeometry],
                             annotations: [Annotation]) throws -> (pages: [Page], annotations: [Annotation]) {
        var pages = geometries.enumerated().map { Page(source: $0.offset, geometry: $0.element) }
        var marks = annotations.filter { pages.indices.contains($0.page) }
        func check(_ i: Int) throws { if !pages.indices.contains(i) { throw PageEditError.noSuchPage(i) } }
        for op in ops {
            switch op {
            case .rotate(let page, let clockwise):
                try check(page)
                let g = pages[page].geometry
                marks = marks.map { $0.page == page ? rotate($0, page: g.size, clockwise: clockwise) : $0 }
                pages[page] = Page(source: pages[page].source,
                                   geometry: PageGeometry(crop: g.crop, rotation: g.rotation + (clockwise ? 90 : 270)))
            case .delete(let page):
                try check(page)
                guard pages.count > 1 else { throw PageEditError.lastPage }
                pages.remove(at: page)
                marks = marks.filter { $0.page != page }.map { a in
                    var a = a
                    if a.page > page { a.page -= 1 }
                    return a
                }
            case .move(let from, let to):
                try check(from)
                try check(to)
                guard from != to else { continue }
                var order = Array(pages.indices)
                order.insert(order.remove(at: from), at: to)
                var newIndex = [Int](repeating: 0, count: order.count)
                for (new, old) in order.enumerated() { newIndex[old] = new }
                pages = order.map { pages[$0] }
                marks = marks.map { a in var a = a; a.page = newIndex[a.page]; return a }
            }
        }
        return (pages, marks)
    }

    /// A point on a page of `size` (as displayed) after the page turns a quarter turn.
    static func rotate(_ p: Pt, page size: CGSize, clockwise: Bool) -> Pt {
        clockwise ? Pt(x: Double(size.height) - p.y, y: p.x) : Pt(x: p.y, y: Double(size.width) - p.x)
    }

    static func rotate(_ b: Box, page size: CGSize, clockwise: Bool) -> Box {
        .spanning(rotate(Pt(x: b.x, y: b.y), page: size, clockwise: clockwise),
                  rotate(Pt(x: b.maxX, y: b.maxY), page: size, clockwise: clockwise))
    }

    /// `b` with its centre turned with the page and its size kept (content that must stay upright).
    private static func turnCentre(_ b: Box, page size: CGSize, clockwise: Bool) -> Box {
        let c = rotate(Pt(x: b.x + b.w / 2, y: b.y + b.h / 2), page: size, clockwise: clockwise)
        return Box(x: c.x - b.w / 2, y: c.y - b.h / 2, w: b.w, h: b.h)
    }

    /// One mark after its page (of `size` as displayed) turns a quarter turn.
    static func rotate(_ a: Annotation, page size: CGSize, clockwise: Bool) -> Annotation {
        func pt(_ p: Pt) -> Pt { rotate(p, page: size, clockwise: clockwise) }
        var t = a
        t.rects = a.rects?.map { rotate($0, page: size, clockwise: clockwise) }
        t.points = a.points?.map(pt)
        t.paths = a.paths?.map { $0.map(pt) }
        t.callout = a.callout?.map(pt)
        guard let r = a.rect else { return t }
        switch a.kind {
        case .rect, .ellipse, .redact, .highlight, .underline, .strikeout:
            t.rect = rotate(r, page: size, clockwise: clockwise)
        case .freetext:
            guard var line = t.callout, line.count >= 2 else {
                t.rect = turnCentre(r, page: size, clockwise: clockwise)
                return t
            }
            // The text box stays upright; the leader's tip and knee turn with the page and its end meets the box again.
            var inner = r
            if let i = a.inset, i.count == 4 { inner = Box(x: r.x + i[0], y: r.y + i[1], w: r.w - i[0] - i[2], h: r.h - i[1] - i[3]) }
            let box = turnCentre(inner, page: size, clockwise: clockwise)
            line[line.count - 1] = onEdge(box, line[line.count - 1])
            let outer = Box.union([box, Box.bounding(line) ?? box]) ?? box
            t.rect = outer
            t.callout = line
            t.inset = [box.x - outer.x, box.y - outer.y, outer.maxX - box.maxX, outer.maxY - box.maxY]
        default:
            t.rect = turnCentre(r, page: size, clockwise: clockwise)
        }
        return t
    }

    /// The point on the outline of `b` nearest to `p`.
    static func onEdge(_ b: Box, _ p: Pt) -> Pt {
        let x = min(max(p.x, b.x), b.maxX), y = min(max(p.y, b.y), b.maxY)
        if x != p.x || y != p.y { return Pt(x: x, y: y) }
        let d = [abs(p.x - b.x), abs(b.maxX - p.x), abs(p.y - b.y), abs(b.maxY - p.y)]
        switch d.firstIndex(of: d.min()!)! {
        case 0: return Pt(x: b.x, y: p.y)
        case 1: return Pt(x: b.maxX, y: p.y)
        case 2: return Pt(x: p.x, y: b.y)
        default: return Pt(x: p.x, y: b.maxY)
        }
    }
}
