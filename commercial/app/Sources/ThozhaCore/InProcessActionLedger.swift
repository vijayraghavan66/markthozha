import Foundation

/// Cancellation semantics for actions executed in-process (the integrated WKWebView browser and
/// live voice tool calls), using the same states as `BrowserCommandBroker.CommandState` so both
/// browser paths report cancellation identically.
///
/// Lifecycle: `begin` → (`commit` at the point of no return) → `finish`.
/// - Cancel before `commit` → `cancelledBeforeExecution` (definitively not executed).
/// - Cancel after `commit` → `cancelRequested`; `finish` then yields
///   `completedAfterCancelRequest` / `interruptedDuringExecution` / `failed`.
/// - A committed action is never reported as cancelled without evidence.
public final class InProcessActionLedger: @unchecked Sendable {
    public typealias State = BrowserCommandBroker.CommandState

    public struct Record: Sendable, Equatable {
        public let id: String
        public let sideEffecting: Bool
        public var state: State
        public let startedAt: UInt64
    }

    private let lock = NSLock()
    private var records: [String: Record] = [:]
    private var order: [String] = []
    private let capacity: Int
    /// Anything begun before this instant is cancelled (barge-in cut-off).
    private var cutoff: UInt64 = 0

    public init(capacity: Int = 512) { self.capacity = capacity }

    /// Registers a new action. Returns false if the id was already seen (exactly-once).
    @discardableResult
    public func begin(_ id: String, sideEffecting: Bool) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard records[id] == nil else { return false }
        records[id] = Record(id: id, sideEffecting: sideEffecting, state: .queued, startedAt: DispatchTime.now().uptimeNanoseconds)
        order.append(id)
        while order.count > capacity {
            let old = order.removeFirst()
            if let r = records[old], !r.state.isTerminal { order.append(old); break }
            records.removeValue(forKey: old)
        }
        return true
    }

    /// Commit boundary: call immediately before the irreversible effect.
    /// Returns false (and records `cancelledBeforeExecution`) when cancellation already applies.
    public func commit(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard var r = records[id] else { return false }
        if r.state == .cancelledBeforeExecution { return false }
        if r.state == .queued && r.startedAt <= cutoff { r.state = .cancelledBeforeExecution; records[id] = r; return false }
        guard r.state == .queued else { return false }
        r.state = .dispatched; records[id] = r
        return true
    }

    /// Cancels one action and returns its resulting state.
    @discardableResult
    public func cancel(_ id: String) -> State? {
        lock.lock(); defer { lock.unlock() }
        return cancelLocked(id)
    }

    /// Barge-in: every non-terminal action is cancelled. Returns the resulting records.
    @discardableResult
    public func cancelAll() -> [Record] {
        lock.lock(); defer { lock.unlock() }
        cutoff = DispatchTime.now().uptimeNanoseconds
        var out: [Record] = []
        for id in order { if let r = records[id], !r.state.isTerminal { _ = cancelLocked(id); if let n = records[id] { out.append(n) } } }
        return out
    }

    private func cancelLocked(_ id: String) -> State? {
        guard var r = records[id] else { return nil }
        switch r.state {
        case .queued: r.state = .cancelledBeforeExecution
        case .dispatched: r.state = .cancelRequested
        default: return r.state
        }
        records[id] = r
        return r.state
    }

    public func isCancelled(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard let r = records[id] else { return false }
        return [.cancelledBeforeExecution, .cancelRequested, .interruptedDuringExecution].contains(r.state)
            || (r.state == .queued && r.startedAt <= cutoff)
    }

    /// Records the real outcome. `effectHappened` false with `interrupted` true means the
    /// executor stopped before any effect.
    @discardableResult
    public func finish(_ id: String, succeeded: Bool, interrupted: Bool = false) -> State? {
        lock.lock(); defer { lock.unlock() }
        guard var r = records[id] else { return nil }
        switch r.state {
        case .dispatched: r.state = succeeded ? .completed : (interrupted ? .interruptedDuringExecution : .failed)
        case .cancelRequested: r.state = succeeded ? .completedAfterCancelRequest : (interrupted ? .interruptedDuringExecution : .outcomeUncertain)
        case .queued: r.state = interrupted ? .cancelledBeforeExecution : (succeeded ? .completed : .failed)
        default: return r.state
        }
        records[id] = r
        return r.state
    }

    public func state(_ id: String) -> State? { lock.lock(); defer { lock.unlock() }; return records[id]?.state }

    /// Truthful user/model-facing wording for a state.
    public static func describe(_ s: State) -> (status: String, note: String) {
        switch s {
        case .cancelledBeforeExecution: ("cancelled", "Cancelled before it ran. Nothing was changed.")
        case .interruptedDuringExecution: ("interrupted", "Stopped before the action took effect.")
        case .completedAfterCancelRequest: ("completed_after_cancel", "The action had already taken effect before the cancel arrived.")
        case .cancelRequested, .outcomeUncertain: ("outcome_uncertain", "Cancel was requested after the action started; it may have taken effect. Check the page before repeating it.")
        case .completed: ("ok", "")
        case .failed: ("failed", "")
        case .queued, .dispatched: ("pending", "")
        }
    }

    /// Browser actions that only read; cancelling them can never leave an uncertain effect.
    public static let readOnlyBrowserActions: Set<String> = ["state", "inspect", "read", "find_text", "list_tabs", "page", "screenshot", "what_clicked", "summarize_tabs", "transcript", "console", "resolve"]

    public func reset() { lock.lock(); records.removeAll(); order.removeAll(); cutoff = 0; lock.unlock() }
}
