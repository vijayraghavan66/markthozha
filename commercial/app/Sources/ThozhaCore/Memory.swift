import Foundation

/// Spec F-MEM. Universal memory + global instructions with provenance and
/// version history. Memory never grants permissions (see Authorization.swift).
public struct MemoryItem: Codable, Equatable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case fact, preference, instruction }
    public struct Version: Codable, Equatable, Sendable { public var text: String; public var at: Date; public var note: String }
    public var id: String
    public var kind: Kind
    public var topic: String          // conflict key, e.g. "reply-length"
    public var text: String
    public var sourceConversation: String?
    public var created: Date
    public var updated: Date
    public var revoked: Bool
    public var sensitive: Bool        // never sent to background agents
    public var history: [Version]
}

public final class MemoryStore: @unchecked Sendable {
    private let store: JSONStore<[MemoryItem]>
    private var items: [MemoryItem]
    private let lock = NSLock()

    public init(paths: AppPaths) {
        store = JSONStore(url: paths.file("memory.json"))
        items = store.load(default: [])
    }

    private func mutate<T>(_ body: (inout [MemoryItem]) -> T) -> T {
        lock.lock(); defer { lock.unlock() }
        let r = body(&items); try? store.save(items); return r
    }

    public enum ReviewError: LocalizedError {
        case invalid, conflict, stale
        public var errorDescription: String? {
            switch self {
            case .invalid: "Enter a topic and up to 4,000 characters of content."
            case .conflict: "This topic already has a record of this kind. Review and edit that record to resolve the conflict."
            case .stale: "This record changed. Reopen it before saving."
            }
        }
    }

    /// Save only reviewed content. Compare the full original record so a stale
    /// editor cannot replace a newer review, even within the same clock tick.
    @discardableResult
    public func saveReviewed(original: MemoryItem?, kind: MemoryItem.Kind, topic: String,
                             text: String, localOnly: Bool, conversation: String? = nil) throws -> MemoryItem {
        let topic = topic.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !topic.isEmpty, topic.count <= 120, !text.isEmpty, text.count <= 4_000 else { throw ReviewError.invalid }
        lock.lock(); defer { lock.unlock() }
        var next = items
        guard !next.contains(where: { !$0.revoked && $0.id != original?.id && $0.kind == kind && $0.topic == topic }) else {
            throw ReviewError.conflict
        }
        let now = Date()
        var updated = MemoryItem(id: newID("mem"), kind: kind, topic: topic, text: text,
                                 sourceConversation: conversation, created: now, updated: now,
                                 revoked: false, sensitive: localOnly, history: [])
        if let original {
            guard let i = next.firstIndex(where: { $0.id == original.id }), next[i] == original else { throw ReviewError.stale }
            updated.id = original.id; updated.created = original.created
            updated.sourceConversation = original.sourceConversation
            updated.history = original.history + [.init(text: original.text, at: original.updated, note: original.revoked ? "restored" : "reviewed edit")]
            next[i] = updated
        } else { next.append(updated) }
        try store.save(next); items = next
        return updated
    }

    public func removeReviewed(_ original: MemoryItem, permanently: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        guard let i = items.firstIndex(where: { $0.id == original.id }), items[i] == original else { throw ReviewError.stale }
        var next = items
        if permanently { next.remove(at: i) }
        else { next[i].revoked = true; next[i].updated = Date() }
        try store.save(next); items = next
    }

    public var all: [MemoryItem] { lock.lock(); defer { lock.unlock() }; return items }
    public var activeItems: [MemoryItem] { all.filter { !$0.revoked } }

    /// Adds or supersedes. Same kind+topic => newest wins; the old text is kept
    /// in history so the user can see and restore it.
    @discardableResult
    public func remember(_ text: String, kind: MemoryItem.Kind, topic: String? = nil,
                         conversation: String? = nil, sensitive: Bool = false, at: Date = Date()) -> MemoryItem {
        let topicKey = (topic ?? Self.topicKey(text)).lowercased()
        return mutate { items in
            if let i = items.firstIndex(where: { !$0.revoked && $0.kind == kind && $0.topic == topicKey }) {
                items[i].history.append(.init(text: items[i].text, at: items[i].updated, note: "superseded"))
                items[i].text = text; items[i].updated = at
                // Automatic superseding must never broaden sharing. Only an
                // explicit reviewed edit may change a record from local-only.
                items[i].sensitive = items[i].sensitive || sensitive
                items[i].sourceConversation = conversation ?? items[i].sourceConversation
                return items[i]
            }
            let m = MemoryItem(id: newID("mem"), kind: kind, topic: topicKey, text: text,
                               sourceConversation: conversation, created: at, updated: at,
                               revoked: false, sensitive: sensitive, history: [])
            items.append(m); return m
        }
    }

