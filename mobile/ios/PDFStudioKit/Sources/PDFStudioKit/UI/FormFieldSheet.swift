#if os(iOS)
import SwiftUI
import UIKit

/// The kinds of field to add, shown in place of the colours while a form is built.
struct FormKindsBar: View {
    @ObservedObject var builder: FormBuilder
    /// for VoiceOver, which can't draw on the page
    let addInMiddle: () -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(FormFieldType.new, id: \.self) { kind in
                    let isOn = builder.kind == kind
                    Button {
                        builder.kind = isOn ? nil : kind
                        if kind != .radio { builder.selectedID = nil }
                    } label: {
                        Label(kind.title, systemImage: kind.symbol).font(.footnote)
                            .padding(.horizontal, 10).frame(minHeight: 34)
                            .background(isOn ? Color.accentColor.opacity(0.18) : Color(uiColor: .tertiarySystemFill), in: Capsule())
                    }
                    .accessibilityAddTraits(isOn ? .isSelected : [])
                    .accessibilityAction(named: tr("Add to the middle of the page")) { builder.kind = kind; addInMiddle() }
                }
            }
            .padding(.horizontal, 16)
        }
    }
}

/// The selected field with what can be done to it, or what the tool does now. It keeps its height, so that the page
/// doesn't move away under the finger when a field is selected.
struct FormFieldBar: View {
    @ObservedObject var builder: FormBuilder
    let showSettings: (FormFieldBox) -> Void

    var body: some View {
        Group { if let f = builder.selected { field(f) } else { Text(hint).font(.footnote).foregroundStyle(.secondary).frame(maxWidth: .infinity) } }
            .frame(minHeight: 40)
            .padding(.horizontal, 16).padding(.vertical, 6)
            .background(.thinMaterial)
    }

    private func field(_ f: FormFieldBox) -> some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 1) {
                Text(f.type == .radio ? "\(f.name): \(f.value)" : f.name).font(.footnote.bold()).lineLimit(1)
                Text(f.isSigned ? tr("This field is signed, so it can't be changed.") : f.type.title).font(.caption).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            if !f.isSigned {
                Button { showSettings(f) } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel(tr("Field settings"))
            }
            Button { builder.duplicate(f) } label: { Image(systemName: "plus.square.on.square") }.accessibilityLabel(tr("Duplicate"))
            if !f.isSigned {
                Button(role: .destructive) { builder.remove(f) } label: { Image(systemName: "trash") }.accessibilityLabel(tr("Delete field"))
            }
        }
    }

    private var hint: String {
        if builder.kind == nil { return tr("Tap a field to select it. Then drag it to move it, or drag its corner to change its size.") }
        if builder.kind == .radio { return tr("The next button starts a new group.") }
        return tr("Drag on the page to add a field, or tap for the usual size.")
    }
}

/// Which group the next radio button joins, over the page.
struct FormGroupHint: View {
    @ObservedObject var builder: FormBuilder

    var body: some View {
        if builder.kind == .radio, let f = builder.selected, f.type == .radio {
            HStack(spacing: 10) {
                Text(tr("The next button joins the group \"{name}\".", ["name": f.name])).font(.footnote)
                Button(tr("Start a new group")) { builder.selectedID = nil }.font(.footnote.bold())
            }
            .padding(.horizontal, 12).padding(.vertical, 6).background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16)).padding(.top, 8).padding(.horizontal, 12)
        }
    }
}

private extension FormRules.Operation {
    var title: String {
        switch self {
        case .sum: tr("Sum"); case .product: tr("Product"); case .average: tr("Average"); case .minimum: tr("Smallest value"); case .maximum: tr("Largest value")
        }
    }
}

/// The settings of one field, saved together.
struct FormFieldSheet: View {
    let builder: FormBuilder
    @Environment(\.dismiss) private var dismiss
    @State private var draft: FormFieldDraft
    @State private var saving = false
    @State private var problem: String?

    init(builder: FormBuilder, field: FormFieldBox) {
        self.builder = builder
        _draft = State(initialValue: FormFieldDraft(field))
    }

    private var type: FormFieldType { draft.field.type }
    private var isChanged: Bool { draft.change != FormFieldChange() }

