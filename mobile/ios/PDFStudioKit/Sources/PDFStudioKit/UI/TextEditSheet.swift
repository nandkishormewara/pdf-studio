#if os(iOS)
import SwiftUI
import UIKit

/// A tapped paragraph, and the line of it that was tapped.
struct TextEdit: Identifiable {
    let id = UUID()
    let page: Int
    let block: EditableBlock
    let line: EditableLine
}

/// What is typed and chosen in the sheet, apart from the views.
struct TextEditDraft {
    let block: EditableBlock
    /// set when one line of the paragraph is edited on its own
    private(set) var line: EditableLine?
    var text: String
    private(set) var look = TextLook()

    init(_ block: EditableBlock) { self.block = block; text = block.text }

    static let sizes = 2.0...200.0

    var isRightToLeft: Bool { line?.isRightToLeft ?? block.isRightToLeft }
    var isParagraph: Bool { line == nil && block.lines.count > 1 }
    var isChanged: Bool { !text.utf16.elementsEqual((line?.text ?? block.text).utf16) || !look.isEmpty }

    mutating func editOnly(_ line: EditableLine) {
        self.line = line
        text = line.text
        look = TextLook()
    }

    // a value that is the text's own again is no change
    var size: Double {
        get { look.size ?? block.size }
        set { look.size = Self.sizes.contains(newValue) && abs(newValue - block.size) > 0.05 ? newValue : nil }
    }
    var color: String {
        get { look.color ?? block.color }
        set { look.color = newValue == block.color ? nil : newValue }
    }
    /// nil keeps the font
    var family: FontFamilyKind? {
        get { look.family }
        set { look.family = newValue }
    }
    var bold: Bool {
        get { look.bold ?? block.bold }
        set { look.bold = newValue == block.bold ? nil : newValue }
    }
    var italic: Bool {
        get { look.italic ?? block.italic }
        set { look.italic = newValue == block.italic ? nil : newValue }
    }
}

/// Changes or removes a paragraph of the page's own text, or one line of it.
struct TextEditSheet: View {
    let document: StudioDocument
    let edit: TextEdit
    let onSaved: (_ result: TextEditResult, _ newFont: Bool) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: TextEditDraft
    @State private var saving = false
    @State private var problem: String?
    @FocusState private var focused: Bool

    init(document: StudioDocument, edit: TextEdit, onSaved: @escaping (TextEditResult, Bool) -> Void) {
        self.document = document
        self.edit = edit
        self.onSaved = onSaved
        _draft = State(initialValue: TextEditDraft(edit.block))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section { field } footer: { status }
                if draft.line == nil { TextLookSection(draft: $draft) }
                actions
            }
            .disabled(saving)
            .navigationTitle(tr("Edit text"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { buttons }
            .onAppear { focused = true }
            .onChange(of: draft.text) { problem = nil }
            .onChange(of: draft.look) { problem = nil }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(saving)
        .viewerLanguage()
    }

    @ViewBuilder private var field: some View {
        if draft.isParagraph {
            SwiftUI.TextEditor(text: $draft.text)
                .frame(minHeight: 120, maxHeight: 260)
                .scrollContentBackground(.hidden)
                .modifier(TextPreview(draft: draft))
                .focused($focused).accessibilityLabel(tr("Text of the paragraph"))
        } else {
            TextField(tr("Text of the line"), text: $draft.text)
                .submitLabel(.done).onSubmit { save() }
                .modifier(TextPreview(draft: draft))
                .focused($focused).accessibilityLabel(tr("Text of the line"))
        }
    }

    @ViewBuilder private var status: some View {
        if let problem { Text(problem).foregroundStyle(.red) } else if saving { Text(tr("Saving…")) }
    }

    private var actions: some View {
        Section {
            if draft.isParagraph {
                Button(tr("Only this line")) { draft.editOnly(edit.line); focused = true }
                    .accessibilityHint(tr("Change this line without wrapping the paragraph again"))
            }
            Button(draft.isParagraph ? tr("Delete paragraph") : tr("Delete line"), role: .destructive) { draft.text = ""; save() }
        }
    }

    @ToolbarContentBuilder private var buttons: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() }.disabled(saving) }
        ToolbarItem(placement: .confirmationAction) { Button(tr("Save text")) { save() }.disabled(saving || !draft.isChanged) }
    }

    private func save() {
        guard !saving else { return }
        guard draft.isChanged else { dismiss(); return }
        saving = true
        problem = nil
        let draft = draft
        Task {
            do {
                let result = if let line = draft.line { try await document.replaceText(page: edit.page, line: line, with: draft.text) } else {
                    try await document.replaceText(page: edit.page, block: draft.block, with: draft.text, look: draft.look)
                }
                dismiss()
                onSaved(result, draft.look.family != nil || draft.look.bold != nil || draft.look.italic != nil)
            } catch {
                problem = error.localizedDescription
                UIAccessibility.post(notification: .announcement, argument: error.localizedDescription)
            }
            saving = false
        }
    }
}

