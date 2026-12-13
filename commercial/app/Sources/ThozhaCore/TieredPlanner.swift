import Foundation

/// Tier 2 of the intelligence architecture: a fast structured planner for ordinary
/// desktop objectives, sharing the same ObjectiveEngine, safety policy and verification
/// as Tier 3 (the user's primary reasoning engine, e.g. Codex).
///
/// Billing rules (user requirement):
/// - OFF by default. Nothing billable happens until the user enables it.
/// - Hard per-day call cap, persisted, checked before every request.
/// - Escalation to the primary engine only when the user explicitly allowed it;
///   otherwise a fast-tier failure fails the planning call (no silent switching).
public struct FastPlannerConfig: Codable, Equatable, Sendable {
    public enum Mode: String, Codable, Sendable, CaseIterable { case off, gemini }
    public var mode: Mode = .off
    public var model: String = GeminiProvider.defaultModel
    /// Maximum fast-planner requests per calendar day (local time). 0 = none allowed.
    public var dailyCallCap: Int = 0
    /// Escalate to the primary engine when the fast tier fails or is over budget.
    public var escalateToPrimary: Bool = true
    public init() {}
}

/// Persisted daily counter for fast-planner requests.
public final class FastPlannerBudget: @unchecked Sendable {
    private struct State: Codable { var day: String; var calls: Int }
    private let store: JSONStore<State>?
    private var state: State
    private let lock = NSLock()
    private let today: @Sendable () -> String

    public init(url: URL?, today: @escaping @Sendable () -> String = { FastPlannerBudget.localDay() }) {
        self.today = today
        store = url.map { JSONStore(url: $0) }
        state = store?.load(default: State(day: today(), calls: 0)) ?? State(day: today(), calls: 0)
    }

    public static func localDay() -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.timeZone = .current
        return f.string(from: Date())
    }

    public var usedToday: Int { lock.lock(); defer { lock.unlock() }; roll(); return state.calls }

    /// Reserves one call if under `cap`. Returns false (and reserves nothing) when exhausted.
    public func reserve(cap: Int) -> Bool {
        lock.lock(); defer { lock.unlock() }
        roll()
        guard state.calls < cap else { return false }
        state.calls += 1
        try? store?.save(state)
        return true
    }

    private func roll() { let d = today(); if state.day != d { state = State(day: d, calls: 0) } }
}

public enum PlannerTier: String, Sendable { case fast, primary }

/// Routes each planning call to the fast tier when enabled and within budget.
public final class TieredPlanner: ObjectivePlanner, @unchecked Sendable {
    let fast: ObjectivePlanner?
    let primary: ObjectivePlanner
    let config: FastPlannerConfig
    let budget: FastPlannerBudget
    private let lock = NSLock()
    private var _used: [PlannerTier] = []
    private var _notes: [String] = []

    /// Tiers actually used, in call order (for task results and diagnostics).
    public var tiersUsed: [PlannerTier] { lock.lock(); defer { lock.unlock() }; return _used }
    public var notes: [String] { lock.lock(); defer { lock.unlock() }; return _notes }

    public init(fast: ObjectivePlanner?, primary: ObjectivePlanner, config: FastPlannerConfig, budget: FastPlannerBudget) {
        self.fast = fast; self.primary = primary; self.config = config; self.budget = budget
    }

    private func record(_ t: PlannerTier, _ note: String? = nil) {
        lock.lock(); _used.append(t); if let note { _notes.append(note) }; lock.unlock()
    }

    public func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        guard config.mode != .off, let fast else {
            record(.primary); return try await primary.plan(objective: objective, observation: observation, trace: trace, context: context)
        }
        guard budget.reserve(cap: config.dailyCallCap) else {
            guard config.escalateToPrimary else { throw ProviderError.budgetExceeded }
            record(.primary, "fast planner over daily budget")
            return try await primary.plan(objective: objective, observation: observation, trace: trace, context: context)
        }
        do {
            let p = try await fast.plan(objective: objective, observation: observation, trace: trace, context: context)
            record(.fast); return p
        } catch {
            guard config.escalateToPrimary else { record(.fast, "fast planner failed: \(error)"); throw error }
            record(.primary, "fast planner failed (\(error)); escalated")
            return try await primary.plan(objective: objective, observation: observation, trace: trace, context: context)
        }
    }
}
