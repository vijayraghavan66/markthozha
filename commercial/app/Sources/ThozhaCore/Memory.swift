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

    /// Context block for a provider. `forAgent` excludes sensitive items and
    /// facts, keeping only preferences/instructions (least disclosure).
    public func contextBlock(forAgent: Bool, query: String = "") -> String {
        var pick = activeItems.filter { !(forAgent && $0.sensitive) }
        if forAgent { pick = pick.filter { $0.kind != .fact || Self.relevant($0, query) } }
        guard !pick.isEmpty else { return "" }
        let ins = pick.filter { $0.kind == .instruction }.map { "- \($0.text)" }
        let rest = pick.filter { $0.kind != .instruction }.map { "- \($0.text)" }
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
