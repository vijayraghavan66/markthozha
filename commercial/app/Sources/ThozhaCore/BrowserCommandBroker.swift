import Foundation

/// Correlates app-owned browser actions with the connected Chrome service worker.
/// The worker can only execute these explicit commands in its active authorized tab.
///
/// Cancellation protocol (v2, see `commercial/docs/BETA3_PRODUCTION_INTELLIGENCE.md`):
/// - Cancel relays use a priority control lane: `poll()` always returns a pending
///   cancel before any queued work, and the worker polls while a command executes.
/// - At most one side-effecting command is dispatched at a time (foreground serialization).
/// - Every command has an explicit state. Cancelling a dispatched command never claims
///   the effect was prevented: it stays `cancelRequested` until the worker reports
///   the command's own completion or acknowledges the cancel, and otherwise
///   becomes `outcomeUncertain`.
public final class BrowserCommandBroker: @unchecked Sendable {
    /// Explicit per-command execution state.
    public enum CommandState: String, Sendable, Equatable {
        case queued
        case dispatched
        /// Cancel requested while the worker held the command; outcome not yet known.
        case cancelRequested
        /// Removed from the queue before the worker ever received it. Definitively not executed.
        case cancelledBeforeExecution
        /// Worker confirmed it stopped before the command's commit boundary.
        case interruptedDuringExecution
        /// Command finished successfully (possibly after cancellation was requested).
        case completed
        case completedAfterCancelRequest
        case failed
        /// Cancel was requested after dispatch and the worker never reported the outcome.
        case outcomeUncertain

        public var isTerminal: Bool { ![.queued, .dispatched, .cancelRequested].contains(self) }
    }

    public struct CommandRecord: Sendable, Equatable {
        public let commandID: String
        public let taskID: String
        public let method: String
        public var state: CommandState
        /// Methods whose effect leaves the page (navigation, clicks, typing, new tabs).
        public var sideEffecting: Bool { BrowserCommandBroker.sideEffectingMethods.contains(method) }
    }

    /// Truthful summary of a cancellation request.
    public struct CancellationReport: Sendable, Equatable {
        public let taskID: String
        public var commands: [CommandRecord]
        public var acknowledged: Bool
        /// True only when no side-effecting command could still have run.
        public var effectsPrevented: Bool {
            !commands.contains { $0.sideEffecting && [.cancelRequested, .outcomeUncertain, .completedAfterCancelRequest, .completed].contains($0.state) }
        }
        public var uncertainCommands: [CommandRecord] { commands.filter { [.cancelRequested, .outcomeUncertain].contains($0.state) } }
    }

    public static let sideEffectingMethods: Set<String> = ["act", "navigate", "openTab", "activateTab"]

    private struct Pending {
        let taskID: String
        let commandID: String
        let method: String
        let payload: [String: NativeBridgeJSON]
        let continuation: CheckedContinuation<NativeBridgeJSON, Error>?
    }
    private let lock = NSLock()
    private var queue: [Pending] = []
    private var control: [Pending] = []                 // priority lane: cancel relays only
    private var inFlight: [String: Pending] = [:]
    private var records: [String: CommandRecord] = [:]   // bounded ledger, newest last
    private var recordOrder: [String] = []
    private let maxRecords = 512
    private var acknowledgedCancels: [String: UInt64] = [:]
    private var cancelledTasks: [String: UInt64] = [:]
    private var cancelledTaskOrder: [(id: String, expires: UInt64)] = []
    private let cancelledTaskTTL: UInt64 = 60_000_000_000
    private let maxCancelledTasks = 512
    private var pausedTasks = Set<String>()
    private var lastPoll = Date.distantPast
    private var pollSequence: UInt64 = 0
    private var lastExtensionVersion: String?
    private let maxCommands = 64
    private let commandTimeout: Duration
    /// Fired (off the caller's thread) when a command or cancellation reaches a new state.
    private var _onStateChange: (@Sendable (CommandRecord) -> Void)?

    public init(commandTimeout: Duration = .seconds(30)) { self.commandTimeout = commandTimeout }

    var retainedCancelledTaskCount: Int { lock.withLock { cancelledTasks.count } }
    public func setOnStateChange(_ f: (@Sendable (CommandRecord) -> Void)?) { lock.withLock { _onStateChange = f } }