    var body: some View {
        NavigationStack {
            Form {
                if let problem { Section { Text(problem).foregroundStyle(.red) } }
                names
                if type == .dropdown || type == .list { options }
                if type == .text, !draft.isMultiline { entries; if draft.entry != .date { calculation } }
                switches
                if type == .text || type == .dropdown || type == .list { sizes }
            }
            .disabled(saving)
            .navigationTitle(type.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(tr("Cancel")) { dismiss() }.disabled(saving) }
                ToolbarItem(placement: .confirmationAction) { Button(tr("Save")) { save() }.disabled(saving || !isChanged) }
            }
        }
        .presentationDetents([.medium, .large])
        .interactiveDismissDisabled(saving || isChanged)
        .viewerLanguage()
    }

    @ViewBuilder private var names: some View {
        Section {
            row(type == .radio ? tr("Group name") : tr("Name"), $draft.name)
        } footer: {
            Text(type == .radio ? tr("Only one button of a group can be chosen.") : tr("Used in exported form data. Each field needs its own name."))
        }
        if type == .radio { Section { row(tr("Value of this button"), $draft.value) } }
        Section { row(tr("Description"), $draft.label) } footer: { Text(tr("Read aloud by screen readers.")) }
    }

    private var options: some View {
        Section(tr("Options, one per line")) {
            SwiftUI.TextEditor(text: $draft.options).autocorrectionDisabled().frame(minHeight: 100, maxHeight: 220).accessibilityLabel(tr("Options, one per line"))
        }
    }

    private var switches: some View {
        Section {
            Toggle(tr("Required"), isOn: $draft.isRequired)
            Toggle(tr("Read only"), isOn: $draft.isReadOnly)
            Toggle(tr("Border"), isOn: $draft.hasBorder)
            if type == .text { Toggle(tr("Several lines"), isOn: $draft.isMultiline) }
        }
    }

    private var entries: some View {
        Section {
            Picker(tr("What can be entered"), selection: Binding(get: { draft.entry }, set: { draft.setEntry($0) })) {
                Text(tr("Any text")).tag(FormFieldDraft.Entry.text)
                Text(tr("Number")).tag(FormFieldDraft.Entry.number)
                Text(tr("Date")).tag(FormFieldDraft.Entry.date)
            }
            if draft.entry == .number {
                Picker(tr("Decimal places"), selection: $draft.decimals) { ForEach(0...FormRules.maxDecimals, id: \.self) { Text("\($0)") } }
                if draft.operation == nil || !draft.minimum.isEmpty || !draft.maximum.isEmpty {
                    row(tr("Smallest number allowed"), $draft.minimum, empty: tr("No limit")).keyboardType(.numbersAndPunctuation)
                    row(tr("Largest number allowed"), $draft.maximum, empty: tr("No limit")).keyboardType(.numbersAndPunctuation)
                }
            }
            if draft.entry == .date {
                Picker(tr("Date format"), selection: $draft.pattern) {
                    let own = FormFieldDraft(draft.field).pattern
                    ForEach(FormRules.datePatterns + (FormRules.datePatterns.contains(own) ? [] : [own]), id: \.self) { Text($0).leftToRight() }
                }
            }
        } footer: {
            if draft.field.hasOwnScript { Text(tr("This field has a script of its own. PDF Studio keeps it, but doesn't run it.")) }
        }
    }

    @ViewBuilder private var calculation: some View {
        Section {
            Picker(tr("Calculation"), selection: Binding(get: { draft.operation }, set: { draft.setOperation($0) })) {
                Text(tr("No calculation")).tag(FormRules.Operation?.none)
                ForEach(FormRules.Operation.allCases, id: \.self) { Text($0.title).tag(Optional($0)) }
            }
        }
        if draft.operation != nil {
            let names = draft.possibleSources(builder.fields)
            Section(tr("Fields to calculate with")) {
                if names.isEmpty { Text(tr("Add the text fields to calculate with first.")).font(.footnote).foregroundStyle(.secondary) }
                ForEach(names, id: \.self) { name in
                    Toggle(name, isOn: Binding(get: { draft.isSource(name) }, set: { draft.setSource(name, $0, of: names) }))
                }
            }
        }
    }

    private var sizes: some View {
        Section {
            if type == .text { row(tr("Longest text (characters)"), $draft.maxLength, empty: tr("No limit")).keyboardType(.numberPad) }
            row(tr("Text size"), $draft.fontSize, empty: tr("Fits the box")).keyboardType(.decimalPad)
        }
    }

    // names and values are data: the keyboard must not correct them
    private func row(_ title: String, _ text: Binding<String>, empty: String = "") -> some View {
        LabeledContent { TextField(empty, text: text).autocorrectionDisabled().multilineTextAlignment(.trailing).accessibilityLabel(title) } label: { Text(title).accessibilityHidden(true) }
    }

    private func save() {
        guard !saving else { return }
        if let wrong = draft.wrongLimit {
            problem = tr("{field}: enter a number.", ["field": wrong == draft.minimum ? tr("Smallest number allowed") : tr("Largest number allowed")])
            UIAccessibility.post(notification: .announcement, argument: problem)
            return
        }
        saving = true
        problem = nil
        Task {
            do {
                try await builder.save(draft.field, draft.change)
                dismiss()
            } catch {
                problem = error.localizedDescription
                UIAccessibility.post(notification: .announcement, argument: error.localizedDescription)
            }
            saving = false
        }
    }
}
#endif
