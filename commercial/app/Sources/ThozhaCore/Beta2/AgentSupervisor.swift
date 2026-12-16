import Foundation

/// Foreground pointer/keyboard ownership for Beta 2 engines. Delegates to the existing
/// Beta 1 `DesktopInputLock`, so Beta 1 executors and Beta 2 agents share ONE FIFO lock.
/// The user always wins: takeover revokes the current holder.
public final class InputLease: @unchecked Sendable {
    public static let shared = InputLease()
    let lock: DesktopInputLock
    public init(lock: DesktopInputLock = .shared) { self.lock = lock }
    public var currentHolder: String? { lock.current }
    public func tryAcquire(_ owner: String) -> Bool { lock.acquire(owner) == nil }
    public func acquire(_ owner: String, timeout: TimeInterval) async -> Bool {
        await lock.waitAndAcquire(owner, timeout: timeout, isCancelled: { EmergencyStop.shared.isEngaged })
    }
    public func release(_ owner: String) { lock.release(owner) }
    /// User takeover: revoke from whoever holds it.
    public func revokeForUser() { if let h = lock.current { lock.release(h) } }
}

/// Resource-aware scheduler for background agents with parent/child relationships,
/// cancellation propagation and durable checkpoints in the existing `TaskStore`.
public final class AgentSupervisor: @unchecked Sendable {
    public typealias Work = @Sendable (_ taskID: String, _ checkpoint: String?, _ isCancelled: @escaping @Sendable () -> Bool) async -> (TaskRecord.State, String)

    private let store: TaskStore
    private let lock = NSLock()
    private var handles: [String: Task<Void, Never>] = [:]
    private var cancelled: Set<String> = []
    public var maxConcurrent: Int
    public var onProgress: (@Sendable (String, String) -> Void)?

    public init(store: TaskStore, maxConcurrent: Int = AgentSupervisor.recommendedConcurrency()) {
        self.store = store; self.maxConcurrent = maxConcurrent
    }

    /// Two workers on 16 GB machines, more with more memory, one under memory pressure.
    public static func recommendedConcurrency(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                                              thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> Int {
        if thermal == .serious || thermal == .critical { return 1 }
        let gb = Double(physicalMemory) / 1_073_741_824
        return gb >= 32 ? 4 : gb >= 16 ? 2 : 1
    }

    public var activeCount: Int { lock.lock(); defer { lock.unlock() }; return handles.count }

    @discardableResult
    public func spawn(objective: String, role: String, conversation: String, parent: String? = nil, work: @escaping Work) -> String {
        let rec = store.create(objective: objective, role: role, conversation: conversation, parent: parent)
        schedule(rec.id, work: work)
        return rec.id
    }

    /// Resume a task from its persisted checkpoint (e.g. after restart).
    public func resume(_ id: String, work: @escaping Work) { schedule(id, work: work) }

    private func schedule(_ id: String, work: @escaping Work) {
        let t = Task { [weak self] in
            guard let self else { return }
            while self.activeRunningCount() >= self.maxConcurrent && !self.isCancelled(id) {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if self.isCancelled(id) { self.finish(id, .cancelled, "Cancelled before start."); return }
            self.markRunning(id)
            let checkpoint = self.store.get(id)?.checkpoint
            let (state, result) = await work(id, checkpoint) { [weak self] in self?.isCancelled(id) ?? true }
            self.finish(id, self.isCancelled(id) ? .cancelled : state, result)
        }
        lock.lock(); handles[id] = t; lock.unlock()
    }

    private var running: Set<String> = []
    private func activeRunningCount() -> Int { lock.lock(); defer { lock.unlock() }; return running.count }
    private func markRunning(_ id: String) {
        lock.lock(); running.insert(id); lock.unlock()
        store.setState(id, .running); onProgress?(id, "started")
    }
    private func finish(_ id: String, _ state: TaskRecord.State, _ result: String) {
        lock.lock(); running.remove(id); handles[id] = nil; lock.unlock()
        store.setState(id, state, result: result)
        onProgress?(id, state.rawValue)
    }

    public func isCancelled(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return cancelled.contains(id) }

    public func checkpoint(_ id: String, _ json: String, progress: String) {
        store.update(id) { $0.checkpoint = json; $0.resumable = true }
        store.event(id, "progress", progress)
        onProgress?(id, progress)
    }

    /// Cancels a task and every descendant.
    public func cancel(_ id: String) {
        var stack = [id]
        while let next = stack.popLast() {
            lock.lock(); cancelled.insert(next); let h = handles[next]; lock.unlock()
            h?.cancel()
            InputLease.shared.release(next)
            stack += store.children(of: next).map(\.id)
        }
    }

    public func cancelAll() { for t in store.running { cancel(t.id) } }
}
