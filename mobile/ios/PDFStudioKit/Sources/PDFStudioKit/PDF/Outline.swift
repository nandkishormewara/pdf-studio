import PDFKit

/// One entry of a document's outline (bookmarks).
public struct OutlineEntry: Equatable, Sendable {
    public var title: String
    /// 0 for top-level entries
    public var level: Int
    /// 0-based; nil when the entry leads nowhere, for example because its page was deleted
    public var page: Int?
    /// how far down the page, in page units, when the entry says
    public var y: Double?
}

extension StudioDocument {
    /// The outline in reading order; empty when the document has none.
    public var outline: [OutlineEntry] {
        var out: [OutlineEntry] = []
        func walk(_ parent: PDFOutline, _ level: Int) {
            for i in 0..<parent.numberOfChildren where out.count < 5000 {
                guard let item = parent.child(at: i) else { continue }
                let destination = item.destination ?? (item.action as? PDFActionGoTo)?.destination
                var page: Int?, y: Double?
                if let p = destination?.page {
                    let index = pdf.index(for: p)
                    if index != NSNotFound, index < pageCount { page = index }
                }
                if let page, let point = destination?.point, point.y != CGFloat(kPDFDestinationUnspecifiedValue) {
                    let x = point.x == CGFloat(kPDFDestinationUnspecifiedValue) ? 0 : point.x
                    y = max(0, geometry(page: page).toPage(CGPoint(x: x, y: point.y)).y)
                }
                let title = (item.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { out.append(OutlineEntry(title: title, level: level, page: page, y: y)) }
                if level < 32 { walk(item, level + 1) }
            }
        }
        if let root = pdf.outlineRoot { walk(root, 0) }
        return out
    }
}
