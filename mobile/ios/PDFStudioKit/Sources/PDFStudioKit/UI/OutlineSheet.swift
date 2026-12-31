#if canImport(UIKit)
import PDFKit
import SwiftUI

/// The document's outline (bookmarks). Tapping an entry opens its page.
struct OutlineSheet: View {
    let entries: [OutlineEntry]
    var onOpen: (OutlineEntry) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(Array(entries.enumerated()), id: \.offset) { _, e in
                Button { onOpen(e); dismiss() } label: {
                    HStack {
                        Text(e.title).foregroundStyle(e.page == nil ? Color.secondary : Color.primary)
                        Spacer()
                        if let page = e.page { Text("\(page + 1)").font(.footnote).foregroundStyle(Color.secondary) }
                    }
                    .padding(.leading, CGFloat(min(e.level, 6)) * 16)
                }
                .disabled(e.page == nil)
                .accessibilityLabel(e.page.map { tr("{name}, page {n}", ["name": e.title, "n": $0 + 1]) } ?? e.title)
            }
            .navigationTitle(tr("Outline"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } } }
        }
        .viewerLanguage()
    }
}

extension PDFView {
    /// Scrolls to where an outline entry leads.
    func open(_ entry: OutlineEntry, in document: StudioDocument) {
        guard let index = entry.page, let page = document.pdf.page(at: index) else { return }
        guard let y = entry.y else { return go(to: page) }
        go(to: document.geometry(page: index).toPDF(Box(x: 0, y: y, w: 1, h: 1)), on: page)
    }
}
#endif
