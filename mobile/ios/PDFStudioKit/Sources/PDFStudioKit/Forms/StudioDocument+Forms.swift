import Foundation

extension StudioDocument {
    /// The form can be changed: the owner allows it, and nobody else has the document open.
    public var canBuildForm: Bool { !isLocked && !isShared && permissions.modify }

    /// Every box of the form, page by page. Empty when there is no form, or the file can't be read closely enough.
    /// Push buttons are left out: they can't be changed here.
    public func formFields() async -> [FormFieldBox] {
        guard !isLocked, let data = editableData else { return [] }
        let pages = (0..<pageCount).map { geometry(page: $0) }
        if let found = await Task.detached(operation: { FormEditor(data)?.boxes(pages) }).value { return found }
        return leaveExactData() ? await formFields() : []
    }

    /// Adds a field and returns its box. Undoable, like every change of the form; what was filled in stays. A digital
    /// signature is no longer valid afterwards. Throws `FormBuilderError`.
    @discardableResult
    public func addField(_ field: NewFormField) async throws -> FormFieldBox {
        guard (0..<pageCount).contains(field.page) else { throw FormBuilderError.notFound }
        let g = geometry(page: field.page)
        return try await box(changeForm { try $0.add(field, g) })
    }

    /// Changes a field from `formFields`.
    @discardableResult
    public func changeField(_ field: FormFieldBox, _ change: FormFieldChange) async throws -> FormFieldBox {
        let g = geometry(page: field.page), id = field.id
        // a calculation that is new or different shows its result at once
        let isNew = change.rules.map { $0.calculation != nil && $0 != field.rules } ?? false, name = change.name ?? field.name
        return try await box(changeForm(calculating: isNew ? [name.components(separatedBy: ".").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.joined(separator: ".")] : []) { try $0.change(id, change, g); return id })
    }

    /// Adds a field with the same settings at another place, with a name of its own. The copy of a radio button joins the same group.
    @discardableResult
    public func copyField(_ field: FormFieldBox, to rect: Box, page: Int? = nil) async throws -> FormFieldBox {
        let page = page ?? field.page
        guard (0..<pageCount).contains(page) else { throw FormBuilderError.notFound }
        let g = geometry(page: page)
        return try await box(changeForm { try $0.copy(field.id, page: page, rect: rect, g) })
    }

    /// Removes one box, and the field with its last one.
    public func removeField(_ field: FormFieldBox) async throws {
        try await changeForm { try $0.remove(field.id) }
    }

    /// The words printed next to a place on the page, to name a new field after. Empty when there are none.
    public func label(near rect: Box, page: Int, type: FormFieldType) -> String {
        let words = extractText(pages: [page], readingOrder: false).flatMap(\.lines).flatMap(\.words)
        return FormDrawing.nearbyLabel(words, rect, type)
    }

    private func box(_ id: Int) async throws -> FormFieldBox {
        guard let found = await formFields().first(where: { $0.id == id }) else { throw FormBuilderError.notEditable }
        return found
    }

    private func changeForm<T: Sendable>(calculating: Set<String> = [], _ change: @escaping @Sendable (FormEditor) throws -> T) async throws -> T {
        guard !isShared else { throw SharedDocumentError() }
        guard !isLocked, permissions.modify else { throw FormBuilderError.notAllowed }
        return try await rewrite(unreadable: FormBuilderError.notEditable, changed: FormBuilderError.changed, calculating: calculating) { data in
            try await Task.detached {
                guard let editor = FormEditor(data) else { throw FormBuilderError.notEditable }
                let result = try change(editor)
                guard let out = editor.data() else { throw FormBuilderError.notEditable }
                return (out, result)
            }.value
        }
    }
}