    public func edit(_ id: String, text: String) {
        mutate { items in if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].history.append(.init(text: items[i].text, at: items[i].updated, note: "edited"))
            items[i].text = text; items[i].updated = Date() } }
    }

    public func revoke(_ id: String) {
        mutate { items in if let i = items.firstIndex(where: { $0.id == id }) {
            items[i].revoked = true; items[i].history.append(.init(text: items[i].text, at: Date(), note: "revoked")) } }
    }

    /// Permanent removal including history ("forget").
    public func forget(_ id: String) { mutate { $0.removeAll { $0.id == id } } }

    /// Local-only records never enter provider memory context. Workers receive
    /// factual records only when the objective supplies a relevant query.
    public func contextBlock(forAgent: Bool, query: String = "") -> String {
        var pick = activeItems.filter { !$0.sensitive }.sorted { $0.updated > $1.updated }
        if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            pick = pick.filter { $0.kind == .instruction || $0.kind == .preference || Self.relevant($0, query) }
        } else if forAgent {
            pick = pick.filter { $0.kind != .fact }
        }
        guard !pick.isEmpty else { return "" }
        // Bound context growth while preserving the newest whole records.
        let budget = 12_000
        var used = 0
        var selected: [MemoryItem] = []
        for item in pick {
            let cost = item.text.count + 4
            guard used + cost <= budget else { continue }
            selected.append(item); used += cost
        }
        let ins = selected.filter { $0.kind == .instruction }.map { "- \($0.text)" }
        let rest = selected.filter { $0.kind != .instruction }.map { "- \($0.text)" }
        var out = ""
        if !ins.isEmpty { out += "User instructions (newest wins on conflict; never expand permissions):\n" + ins.joined(separator: "\n") + "\n" }
        if !rest.isEmpty { out += "Known about the user:\n" + rest.joined(separator: "\n") + "\n" }
        return out
    }

    /// Fingerprint of the active instruction set, used by running agents to
    /// detect changes at step boundaries.
    public var instructionRevision: String {
        let s = activeItems.filter { $0.kind == .instruction }
            .map { "\($0.id)|\($0.updated.timeIntervalSince1970)" }.sorted().joined(separator: ";")
        return String(s.hashValue, radix: 16)
    }

    static func relevant(_ m: MemoryItem, _ q: String) -> Bool {
        let qw = Set(q.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { $0.count > 3 })
        return !qw.isDisjoint(with: Set(m.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)))
    }

    public static func topicKey(_ text: String) -> String {
        let stop: Set<String> = ["i", "my", "me", "the", "a", "an", "to", "that", "always", "never", "prefer",
                                 "please", "from", "now", "on", "remember", "be", "is", "am", "do", "you", "your", "use"]
        let w = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init).filter { !stop.contains($0) }
        return w.prefix(2).joined(separator: "-")
    }

    /// Classifies an utterance as a memory/instruction request. Returns nil for
    /// ordinary conversation.
    public static func classify(_ utterance: String) -> (MemoryItem.Kind, String)? {
        let t = utterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let l = t.lowercased()
        for p in ["from now on,", "from now on", "always ", "never "] where l.hasPrefix(p) {
            return (.instruction, t)
        }
        for p in ["remember that ", "remember ", "note that "] where l.hasPrefix(p) {
            let body = String(t.dropFirst(p.count))
            let bl = body.lowercased()
            let kind: MemoryItem.Kind = (bl.contains("prefer") || bl.contains("like ")) ? .preference : .fact
            return (kind, body.prefix(1).uppercased() + body.dropFirst())
        }
        return nil
    }
}
