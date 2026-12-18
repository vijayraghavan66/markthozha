import Foundation

/// Meeting Intelligence. Consent-gated, on-device transcription with local extraction of
/// decisions and action items. Nothing is captured until the user affirms that every
/// participant has been told; nothing leaves the Mac unless the user explicitly delegates
/// an approved action item; meeting memory is local-only by default.
public struct MeetingSegment: Codable, Equatable, Sendable {
    public var at: Date
    public var text: String
    public init(at: Date, text: String) { self.at = at; self.text = text }
}

public struct MeetingActionItem: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case proposed, approved, delegated, dismissed }
    public var id: String
    public var text: String
    public var owner: String?
    public var status: Status
    public var taskID: String?
}

public struct MeetingRecord: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable { case recording, paused, ended }
    public var id: String
    public var title: String
    public var started: Date
    public var ended: Date?
    public var state: State
    /// The user's explicit affirmation that all participants were informed. Required.
    public var consentAffirmedAt: Date
    public var segments: [MeetingSegment]
    public var decisions: [String]
    public var actionItems: [MeetingActionItem]
    public var savedToMemory: Bool
}

public enum MeetingError: Error, Equatable { case consentRequired, notRecording, unknownMeeting, alreadyRecording }

public enum MeetingExtractor {
    private static let decisionCues = ["we decided", "decided to", "decision is", "we agreed", "agreed to", "let's go with",
                                       "lets go with", "we'll go with", "final answer is", "we are going with", "we're going with"]
    private static let actionCues = ["i will ", "i'll ", "will send", "will follow up", "will prepare", "needs to ", "need to ",
                                     "action item", "todo", "to do:", "follow up", "can you ", "please ", "by tomorrow",
                                     "by friday", "by monday", "by next week", "let's schedule", "assign"]

    /// Splits transcript text into sentences.
    public static func sentences(_ text: String) -> [String] {
        var out: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .localized]) { s, _, _, _ in
            if let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), s.count > 3 { out.append(s) }
        }
        return out
    }

    public static func isDecision(_ s: String) -> Bool { let l = s.lowercased(); return decisionCues.contains { l.contains($0) } }
    public static func isAction(_ s: String) -> Bool {
        let l = s.lowercased()
        if l.hasSuffix("?") && !l.hasPrefix("can you") { return false }
        // "<Name> will <verb>" is a commitment regardless of the verb.
        if owner(s) != nil, l.contains(" will ") || l.contains(" needs to ") || l.contains(" should ") { return true }
        return actionCues.contains { l.contains($0) }
    }

    /// "Priya will send the deck" -> owner "Priya". "I'll ..." -> "Me". Otherwise nil.
    public static func owner(_ s: String) -> String? {
        let words = s.split(separator: " ").map(String.init)
        guard let first = words.first else { return nil }
        let l = first.lowercased()
        if l == "i" || l == "i'll" || l == "i’ll" { return "Me" }
        if words.count > 1, ["will", "needs", "should", "to"].contains(words[1].lowercased()),
           first.first?.isUppercase == true, first.count > 1 { return first.trimmingCharacters(in: .punctuationCharacters) }
        return nil
    }

    /// Deterministic, local extraction. Redacts secrets before anything is stored as an item.
    public static func extract(_ segments: [MeetingSegment]) -> (decisions: [String], actions: [(String, String?)]) {
        var decisions: [String] = [], actions: [(String, String?)] = [], seen = Set<String>()
        for s in sentences(segments.map(\.text).joined(separator: " ")) {
            let clean = Redactor.redact(s), key = clean.lowercased()
            guard !seen.contains(key) else { continue }
            if isDecision(clean) { decisions.append(clean); seen.insert(key) }
            else if isAction(clean) { actions.append((clean, owner(clean))); seen.insert(key) }
        }
        return (decisions, actions)
    }

    /// A short local summary: duration, key decisions and open items.
    public static func summary(_ m: MeetingRecord, now: Date = Date()) -> String {
        let mins = max(1, Int(((m.ended ?? now).timeIntervalSince(m.started)) / 60))
        var lines = ["\(m.title) — \(mins) min, \(m.segments.count) transcript segments."]
        if !m.decisions.isEmpty { lines.append("Decisions: " + m.decisions.prefix(5).joined(separator: " | ")) }
        let open = m.actionItems.filter { $0.status != .dismissed }
        if !open.isEmpty { lines.append("Action items: " + open.prefix(8).map { ($0.owner.map { "\($0): " } ?? "") + $0.text }.joined(separator: " | ")) }
        if m.decisions.isEmpty && open.isEmpty { lines.append("No decisions or action items detected yet.") }
        return lines.joined(separator: "\n")
    }
}

