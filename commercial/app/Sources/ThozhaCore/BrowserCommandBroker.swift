import Foundation

/// Correlates app-owned browser actions with the connected Chrome service worker.
/// The worker can only execute these explicit commands in its active authorized tab.
public final class BrowserCommandBroker: @unchecked Sendable {
    private struct Pending {
        let taskID: String
        let commandID: String
        let method: String
        let payload: [String: NativeBridgeJSON]
        let continuation: CheckedContinuation<NativeBridgeJSON, Error>?
    }
    private let lock = NSLock()
    private var queue: [Pending] = []
    private var inFlight: [String: Pending] = [:]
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

    public init(commandTimeout: Duration = .seconds(30)) { self.commandTimeout = commandTimeout }

    var retainedCancelledTaskCount: Int { lock.withLock { cancelledTasks.count } }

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
                lock.unlock()
            }
        } onCancel: { [weak self] in self?.cancel(commandID: commandID) }
    }

    /// Called by the native bridge's `poll` request.
    public func poll() -> [String: NativeBridgeJSON] {
        lock.lock(); defer { lock.unlock() }
        lastPoll = Date()
        pollSequence &+= 1
        guard let index = queue.firstIndex(where: { !pausedTasks.contains($0.taskID) }) else { return ["idle": .bool(true)] }
        let item = queue.remove(at: index); inFlight[item.commandID] = item
        return ["command": .object([
            "taskId": .string(item.taskID), "commandId": .string(item.commandID),
            "method": .string(item.method), "payload": .object(item.payload)
        ])]
    }

    /// The worker finishes a single DOM command before its next poll; keep the
    /// freshness window slightly above that command's 30-second timeout.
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

    /// Completes exactly one app-issued command. Unknown or late IDs are refused.
    @discardableResult
    public func complete(taskID: String, commandID: String, result: NativeBridgeJSON?, errorCode: String? = nil) -> Bool {
        lock.lock()
        guard let item = inFlight[commandID], item.taskID == taskID else { lock.unlock(); return false }
        inFlight.removeValue(forKey: commandID)
        lock.unlock()
        if item.method == "cancel" { return true }
        if let errorCode { item.continuation?.resume(throwing: BrokerError.remote(String(errorCode.prefix(64)))) }
        else if let result { item.continuation?.resume(returning: result) }
        else { item.continuation?.resume(throwing: BrokerError.invalid) }
        return true
    }

    public func cancel(taskID: String) {
        lock.lock()
        rememberCancelled(taskID, now: DispatchTime.now().uptimeNanoseconds)
        pausedTasks.remove(taskID)
        let queued = queue.filter { $0.taskID == taskID }; queue.removeAll { $0.taskID == taskID }
        let active = inFlight.values.filter { $0.taskID == taskID }
        for item in active { inFlight.removeValue(forKey: item.commandID) }
        lock.unlock()
        for item in queued + active { item.continuation?.resume(throwing: CancellationError()) }
        // Relay cancellation to the worker so an in-flight content action can
        // stop before the next side effect. Terminal task ownership stays app-side.
        lock.lock()
        if queue.count + inFlight.count < maxCommands {
            queue.append(Pending(taskID: taskID, commandID: newID("cmd"), method: "cancel", payload: [:], continuation: nil))
        }
        lock.unlock()
    }

    public func pause(taskID: String) { lock.lock(); pausedTasks.insert(taskID); lock.unlock() }
    public func resume(taskID: String) { lock.lock(); pausedTasks.remove(taskID); lock.unlock() }

    public func cancelAll() {
        lock.lock(); let taskIDs = Set(queue.map(\.taskID) + inFlight.values.map(\.taskID)); lock.unlock()
        for id in taskIDs { cancel(taskID: id) }
    }

    private func cancel(commandID: String) {
        lock.lock()
        let queuedIndex = queue.firstIndex { $0.commandID == commandID }
        let item: Pending?
        if let queuedIndex { item = queue.remove(at: queuedIndex) }
        else { item = inFlight.removeValue(forKey: commandID) }
        if let item, item.method != "cancel" {
            pausedTasks.remove(item.taskID)
            if queue.count + inFlight.count < maxCommands {
                queue.append(Pending(taskID: item.taskID, commandID: newID("cmd"), method: "cancel", payload: [:], continuation: nil))
            }
        }
        lock.unlock()
        item?.continuation?.resume(throwing: CancellationError())
    }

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
            if cancelledTasks[oldest.id] == oldest.expires { cancelledTasks.removeValue(forKey: oldest.id) }
        }
        if cancelledTaskOrder.count > maxCancelledTasks * 2 {
            cancelledTaskOrder = cancelledTaskOrder.filter { cancelledTasks[$0.id] == $0.expires }
        }
    }

    public enum BrokerError: Error { case invalid, full, timeout, remote(String) }
}
