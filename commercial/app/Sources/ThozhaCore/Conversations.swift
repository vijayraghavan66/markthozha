import Foundation

public struct Message: Codable, Equatable, Sendable, Identifiable {
    public enum Role: String, Codable, Sendable { case user, assistant, system, task }
    public var id: String
    public var role: Role
    public var text: String
    public var at: Date
    public var taskID: String?
    public init(role: Role, text: String, taskID: String? = nil, at: Date = Date()) {
        self.id = newID("msg"); self.role = role; self.text = text; self.at = at; self.taskID = taskID
    }
}

public struct Conversation: Codable, Equatable, Sendable, Identifiable {
    public var id: String
    public var title: String
    public var titleIsUserSet: Bool
    public var created: Date
    public var updated: Date
    public var archived: Bool
    public var messages: [Message]
}

/// Spec F-CONV (commercial/specs/FUNCTIONAL-SPECS.md).
/// Conversations are created only by explicit calls to `create`; nothing in
/// the voice or reconnection paths may create one implicitly.
public final class ConversationStore: @unchecked Sendable {
    struct Doc: Codable { var conversations: [Conversation] = []; var currentID: String? }
    private let store: JSONStore<Doc>
    private var doc: Doc
    private let lock = NSLock()

    public init(paths: AppPaths) {
        store = JSONStore(url: paths.file("conversations.json"))
        doc = store.load(default: Doc())
    }

    private func mutate<T>(_ body: (inout Doc) throws -> T) rethrows -> T {
        lock.lock(); defer { lock.unlock() }
        let r = try body(&doc)
        try? store.save(doc)
        return r
    }

    public var all: [Conversation] {
        lock.lock(); defer { lock.unlock() }
        return doc.conversations.sorted { $0.updated > $1.updated }
    }
    public var active: [Conversation] { all.filter { !$0.archived } }
    public var currentID: String? { lock.lock(); defer { lock.unlock() }; return doc.currentID }

    public func get(_ id: String) -> Conversation? {
        lock.lock(); defer { lock.unlock() }
        return doc.conversations.first { $0.id == id }
    }

    @discardableResult
    public func create(title: String = "New conversation", select: Bool = true) -> Conversation {
        let now = Date()
        let c = Conversation(id: newID("conv"), title: title, titleIsUserSet: false, created: now,
                             updated: now, archived: false, messages: [])
        mutate { d in d.conversations.append(c); if select { d.currentID = c.id } }
        return c
    }

    /// Returns the current conversation, creating the first one only when none exist.
    public func currentOrFirst() -> Conversation {
        if let id = currentID, let c = get(id), !c.archived { return c }
        if let c = active.first { select(c.id); return c }
        return create()
    }

    public func select(_ id: String) { mutate { d in if d.conversations.contains(where: { $0.id == id }) { d.currentID = id } } }

    @discardableResult
    public func append(_ message: Message, to id: String) -> Bool {
        let text = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return false }
        return mutate { d in
            guard let i = d.conversations.firstIndex(where: { $0.id == id }) else { return false }
            d.conversations[i].messages.append(message)
            d.conversations[i].updated = message.at
            if !d.conversations[i].titleIsUserSet, message.role == .user,
               let t = Self.autoTitle(from: text), d.conversations[i].messages.filter({ $0.role == .user }).count <= 2 {
                d.conversations[i].title = t
            }
            return true
        }
    }

    public func rename(_ id: String, to title: String) {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        mutate { d in if let i = d.conversations.firstIndex(where: { $0.id == id }) {
            d.conversations[i].title = String(t.prefix(80)); d.conversations[i].titleIsUserSet = true } }
    }

    public func setArchived(_ id: String, _ archived: Bool) {
        mutate { d in
            if let i = d.conversations.firstIndex(where: { $0.id == id }) { d.conversations[i].archived = archived }
            if archived, d.currentID == id { d.currentID = d.conversations.first { !$0.archived && $0.id != id }?.id }
        }
    }

    public func delete(_ id: String) {
        mutate { d in
            d.conversations.removeAll { $0.id == id }
            if d.currentID == id { d.currentID = d.conversations.first { !$0.archived }?.id }
        }
    }

    public func search(_ q: String) -> [Conversation] {
        let n = q.lowercased().trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return active }
        return all.filter { c in c.title.lowercased().contains(n) || c.messages.contains { $0.text.lowercased().contains(n) } }
    }

    /// Titles must contain at least two words and three letters; otherwise the
    /// placeholder title is kept (prevents noise transcripts becoming titles).
    public static func autoTitle(from text: String) -> String? {
        let words = text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let letters = text.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard words.count >= 2, letters >= 3 else { return nil }
        var t = words.prefix(7).joined(separator: " ")
        t = t.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespaces))
        if t.count > 48 { t = String(t.prefix(47)) + "…" }
        return t.prefix(1).uppercased() + t.dropFirst()
    }
}
