import Foundation

/// Runs `TextEditSession` away from the main thread, and keeps the last document read for the next page.
actor TextEditor {
    struct Key: Equatable, Sendable { let document: ObjectIdentifier; let version: Int }

    private var key: Key?
    private var session: TextEditSession?

    /// Nil when this document has not been read yet.
    func lines(page: Int, key: Key) -> [EditableLine]? { self.key == key ? session?.lines(page: page) ?? [] : nil }
    func blocks(page: Int, key: Key) -> [EditableBlock]? { self.key == key ? session?.blocks(page: page) ?? [] : nil }

    /// False when the document can't be read.
    @discardableResult
    func read(_ data: Data, key: Key) -> Bool {
        if self.key != key || session == nil { session = TextEditSession(data); self.key = key }
        return session != nil
    }

    func replace(_ data: Data, page: Int, line: EditableLine, with text: String) throws -> (Data, TextEditResult) {
        guard let session = TextEditSession(data) else { throw EditTextError.notEditable }
        let (out, result) = try session.replace(page: page, id: line.id, was: line.text, with: text)
        return (out, result)
    }

    func replace(_ data: Data, page: Int, block: EditableBlock, with text: String, look: TextLook) throws -> (Data, TextEditResult) {
        guard let session = TextEditSession(data) else { throw EditTextError.notEditable }
        let (out, result) = try session.replaceBlock(page: page, id: block.id, was: block.text, with: text, look: look)
        return (out, result)
    }
}
