import Foundation

/// Lifecycle-aware tracking of Gemini Live tool-call IDs.
///
/// Guarantees:
/// - An *active* call (registered, not yet finished) is never evicted, so its duplicate
///   protection and cancellation state survive for as long as the operation can still act.
/// - A barge-in (`cancelAll`) marks every active call cancelled explicitly; cancellation does
///   not depend on a timestamp map that has to be pruned.
/// - Finished calls and withdrawals of unknown calls are kept in a FIFO-bounded history, so
///   memory is bounded by `active + historyCapacity` instead of growing with session length.
///   Nothing is ever cleared wholesale.
public final class LiveToolCallTracker: @unchecked Sendable {
    private struct Settled { var cancelled: Bool }

    private let lock = NSLock()
    private var active: [String: Bool] = [:]          // id -> cancelled
    private var history: [String: Settled] = [:]
    private var order: [String] = []
    private var orderHead = 0
    private let historyCapacity: Int

    public init(historyCapacity: Int = 4096) { self.historyCapacity = max(1, historyCapacity) }

    /// Accept a new call. Returns false for any id already active, finished or withdrawn.
    @discardableResult
    public func register(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        lock.lock(); defer { lock.unlock() }
        if active[id] != nil || history[id] != nil { return false }
        active[id] = false
        return true
    }

    /// Provider withdrawal. A withdrawal that precedes its call is remembered so the call is refused.
    public func cancel(_ id: String) {
        guard !id.isEmpty else { return }
        lock.lock(); defer { lock.unlock() }
        if active[id] != nil { active[id] = true; return }
        if history[id] != nil { history[id]?.cancelled = true; return }
        remember(id, Settled(cancelled: true))
    }

    /// Barge-in: every call that is currently active is cancelled. Later calls are unaffected.
    public func cancelAll() {
        lock.lock(); defer { lock.unlock() }
        for k in active.keys { active[k] = true }
    }

    public func isCancelled(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        if let c = active[id] { return c }
        return history[id]?.cancelled ?? false
    }

    public func isKnown(_ id: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return active[id] != nil || history[id] != nil
    }

    /// The call can no longer act. Moves it to the bounded history (idempotent).
    public func finish(_ id: String) {
        lock.lock(); defer { lock.unlock() }
        guard let c = active.removeValue(forKey: id) else { return }
        remember(id, Settled(cancelled: c))
    }

    public func reset() {
        lock.lock(); defer { lock.unlock() }
        active.removeAll(); history.removeAll(); order.removeAll(); orderHead = 0
    }

    public var activeCount: Int { lock.lock(); defer { lock.unlock() }; return active.count }
    public var historyCount: Int { lock.lock(); defer { lock.unlock() }; return history.count }

    private func remember(_ id: String, _ s: Settled) {
        history[id] = s
        order.append(id)
        while history.count > historyCapacity, orderHead < order.count {
            history.removeValue(forKey: order[orderHead]); orderHead += 1
        }
        if orderHead > historyCapacity { order.removeFirst(orderHead); orderHead = 0 }
    }
}
