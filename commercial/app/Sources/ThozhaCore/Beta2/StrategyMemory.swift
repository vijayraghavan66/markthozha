import Foundation

/// Persistent memory of execution strategies, failures and user corrections.
/// User-inspectable and deletable; stores no field values, screenshots or credentials.
public final class StrategyMemory: @unchecked Sendable {
    public struct Entry: Codable, Equatable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable { case success, failure, correction }
        public var id: String
        public var kind: Kind
        public var objectiveKey: String
        public var summary: String
        public var at: Date
    }
    struct Stats: Codable { var ok = 0; var fail = 0 }
    struct Disk: Codable { var entries: [Entry] = []; var engines: [String: Stats] = [:]; var retentionDays: Int = 90 }

    private let store: JSONStore<Disk>?
    private var disk: Disk
    private let lock = NSLock()

    public init(paths: AppPaths?) {
        store = paths.map { JSONStore(url: $0.file("strategies.json")) }
        disk = store?.load(default: Disk()) ?? Disk()
        prune()
    }

    static func key(_ objective: String) -> String {
        let stop: Set<String> = ["the", "a", "an", "to", "and", "in", "on", "of", "for", "my", "please", "then"]
        return objective.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
            .filter { $0.count > 2 && !stop.contains($0) }.prefix(6).joined(separator: " ")
    }

    private func mutate(_ body: (inout Disk) -> Void) {
        lock.lock(); body(&disk); let snapshot = disk; lock.unlock()
        try? store?.save(snapshot)
    }

    public var entries: [Entry] { lock.lock(); defer { lock.unlock() }; return disk.entries }
    public var retentionDays: Int { lock.lock(); defer { lock.unlock() }; return disk.retentionDays }
    public func setRetention(days: Int) { mutate { $0.retentionDays = max(1, min(days, 3650)) }; prune() }
    public func delete(_ id: String) { mutate { $0.entries.removeAll { $0.id == id } } }
    public func deleteAll() { mutate { $0 = Disk(retentionDays: $0.retentionDays) } }

    func prune(now: Date = Date()) {
        mutate { d in
            let cutoff = now.addingTimeInterval(-Double(d.retentionDays) * 86_400)
            d.entries.removeAll { $0.at < cutoff }
            if d.entries.count > 500 { d.entries.removeFirst(d.entries.count - 500) }
        }
    }

    private func add(_ kind: Entry.Kind, _ objective: String, _ summary: String) {
        let clean = SensitiveContentFilter.scrub(String(summary.prefix(400)))
        mutate { $0.entries.append(.init(id: newID("str"), kind: kind, objectiveKey: Self.key(objective), summary: clean, at: Date())) }
    }

    public func recordSuccess(objective: String, steps: [PlannedStep]) {
        // Only the step shape is remembered, never typed text.
        add(.success, objective, steps.map { "\($0.intent) “\($0.target)”\($0.app.map { " in \($0)" } ?? "")" }.joined(separator: " → "))
    }
    public func recordFailure(objective: String, step: PlannedStep, detail: String) {
        add(.failure, objective, "\(step.intent) “\(step.target)” failed: \(detail)")
    }
    public func recordCorrection(objective: String, correction: String) { add(.correction, objective, correction) }

    public func recordEngine(_ kind: StepIntent.Kind, engine: ExecutionEngine, ok: Bool) {
        mutate { d in
            var s = d.engines["\(kind.rawValue)|\(engine.rawValue)"] ?? Stats()
            if ok { s.ok += 1 } else { s.fail += 1 }
            d.engines["\(kind.rawValue)|\(engine.rawValue)"] = s
        }
    }

    public func trackRecord(_ kind: StepIntent.Kind) -> [ExecutionEngine: EngineTrackRecord] {
        lock.lock(); defer { lock.unlock() }
        var out: [ExecutionEngine: EngineTrackRecord] = [:]
        for e in ExecutionEngine.allCases { if let s = disk.engines["\(kind.rawValue)|\(e.rawValue)"] { out[e] = .init(successes: s.ok, failures: s.fail) } }
        return out
    }

    /// Hints for the planner. Returned text is untrusted and must be fenced by the caller.
    public func hints(for objective: String, limit: Int = 4) -> String {
        let k = Set(Self.key(objective).split(separator: " "))
        guard !k.isEmpty else { return "" }
        let threshold = max(1, k.count / 2)
        var scored: [(entry: Entry, score: Int)] = []
        for e in entries {
            let score = k.intersection(Set(e.objectiveKey.split(separator: " "))).count
            if score >= threshold { scored.append((e, score)) }
        }
        scored.sort { a, b in a.score == b.score ? a.entry.at > b.entry.at : a.score > b.score }
        return scored.prefix(limit).map { "[\($0.entry.kind.rawValue)] \($0.entry.summary)" }.joined(separator: "\n")
    }
}