public final class MeetingStore: @unchecked Sendable {
    private let store: JSONStore<[MeetingRecord]>
    private var meetings: [MeetingRecord]
    private let lock = NSLock()
    public var onChange: (@Sendable () -> Void)?

    public init(paths: AppPaths) {
        store = JSONStore(url: paths.file("meetings.json"))
        meetings = store.load(default: [])
        // A meeting left recording by a crash must not silently resume capturing.
        var changed = false
        for i in meetings.indices where meetings[i].state != .ended { meetings[i].state = .paused; changed = true }
        if changed { try? store.save(meetings) }
    }

    private func mutate<T>(_ body: (inout [MeetingRecord]) throws -> T) rethrows -> T {
        lock.lock()
        let r: T
        do { r = try body(&meetings) } catch { lock.unlock(); throw error }
        try? store.save(meetings)
        lock.unlock()
        onChange?()
        return r
    }

    public var all: [MeetingRecord] { lock.lock(); defer { lock.unlock() }; return meetings.sorted { $0.started > $1.started } }
    public func get(_ id: String) -> MeetingRecord? { all.first { $0.id == id } }
    public var active: MeetingRecord? { all.first { $0.state == .recording } }

    /// Starts only with explicit consent affirmation and never alongside another recording.
    public func start(title: String, consentAffirmed: Bool, at: Date = Date()) throws -> MeetingRecord {
        guard consentAffirmed else { throw MeetingError.consentRequired }
        return try mutate { list in
            if list.contains(where: { $0.state == .recording }) { throw MeetingError.alreadyRecording }
            let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let m = MeetingRecord(id: newID("meet"), title: t.isEmpty ? "Meeting" : String(t.prefix(80)), started: at, ended: nil,
                                  state: .recording, consentAffirmedAt: at, segments: [], decisions: [], actionItems: [], savedToMemory: false)
            list.append(m); return m
        }
    }

    /// Appends a finalized transcript segment and refreshes extraction. Rejected unless recording.
    @discardableResult
    public func append(_ id: String, text: String, at: Date = Date()) throws -> MeetingRecord {
        let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try mutate { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { throw MeetingError.unknownMeeting }
            guard list[i].state == .recording else { throw MeetingError.notRecording }
            if !clean.isEmpty { list[i].segments.append(.init(at: at, text: Redactor.redact(clean))) }
            Self.reextract(&list[i])
            return list[i]
        }
    }

    private static func reextract(_ m: inout MeetingRecord) {
        let (decisions, actions) = MeetingExtractor.extract(m.segments)
        m.decisions = decisions
        // Preserve user decisions (approved/delegated/dismissed) on items already seen.
        var items = m.actionItems
        for (text, owner) in actions where !items.contains(where: { $0.text == text }) {
            items.append(.init(id: newID("act"), text: text, owner: owner, status: .proposed, taskID: nil))
        }
        m.actionItems = items
    }

    public func setState(_ id: String, _ state: MeetingRecord.State, at: Date = Date()) throws {
        try mutate { list in
            guard let i = list.firstIndex(where: { $0.id == id }) else { throw MeetingError.unknownMeeting }
            if state == .recording, list.contains(where: { $0.state == .recording && $0.id != id }) { throw MeetingError.alreadyRecording }
            guard list[i].state != .ended else { return }
            list[i].state = state
            if state == .ended { list[i].ended = at }
        }
    }

    public func setItem(_ id: String, item: String, status: MeetingActionItem.Status, taskID: String? = nil) throws {
        try mutate { list in
            guard let i = list.firstIndex(where: { $0.id == id }),
                  let j = list[i].actionItems.firstIndex(where: { $0.id == item }) else { throw MeetingError.unknownMeeting }
            // Delegation requires prior approval; a dismissed item cannot be delegated.
            if status == .delegated && list[i].actionItems[j].status != .approved { return }
            list[i].actionItems[j].status = status
            if let taskID { list[i].actionItems[j].taskID = taskID }
        }
    }

    /// Saves the summary into memory as a local-only fact (never sent to providers by default).
    public func saveToMemory(_ id: String, memory: MemoryStore) -> MemoryItem? {
        guard let m = get(id) else { return nil }
        let item = memory.remember(MeetingExtractor.summary(m), kind: .fact, topic: "meeting-\(m.id)", sensitive: true)
        try? mutate { list in if let i = list.firstIndex(where: { $0.id == id }) { list[i].savedToMemory = true } }
        return item
    }

    public func delete(_ id: String) { mutate { $0.removeAll { $0.id == id } } }
    public func deleteAll() { mutate { $0.removeAll() } }
}
