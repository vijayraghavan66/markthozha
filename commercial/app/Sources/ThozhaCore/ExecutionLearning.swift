import Foundation

/// Bounded, local, privacy-safe execution learning (not model training).
///
/// Stores only: capability, app name, ordered strategy names, outcome, short failure category
/// text (already redacted), duration. Never screenshots, typed text, page content, transcripts
/// or credentials. Used to bias strategy *order* (e.g. try a pointer click before AXPress in an
/// app whose web views ignore AXPress); it can never grant permissions or change policy.
public final class ExecutionLearning: @unchecked Sendable {
    public struct Outcome: Codable, Equatable, Sendable {
        public var capability: String
        public var app: String
        public var strategies: [String]
        public var outcome: String
        public var failure: String?
        public var ms: Int
        public var at: Date = Date()
        public init(capability: String, app: String, strategies: [String], outcome: String, failure: String?, ms: Int) {
            self.capability = capability; self.app = app; self.strategies = strategies; self.outcome = outcome
            self.failure = failure.map(Redactor.redact); self.ms = ms
        }
    }

    public static let shared = ExecutionLearning(url: AppPaths.default().root.appendingPathComponent("execution-learning.json"))
    private let lock = NSLock()
    private var items: [Outcome] = []
    private var axIneffective: [String: Int] = [:]
    private let url: URL?
    public let limit = 300

    public init(url: URL?) {
        self.url = url
        if let url, let d = try? Data(contentsOf: url), let s = try? JSONDecoder().decode(Snapshot.self, from: d) {
            items = s.items; axIneffective = s.axIneffective
        }
    }

    struct Snapshot: Codable { var items: [Outcome]; var axIneffective: [String: Int] }

    public func record(_ o: Outcome) {
        lock.lock()
        items.append(o); if items.count > limit { items.removeFirst(items.count - limit) }
        let snap = Snapshot(items: items, axIneffective: axIneffective)
        lock.unlock()
        save(snap)
    }

    /// Recovery evidence: AXPress was accepted but had no effect while a pointer click worked.
    public func noteAXIneffective(app: String) {
        lock.lock(); axIneffective[app.lowercased(), default: 0] += 1
        let snap = Snapshot(items: items, axIneffective: axIneffective); lock.unlock()
        save(snap)
    }

    /// AXPress produced a confirmed effect: decay the learned preference so it doesn't stick forever.
    public func noteAXEffective(app: String) {
        lock.lock(); let k = app.lowercased(); if let v = axIneffective[k] { axIneffective[k] = max(0, v - 1) }
        let snap = Snapshot(items: items, axIneffective: axIneffective); lock.unlock()
        save(snap)
    }

    /// Strategy order for a uniquely matched control. Learned evidence changes WHICH method runs
    /// first (pointer click before AXPress in apps where AXPress repeatedly had no effect).
    /// Both are non-consequential-duplicate safe: a method that produced an effect is never followed by another.
    public func clickOrder(app: String) -> [String] {
        prefersVisual(app: app) ? ["pointer_click", "ax_press"] : ["ax_press", "pointer_click"]
    }

    public func prefersVisual(app: String) -> Bool {
        lock.lock(); defer { lock.unlock() }; return axIneffective[app.lowercased(), default: 0] >= 2
    }

    /// Short, model-safe summary for "why didn't it work?" and planner hints.
    public func summary(app: String? = nil, last n: Int = 5) -> [String] {
        lock.lock(); defer { lock.unlock() }
        return items.filter { app == nil || $0.app.caseInsensitiveCompare(app!) == .orderedSame }.suffix(n).map {
            "\($0.capability) in \($0.app): \($0.strategies.joined(separator: "→")) ⇒ \($0.outcome)\($0.failure.map { " (\($0))" } ?? "")"
        }
    }

    public var all: [Outcome] { lock.lock(); defer { lock.unlock() }; return items }

    private func save(_ s: Snapshot) {
        guard let url, let d = try? JSONEncoder().encode(s) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? d.write(to: url, options: .atomic)
    }
}
