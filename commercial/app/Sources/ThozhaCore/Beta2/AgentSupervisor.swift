import Foundation
#if canImport(Darwin)
import Darwin
#endif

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
    public var taskStore: TaskStore { store }
    private let lock = NSLock()
    private var handles: [String: Task<Void, Never>] = [:]
    private var cancelled: Set<String> = []
    private var pendingResumes: [String: Work] = [:]
    private var finishing: Set<String> = []
    public var maxConcurrent: Int
    public var onProgress: (@Sendable (String, String) -> Void)?

    public init(store: TaskStore, maxConcurrent: Int = AgentSupervisor.recommendedConcurrency()) {
        self.store = store; self.maxConcurrent = maxConcurrent
    }

    /// Decided by the shared core: three workers on a cool 16 GB machine with free memory,
    /// fewer under memory or thermal pressure. Re-evaluated whenever a slot is requested.
    public static func recommendedConcurrency(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                                              thermal: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState,
                                              freeGB: Double = AgentSupervisor.freeMemoryGB()) -> Int {
        let t = thermal == .serious || thermal == .critical ? 2 : thermal == .fair ? 1 : 0
        return SharedCore.recommendedConcurrency(physicalGB: Double(physicalMemory) / 1_073_741_824, freeGB: freeGB, thermal: t)
    }

    public static func freeMemoryGB() -> Double {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        guard r == KERN_SUCCESS else { return 4 }
        return (Double(stats.free_count) + Double(stats.inactive_count) + Double(stats.purgeable_count)) * Double(vm_kernel_page_size) / 1_073_741_824
    }
    /// Adaptive cap: the configured maximum, lowered live by memory/thermal pressure.
    var effectiveLimit: Int { min(maxConcurrent, Self.recommendedConcurrency()) }

    public var activeCount: Int { lock.lock(); defer { lock.unlock() }; return handles.count }

    @discardableResult
    public func spawn(objective: String, role: String, conversation: String, parent: String? = nil, work: @escaping Work) -> String {
        let rec = store.create(objective: objective, role: role, conversation: conversation, parent: parent)
        schedule(rec.id, work: work)
        return rec.id
    }

    /// Resume a task from its persisted checkpoint (e.g. after restart).
    public func resume(_ id: String, work: @escaping Work) { schedule(id, work: work) }

    /// Queue an explicit approval/clarification resume if the current worker is
    /// still unwinding after returning `.paused`. Ordinary repeated Resume clicks
    /// continue to be ignored while a handle is active.
    public func resumeAfterCurrentRun(_ id: String, work: @escaping Work) {
        lock.lock()
        if handles[id] != nil || finishing.contains(id) {
            pendingResumes[id] = work
            lock.unlock()
            return
        }
        lock.unlock()
        schedule(id, work: work)
    }

    private func schedule(_ id: String, work: @escaping Work) {
        lock.lock()
        guard handles[id] == nil, !finishing.contains(id) else { lock.unlock(); return }
        // Never re-run a finished or cancelled task (prevents duplicate execution of completed consequential steps).
        if let st = store.get(id)?.state, st == .cancelled || st == .done { lock.unlock(); return }
        let t = Task { [weak self] in
            guard let self else { return }
            while self.activeRunningCount() >= max(1, self.effectiveLimit) && !self.isCancelled(id) {
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
            if self.isCancelled(id) { self.finish(id, .cancelled, "Cancelled before start."); return }
            self.markRunning(id)
            let checkpoint = self.store.get(id)?.checkpoint
            let (state, result) = await work(id, checkpoint) { [weak self] in self?.isCancelled(id) ?? true }
            self.finish(id, self.isCancelled(id) ? .cancelled : state, result)
        }
        handles[id] = t
        lock.unlock()
    }

    private var running: Set<String> = []
    private func activeRunningCount() -> Int { lock.lock(); defer { lock.unlock() }; return running.count }
    private func markRunning(_ id: String) {
        lock.lock(); running.insert(id); lock.unlock()
        store.setState(id, .running); onProgress?(id, "started")
    }
    private func finish(_ id: String, _ state: TaskRecord.State, _ result: String) {
        lock.lock()
        running.remove(id); handles[id] = nil; cancelled.remove(id); finishing.insert(id)
        lock.unlock()
        store.setState(id, state, result: result)
        lock.lock()
        finishing.remove(id)
        let resume = state == .paused ? pendingResumes.removeValue(forKey: id) : nil
        pendingResumes.removeValue(forKey: id); cancelled.remove(id)
        lock.unlock()
        onProgress?(id, state.rawValue)
        if let resume, store.get(id)?.state == .paused, !isCancelled(id) { schedule(id, work: resume) }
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
            let record = store.get(next)
            lock.lock()
            let h = handles[next]
            let waitingToStart = record?.state == .queued || record?.state == .paused
            guard h != nil || finishing.contains(next) || waitingToStart else { lock.unlock(); continue }
            pendingResumes.removeValue(forKey: next)
            // A paused/queued task with no live worker would never reach finish(): cancel it directly so it can't stay
            // "paused" forever or leak a cancelled marker (and so a later resume can't re-run it).
            let orphan = h == nil && !finishing.contains(next)
            if !orphan { cancelled.insert(next) }
            lock.unlock()
            if orphan { store.setState(next, .cancelled, result: "Cancelled."); store.update(next) { $0.resumable = false; $0.checkpoint = nil }; onProgress?(next, TaskRecord.State.cancelled.rawValue) }
            h?.cancel()
            InputLease.shared.release(next)
            stack += store.children(of: next).map(\.id)
        }
    }

    public func cancelAll() { for t in store.running { cancel(t.id) } }
}