/// Shows the text about as it looks on the page.
private struct TextPreview: ViewModifier {
    let draft: TextEditDraft

    func body(content: Content) -> some View {
        content
            .font(font)
            .foregroundStyle(Color(uiColor: PlatformColor(hex: draft.color)))
            .autocorrectionDisabled()
            // the text starts at the edge it has on the page, whatever the language of the app
            .multilineTextAlignment(.leading)
            .environment(\.layoutDirection, draft.isRightToLeft ? .rightToLeft : .leftToRight)
            .listRowBackground(isLight ? Color(white: 0.13) : .white)
            .environment(\.colorScheme, isLight ? .dark : .light)
    }

    private var font: Font {
        let name = switch draft.family ?? draft.block.family { case .sans: "Helvetica"; case .serif: "Times New Roman"; case .mono: "Courier New" }
        let font = Font.custom(name, size: min(28, max(15, draft.size))).weight(draft.bold ? .bold : .regular)
        return draft.italic ? font.italic() : font
    }

    /// Light text is edited on a dark ground.
    private var isLight: Bool {
        let c = RGB(hex: draft.color)
        return (0.3 * c.r + 0.59 * c.g + 0.11 * c.b) * 255 > 170
    }
}

private struct TextLookSection: View {
    @Binding var draft: TextEditDraft
    /// the size as it is being typed
    @State private var typed: String?
    @FocusState private var typing: Bool

    var body: some View {
        Section {
            size
            ColorPicker(tr("Colour"), selection: color, supportsOpacity: false)
            Picker(tr("Font"), selection: $draft.family) {
                Text(tr("Keep")).tag(FontFamilyKind?.none)
                Text("Helvetica").tag(FontFamilyKind?.some(.sans))
                Text("Times").tag(FontFamilyKind?.some(.serif))
                Text("Courier").tag(FontFamilyKind?.some(.mono))
            }
            Toggle(tr("Bold"), isOn: $draft.bold)
            Toggle(tr("Italic"), isOn: $draft.italic)
        }
    }

    private var size: some View {
        HStack {
            Text(tr("Size")).accessibilityHidden(true)
            TextField(tr("Size"), text: Binding(get: { typed ?? shown }, set: type))
                .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                .focused($typing).onChange(of: typing) { typed = nil }
                .accessibilityLabel(tr("Size"))
            Stepper(tr("Size"), value: Binding(get: { draft.size }, set: { typed = nil; draft.size = $0 }), in: TextEditDraft.sizes, step: 0.5)
                .labelsHidden().accessibilityValue(shown)
        }
    }

    private var shown: String { draft.size.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }

    private func type(_ text: String) {
        typed = text
        draft.size = (try? Double(text, format: .number)) ?? Double(text) ?? draft.block.size
    }

    private var color: Binding<Color> {
        Binding(get: { Color(uiColor: PlatformColor(hex: draft.color)) }, set: { if let c = UIColor($0).rgba?.0 { draft.color = c.hex } })
    }
}
#endif
