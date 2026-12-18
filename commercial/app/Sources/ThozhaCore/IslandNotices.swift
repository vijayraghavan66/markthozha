import Foundation

/// Contextual notification cards for the floating island, derived only from real task records.
/// Pure policy (no UI, no timers) so ordering, dedupe and idle behaviour are deterministic and tested.
public struct IslandNotice: Equatable, Sendable, Identifiable {
    public enum Kind: Int, Sendable, Comparable {
        case completed = 0, cancelled = 1, failed = 2, approval = 3
        public static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
    public var id: String          // task id + kind: one card per task outcome
    public var taskID: String
    public var kind: Kind
    public var title: String
    public var detail: String
    public var posted: Date
    public init(taskID: String, kind: Kind, title: String, detail: String, posted: Date) {
        self.id = "\(taskID)#\(kind.rawValue)"; self.taskID = taskID; self.kind = kind
        self.title = title; self.detail = detail; self.posted = posted
    }
    /// Approvals stay until answered; outcomes dismiss themselves.
    public var lifetime: TimeInterval? {
        switch kind { case .approval: nil; case .failed: 7; case .cancelled: 3.5; case .completed: 4.5 }
    }
}

public struct IslandNoticeQueue: Equatable, Sendable {
    public private(set) var pending: [IslandNotice] = []
    private var seen: Set<String> = []
    public init() {}

    /// Context that decides whether a card may interrupt right now.
    public struct Context: Equatable, Sendable {
        public var userSpeaking: Bool
        public var islandExpanded: Bool
        public var appFrontmost: Bool
        public init(userSpeaking: Bool = false, islandExpanded: Bool = false, appFrontmost: Bool = false) {
            self.userSpeaking = userSpeaking; self.islandExpanded = islandExpanded; self.appFrontmost = appFrontmost
        }
    }

    /// Posts a notice once per (task, kind). Returns false for duplicates.
    @discardableResult public mutating func post(_ n: IslandNotice) -> Bool {
        guard seen.insert(n.id).inserted else { return false }
        // A newer outcome for the same task supersedes an older card (e.g. approval → done).
        pending.removeAll { $0.taskID == n.taskID }
        pending.append(n)
        if seen.count > 512 { seen = Set(pending.map(\.id)) }
        return true
    }

    public mutating func dismiss(_ id: String) { pending.removeAll { $0.id == id } }
    public mutating func resolve(taskID: String) { pending.removeAll { $0.taskID == taskID && $0.kind == .approval } }

    /// Removes cards whose lifetime elapsed.
    public mutating func expire(now: Date) {
        pending.removeAll { n in n.lifetime.map { now.timeIntervalSince(n.posted) >= $0 } ?? false }
    }

    /// The card to show now, or nil. Intelligent idle rules:
    /// - Nothing overlays the expanded island (its own list already shows the state).
    /// - While the user is speaking only approvals may appear; outcomes wait (and may expire).
    /// - When Thozha's window is frontmost, routine completions are not shown (it's already visible there);
    ///   failures and approvals still are.
    public func current(_ c: Context) -> IslandNotice? {
        guard !c.islandExpanded else { return nil }
        let eligible = pending.filter { n in
            if c.userSpeaking && n.kind != .approval { return false }
            if c.appFrontmost && (n.kind == .completed || n.kind == .cancelled) { return false }
            return true
        }
        return eligible.max { a, b in a.kind == b.kind ? a.posted < b.posted : a.kind < b.kind }
    }

    /// Maps a task transition to a card. Only top-level tasks produce cards; child agents surface via their parent.
    public static func notice(taskID: String, parent: String?, objective: String, state: TaskRecord.State,
                              result: String?, now: Date) -> IslandNotice? {
        guard parent == nil else { return nil }
        let title = String(objective.prefix(60))
        let detail = String((result ?? "").prefix(120))
        switch state {
        case .awaitingApproval: return IslandNotice(taskID: taskID, kind: .approval, title: title, detail: detail.isEmpty ? "Needs your approval" : detail, posted: now)
        case .done: return IslandNotice(taskID: taskID, kind: .completed, title: title, detail: detail.isEmpty ? "Done · verified" : detail, posted: now)
        case .failed, .unverified, .interrupted: return IslandNotice(taskID: taskID, kind: .failed, title: title, detail: detail.isEmpty ? "Couldn't verify the result" : detail, posted: now)
        case .cancelled: return IslandNotice(taskID: taskID, kind: .cancelled, title: title, detail: "Cancelled", posted: now)
        case .queued, .running, .verifying, .paused: return nil
        }
    }
}