    public func perform(taskID: String, method: String, payload: [String: NativeBridgeJSON]) async throws -> NativeBridgeJSON {
        guard !taskID.isEmpty, taskID.utf8.count <= 96,
              ["observe", "act", "navigate", "openTab", "listTabs", "activateTab"].contains(method) else {
            throw BrokerError.invalid
        }
        return try await withThrowingTaskGroup(of: NativeBridgeJSON.self) { group in
            group.addTask { try await self.enqueue(taskID: taskID, method: method, payload: payload) }
            group.addTask { try await Task.sleep(for: self.commandTimeout); throw BrokerError.timeout }
            guard let result = try await group.next() else { throw BrokerError.invalid }
            group.cancelAll()
            return result
        }
    }

    private func enqueue(taskID: String, method: String, payload: [String: NativeBridgeJSON]) async throws -> NativeBridgeJSON {
        let commandID = newID("cmd")
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                lock.lock()
                guard !isCancelled(taskID, now: DispatchTime.now().uptimeNanoseconds) else {
                    lock.unlock(); continuation.resume(throwing: CancellationError()); return
                }
                guard queue.count + inFlight.count < maxCommands else {
                    lock.unlock(); continuation.resume(throwing: BrokerError.full); return
                }
                queue.append(Pending(taskID: taskID, commandID: commandID, method: method,
                                     payload: payload, continuation: continuation))
                setRecord(CommandRecord(commandID: commandID, taskID: taskID, method: method, state: .queued))
                lock.unlock()
            }
        } onCancel: { [weak self] in self?.cancel(commandID: commandID) }
    }

    /// Called by the native bridge's `poll` request. Control (cancel) messages always
    /// win; a new command is handed out only when no side-effecting command is in flight,
    /// so the worker can keep polling for cancellation while it executes.
    public func poll() -> [String: NativeBridgeJSON] {
        var changed: CommandRecord?
        let reply: [String: NativeBridgeJSON] = lock.withLock {
            lastPoll = Date()
            pollSequence &+= 1
            if !control.isEmpty {
                let item = control.removeFirst(); inFlight[item.commandID] = item
                return ["command": envelope(item), "control": .bool(true)]
            }
            let busy = inFlight.values.contains { $0.method != "cancel" && Self.sideEffectingMethods.contains($0.method) }
            guard let index = queue.firstIndex(where: { !pausedTasks.contains($0.taskID) &&
                    !(busy && Self.sideEffectingMethods.contains($0.method)) }) else {
                return busy ? ["idle": .bool(true), "busy": .bool(true)] : ["idle": .bool(true)]
            }
            let item = queue.remove(at: index); inFlight[item.commandID] = item
            changed = transition(item.commandID, to: .dispatched)
            return ["command": envelope(item)]
        }
        if let changed { notify(changed) }
        return reply
    }

    private func envelope(_ item: Pending) -> NativeBridgeJSON {
        .object(["taskId": .string(item.taskID), "commandId": .string(item.commandID),
                 "method": .string(item.method), "payload": .object(item.payload)])
    }

    /// The worker polls while executing (v2); older workers finish a single DOM command
    /// before the next poll, so keep the freshness window above the 30-second timeout.
    public var connected: Bool { isConnected(at: Date()) }
    public func isConnected(at date: Date) -> Bool { lock.lock(); defer { lock.unlock() }; return date.timeIntervalSince(lastPoll) < 35 }
    public var pollsReceived: UInt64 { lock.lock(); defer { lock.unlock() }; return pollSequence }
    public var extensionVersion: String? { lock.lock(); defer { lock.unlock() }; return lastExtensionVersion }
    public func recordExtensionVersion(_ version: String?) {
        lock.lock(); defer { lock.unlock() }
        guard let version, version.range(of: #"^\d+\.\d+\.\d+$"#, options: .regularExpression) != nil else {
            lastExtensionVersion = nil; return
        }
        lastExtensionVersion = String(version.prefix(16))
    }
    public func clearExtensionVersion() { lock.lock(); lastExtensionVersion = nil; lock.unlock() }

    /// Completes exactly one app-issued command. Unknown IDs are refused. A completion for a
    /// command whose caller was already cancelled is accepted so its real outcome is recorded.
    @discardableResult
    public func complete(taskID: String, commandID: String, result: NativeBridgeJSON?, errorCode: String? = nil) -> Bool {
        var changed: CommandRecord?
        let (accepted, item): (Bool, Pending?) = lock.withLock {
            if let item = inFlight[commandID], item.taskID == taskID {
                inFlight.removeValue(forKey: commandID)
                if item.method == "cancel" {
                    acknowledgedCancels[taskID] = DispatchTime.now().uptimeNanoseconds
                    // The worker reports which active command (if any) it stopped before commit.
                    if case .object(let o)? = result, case .string(let active)? = o["activeCommandId"],
                       case .string(let phase)? = o["phase"], records[active]?.taskID == taskID, records[active]?.state == .cancelRequested {
                        if phase == "pre_commit" { changed = transition(active, to: .interruptedDuringExecution) }
                    }
                    changed = changed ?? records[commandID]
                    return (true, nil)
                }
                let next: CommandState = errorCode == nil && result != nil ? .completed : .failed
                changed = transition(commandID, to: next)
                return (true, item)
            }
            // Late completion of a command cancelled while in flight: record the truth, resume nobody.
            if let r = records[commandID], r.taskID == taskID, [.cancelRequested, .outcomeUncertain].contains(r.state) {
                let next: CommandState = errorCode == "cancelled" ? .interruptedDuringExecution
                    : (errorCode == nil && result != nil ? .completedAfterCancelRequest : .failed)
                changed = transition(commandID, to: next)
                return (true, nil)
            }
            return (false, nil)
        }
        if let changed { notify(changed) }
        guard accepted, let item else { return accepted }
        if let errorCode { item.continuation?.resume(throwing: BrokerError.remote(String(errorCode.prefix(64)))) }
        else if let result { item.continuation?.resume(returning: result) }
        else { item.continuation?.resume(throwing: BrokerError.invalid) }
        return true
    }

    /// Cancels every queued and in-flight command for a task and relays a priority cancel
    /// to the worker. Returns a truthful report; it never claims an in-flight side effect was prevented.
    @discardableResult
    public func cancel(taskID: String) -> CancellationReport {
        var notes: [CommandRecord] = []
        let (resume, report): ([Pending], CancellationReport) = lock.withLock {
            rememberCancelled(taskID, now: DispatchTime.now().uptimeNanoseconds)
            pausedTasks.remove(taskID)
            let queued = queue.filter { $0.taskID == taskID }; queue.removeAll { $0.taskID == taskID }
            let active = inFlight.values.filter { $0.taskID == taskID && $0.method != "cancel" }
            for item in active { inFlight.removeValue(forKey: item.commandID) }
            var touched: [CommandRecord] = []
            for q in queued { if let r = transition(q.commandID, to: .cancelledBeforeExecution) { touched.append(r) } }
            for a in active { if let r = transition(a.commandID, to: .cancelRequested) { touched.append(r) } }
            notes = touched
            if !control.contains(where: { $0.taskID == taskID }) {
                control.append(Pending(taskID: taskID, commandID: newID("cmd"), method: "cancel", payload: [:], continuation: nil))
            }
            return (queued + active, CancellationReport(taskID: taskID, commands: touched, acknowledged: false))
        }
        for r in notes { notify(r) }
        for item in resume { item.continuation?.resume(throwing: CancellationError()) }
        return report
    }

    /// Current state of one command, or nil once evicted from the bounded ledger.
    public func state(commandID: String) -> CommandState? { lock.withLock { records[commandID]?.state } }

    /// Re-reads the outcome of a cancellation. Commands still `cancelRequested` after
    /// `uncertainAfter` become `outcomeUncertain` — never "cancelled".
    public func cancellationReport(taskID: String, uncertainAfter: Duration? = nil, since: ContinuousClock.Instant? = nil) -> CancellationReport {
        var notes: [CommandRecord] = []
        let report: CancellationReport = lock.withLock {
            let expired: Bool = { guard let uncertainAfter, let since else { return false }; return ContinuousClock.now - since >= uncertainAfter }()
            var cmds: [CommandRecord] = []
            for id in recordOrder { guard var r = records[id], r.taskID == taskID, r.method != "cancel" else { continue }
                if expired, r.state == .cancelRequested, let n = transition(id, to: .outcomeUncertain) { r = n; notes.append(n) }
                if [.cancelRequested, .cancelledBeforeExecution, .interruptedDuringExecution, .completedAfterCancelRequest, .outcomeUncertain].contains(r.state) { cmds.append(r) }
            }
            return CancellationReport(taskID: taskID, commands: cmds, acknowledged: acknowledgedCancels[taskID] != nil)
        }
        for n in notes { notify(n) }
        return report
    }

    /// Waits (bounded) for the worker to acknowledge cancellation or report in-flight outcomes.
    public func awaitCancellation(taskID: String, timeout: Duration = .milliseconds(1500)) async -> CancellationReport {
        let start = ContinuousClock.now
        while ContinuousClock.now - start < timeout {
            let r = cancellationReport(taskID: taskID)
            if r.uncertainCommands.isEmpty { return r }
            try? await Task.sleep(for: .milliseconds(20))
            if Task.isCancelled { break }
        }
        return cancellationReport(taskID: taskID, uncertainAfter: .zero, since: start)
    }

    public func pause(taskID: String) { lock.lock(); pausedTasks.insert(taskID); lock.unlock() }
    public func resume(taskID: String) { lock.lock(); pausedTasks.remove(taskID); lock.unlock() }

    public func cancelAll() {
        lock.lock(); let taskIDs = Set(queue.map(\.taskID) + inFlight.values.filter { $0.method != "cancel" }.map(\.taskID)); lock.unlock()
        for id in taskIDs { cancel(taskID: id) }
    }

    private func cancel(commandID: String) {
        var changed: CommandRecord?
        let item: Pending? = lock.withLock {
            let item: Pending?
            if let i = queue.firstIndex(where: { $0.commandID == commandID }) {
                item = queue.remove(at: i); changed = transition(commandID, to: .cancelledBeforeExecution)
            } else if let a = inFlight.removeValue(forKey: commandID) {
                item = a; changed = transition(commandID, to: .cancelRequested)
            } else { item = nil }
            if let item, item.method != "cancel" {
                pausedTasks.remove(item.taskID)
                if !control.contains(where: { $0.taskID == item.taskID }) {
                    control.append(Pending(taskID: item.taskID, commandID: newID("cmd"), method: "cancel", payload: [:], continuation: nil))
                }
            }
            return item
        }
        if let changed { notify(changed) }
        item?.continuation?.resume(throwing: CancellationError())
    }

    // MARK: Ledger (lock must be held)

    private func setRecord(_ r: CommandRecord) {
        if records[r.commandID] == nil { recordOrder.append(r.commandID) }
        records[r.commandID] = r
        while recordOrder.count > maxRecords {
            let old = recordOrder.removeFirst()
            // Never evict an unresolved cancellation; its truthful outcome is still pending.
            if let r = records[old], [.cancelRequested, .dispatched].contains(r.state), recordOrder.count < maxRecords * 2 {
                recordOrder.append(old); break
            }
            records.removeValue(forKey: old)
        }
    }

    private func transition(_ id: String, to s: CommandState) -> CommandRecord? {
        guard var r = records[id] else { return nil }
        // Terminal states are final, except an uncertain outcome resolved by real evidence.
        if r.state.isTerminal, !(r.state == .outcomeUncertain && [.completedAfterCancelRequest, .interruptedDuringExecution, .failed].contains(s)) { return nil }
        r.state = s; records[id] = r
        return r
    }

    private func notify(_ r: CommandRecord) { let f = lock.withLock { _onStateChange }; f?(r) }

    /// Keep cancellation tombstones long enough to reject late enqueues, while bounding
    /// retained IDs for a long-running Preview session (mirrors the extension's 512/60s cap).
    private func rememberCancelled(_ taskID: String, now: UInt64) {
        pruneCancelled(now: now)
        guard cancelledTasks[taskID] == nil else { return }
        while cancelledTasks.count >= maxCancelledTasks, !cancelledTaskOrder.isEmpty {
            let oldest = cancelledTaskOrder.removeFirst()
            if cancelledTasks[oldest.id] == oldest.expires { cancelledTasks.removeValue(forKey: oldest.id) }
        }
        let expiry = now &+ cancelledTaskTTL
        cancelledTasks[taskID] = expiry
        cancelledTaskOrder.append((taskID, expiry))
    }

    /// Must be called while `lock` is held.
    private func isCancelled(_ taskID: String, now: UInt64) -> Bool {
        pruneCancelled(now: now)
        return cancelledTasks[taskID] != nil
    }

    /// Must be called while `lock` is held. Expiry/order storage never exceeds the tombstone cap plus stale renewals.
    private func pruneCancelled(now: UInt64) {
        while let oldest = cancelledTaskOrder.first, oldest.expires <= now {
            cancelledTaskOrder.removeFirst()
            if cancelledTasks[oldest.id] == oldest.expires { cancelledTasks.removeValue(forKey: oldest.id); acknowledgedCancels.removeValue(forKey: oldest.id) }
        }
        if cancelledTaskOrder.count > maxCancelledTasks * 2 {
            cancelledTaskOrder = cancelledTaskOrder.filter { cancelledTasks[$0.id] == $0.expires }
        }
        if acknowledgedCancels.count > maxCancelledTasks { acknowledgedCancels = acknowledgedCancels.filter { cancelledTasks[$0.key] != nil } }
    }

    public enum BrokerError: Error { case invalid, full, timeout, remote(String) }
}
