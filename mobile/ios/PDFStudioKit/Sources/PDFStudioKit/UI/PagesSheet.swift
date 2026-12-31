#if canImport(UIKit)
import PDFKit
import SwiftUI
import UniformTypeIdentifiers

/// Page tools: turn, delete, reorder by drag, add a blank page or another PDF, and share a selection as a new PDF.
/// Every change can be undone.
struct PagesSheet: View {
    @ObservedObject var document: StudioDocument
    /// Opens a page in the viewer.
    var onOpen: (Int) -> Void
    /// Shares the selected pages as a new PDF.
    var onExtract: (Data) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var selection = Set<ObjectIdentifier>()
    @State private var editMode = EditMode.inactive
    @State private var importing = false
    @State private var failure: String?

    private var pages: [(index: Int, page: PDFPage)] {
        (0..<document.pageCount).compactMap { i in document.pdf.page(at: i).map { (i, $0) } }
    }
    private var selected: [Int] { pages.filter { selection.contains(ObjectIdentifier($0.page)) }.map(\.index) }

    var body: some View {
        NavigationStack {
            List(selection: $selection) {
                ForEach(pages, id: \.page) { index, page in
                    row(index, page).tag(ObjectIdentifier(page))
                }
                .onMove { from, to in
                    guard let f = from.first else { return }
                    edit([.move(from: f, to: to > f ? to - 1 : to)])
                }
            }
            .environment(\.editMode, $editMode)
            .navigationTitle(editMode.isEditing && !selected.isEmpty ? tr("{n} selected", ["n": selected.count]) : tr("Pages"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(editMode.isEditing ? tr("Cancel") : tr("Select")) {
                        withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                        selection = []
                    }
                }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Done")) { dismiss() } }
                ToolbarItemGroup(placement: .bottomBar) {
                    if editMode.isEditing {
                        Button { rotate(selected, clockwise: false) } label: { Image(systemName: "rotate.left") }
                            .accessibilityLabel(tr("Rotate left")).disabled(selected.isEmpty)
                        Button { rotate(selected, clockwise: true) } label: { Image(systemName: "rotate.right") }
                            .accessibilityLabel(tr("Rotate right")).disabled(selected.isEmpty)
                        Button(tr("Extract")) { extract() }.disabled(selected.isEmpty)
                        Button(role: .destructive) { delete(selected) } label: { Image(systemName: "trash") }
                            .accessibilityLabel(tr("Delete pages")).disabled(selected.isEmpty || selected.count == document.pageCount)
                    } else {
                        Button { document.undo() } label: { Image(systemName: "arrow.uturn.backward") }
                            .accessibilityLabel(tr("Undo")).disabled(!document.canUndo)
                        Button { document.redo() } label: { Image(systemName: "arrow.uturn.forward") }
                            .accessibilityLabel(tr("Redo")).disabled(!document.canRedo)
                        Spacer()
                        Menu {
                            Button(tr("Blank page at the end"), systemImage: "doc") { attempt { try document.insertBlankPage(at: document.pageCount) } }
                            Button(tr("Another PDF at the end…"), systemImage: "doc.badge.plus") { importing = true }
                        } label: { Label(tr("Add pages"), systemImage: "plus") }
                    }
                }
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.pdf]) { result in
                attempt {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    try document.insertPages(from: Data(contentsOf: url), at: document.pageCount)
                }
            }
            .alert(tr("Couldn't change the pages"), isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
                Button(tr("OK"), role: .cancel) {}
            } message: { Text(failure ?? "") }
        }
        .viewerLanguage()
    }

    private func row(_ index: Int, _ page: PDFPage) -> some View {
        HStack(spacing: 14) {
            PageThumbnail(page: page, version: document.pagesVersion)
                .frame(width: 64, height: 84)
            VStack(alignment: .leading, spacing: 2) {
                Text(tr("Page {n}", ["n": index + 1]))
                let marks = document.annotations.filter { $0.page == index }.count
                if marks > 0 { Text(marks == 1 ? tr("1 mark") : tr("{n} marks", ["n": marks])).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if !editMode.isEditing {
                Menu {
                    Button(tr("Rotate right"), systemImage: "rotate.right") { rotate([index], clockwise: true) }
                    Button(tr("Rotate left"), systemImage: "rotate.left") { rotate([index], clockwise: false) }
                    Button(tr("Move up"), systemImage: "arrow.up") { edit([.move(from: index, to: index - 1)]) }.disabled(index == 0)
                    Button(tr("Move down"), systemImage: "arrow.down") { edit([.move(from: index, to: index + 1)]) }
                        .disabled(index == document.pageCount - 1)
                    Button(tr("Add blank page after"), systemImage: "doc") { attempt { try document.insertBlankPage(at: index + 1) } }
                    Divider()
                    Button(tr("Delete"), systemImage: "trash", role: .destructive) { delete([index]) }.disabled(document.pageCount == 1)
                } label: { Image(systemName: "ellipsis.circle").font(.title3) }
                .accessibilityLabel(tr("Actions for page {n}", ["n": index + 1]))
            }
        }
        .contentShape(Rectangle())
        .onTapGesture {
            guard !editMode.isEditing else {
                let id = ObjectIdentifier(page)
                if selection.remove(id) == nil { selection.insert(id) }
                return
            }
            onOpen(index)
            dismiss()
        }
    }

    private func rotate(_ indices: [Int], clockwise: Bool) { edit(indices.map { .rotate(page: $0, clockwise: clockwise) }) }

    private func delete(_ indices: [Int]) {
        edit(indices.sorted(by: >).map { .delete(page: $0) })
        selection = []
    }

    private func extract() {
        attempt {
            let data = try document.extractPages(selected)
            dismiss()
            onExtract(data)
        }
    }

    private func edit(_ ops: [PageOp]) { attempt { try document.editPages(ops) } }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { failure = error.localizedDescription }
    }
}

private struct PageThumbnail: View {
    let page: PDFPage
    /// Changes when a page is turned, so the picture is drawn again.
    let version: Int
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).border(Color.secondary.opacity(0.3)) } else { Color.clear }
        }
        .task(id: version) { image = page.thumbnail(of: CGSize(width: 192, height: 252), for: .cropBox) }
        .accessibilityHidden(true)
    }
}
#endif
