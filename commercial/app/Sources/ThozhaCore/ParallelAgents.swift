import Foundation
import CryptoKit

/// Global concurrency limiter shared by every background supervisor, so several objectives
/// running at once cannot exceed the machine's resource budget. The limit is re-read on every
/// acquire from the live memory/thermal recommendation (capped by `maxSlots`).
public final class AgentSlots: @unchecked Sendable {
    public static let shared = AgentSlots()
    private let lock = NSLock()
    private var inUse = 0
    private var peak = 0
    public var maxSlots: Int
    public var limitProvider: @Sendable () -> Int

    public init(maxSlots: Int = 4, limit: @escaping @Sendable () -> Int = { AgentSupervisor.recommendedConcurrency() }) {
        self.maxSlots = maxSlots; self.limitProvider = limit
    }

    private var notBefore = Date.distantPast
    /// Provider back-pressure: after a rate limit no new agent starts until the deadline,
    /// so parallel agents do not hammer a throttled provider.
    public func throttle(for seconds: TimeInterval) {
        lock.withLock { notBefore = max(notBefore, Date().addingTimeInterval(min(max(seconds, 0), 120))) }
    }
    public var throttledUntil: Date? { lock.withLock { notBefore > Date() ? notBefore : nil } }

    public var active: Int { lock.withLock { inUse } }
    /// Highest number of simultaneously held slots since creation (evidence of real parallelism).
    public var peakActive: Int { lock.withLock { peak } }
    var limit: Int { max(1, min(maxSlots, limitProvider())) }

    /// Waits for a slot. Returns false (without holding a slot) when cancelled while waiting.
    public func acquire(isCancelled: @Sendable () -> Bool = { false }) async -> Bool {
        while true {
            if Task.isCancelled || isCancelled() { return false }
            let l = limit
            let got: Bool = lock.withLock {
                guard inUse < l, notBefore <= Date() else { return false }
                inUse += 1; peak = max(peak, inUse); return true
            }
            if got { return true }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
    }
    public func release() { lock.withLock { inUse = max(0, inUse - 1) } }
}

/// In-flight agent work keyed by the parent task, so Cancel reaches running provider calls
/// immediately instead of waiting for them to return.
public final class AgentCallRegistry: @unchecked Sendable {
    public static let shared = AgentCallRegistry()
    private let lock = NSLock()
    private var calls: [String: [UUID: Task<Void, Never>]] = [:]
    public init() {}

    public func register(_ parent: String, _ task: Task<Void, Never>) -> UUID {
        let key = UUID(); lock.withLock { calls[parent, default: [:]][key] = task }; return key
    }
    public func unregister(_ parent: String, _ key: UUID) {
        lock.withLock { calls[parent]?[key] = nil; if calls[parent]?.isEmpty == true { calls[parent] = nil } }
    }
    /// Registers one call under several keys (parent objective and the individual agent).
    public func register(_ keys: [String], _ task: Task<Void, Never>) -> UUID {
        let key = UUID(); lock.withLock { for k in keys { calls[k, default: [:]][key] = task } }; return key
    }
    public func unregister(_ keys: [String], _ key: UUID) { for k in keys { unregister(k, key) } }
    public func activeCount(_ parent: String) -> Int { lock.withLock { calls[parent]?.count ?? 0 } }
    /// Cancels every in-flight call of the parent. Returns how many were signalled.
    @discardableResult
    public func cancel(_ parent: String) -> Int {
        let ts = lock.withLock { calls.removeValue(forKey: parent).map { Array($0.values) } ?? [] }
        ts.forEach { $0.cancel() }; return ts.count
    }
}

/// Dependency graph for a supervisor plan. Sub-tasks list the indexes they must wait for;
/// independent sub-tasks run in the same wave. Verification always waits for every other step.
public enum AgentPlanGraph {
    /// Normalized dependencies: unknown/forward/self references are dropped (a dependency must
    /// point to an earlier step, which also makes cycles impossible); a missing `after` keeps the
    /// legacy sequential behaviour; verification depends on all earlier steps.
    public static func dependencies(_ subs: [Supervisor.Checkpoint.Sub]) -> [[Int]] {
        subs.enumerated().map { i, s in
            if s.role == "verification" { return Array(0..<i) }
            guard let after = s.after else { return i == 0 ? [] : [i - 1] }
            return Array(Set(after.filter { $0 >= 0 && $0 < i })).sorted()
        }
    }

    /// Steps whose dependencies are all done and which are not done themselves.
    public static func ready(_ deps: [[Int]], done: Set<Int>) -> [Int] {
        deps.indices.filter { !done.contains($0) && deps[$0].allSatisfy(done.contains) }
    }

    /// Steps that cannot run because something they need was cancelled. Verification is never
    /// skipped this way: it reviews whatever was actually produced.
    public static func propagateSkips(_ deps: [[Int]], roles: [String], skipped: Set<Int>) -> Set<Int> {
        var s = skipped
        for i in deps.indices where !s.contains(i) && roles[i] != "verification" && deps[i].contains(where: s.contains) { s.insert(i) }
        return s
    }

    /// Transitive dependencies of a step (who it is allowed to read and overwrite).
    public static func ancestors(of i: Int, _ deps: [[Int]]) -> Set<Int> {
        var seen = Set<Int>(), stack = deps[i]
        while let n = stack.popLast() { if seen.insert(n).inserted { stack += deps[n] } }
        return seen
    }
}

/// Per-agent private workspaces plus a conflict-checked merge into the shared deliverable folder.
/// Every agent writes only into `<workspace>/agents/<step>-<role>`; merging into the shared root
/// never silently overwrites a file produced by an agent the writer did not depend on.
public enum AgentWorkspaces {
    public static func directory(for step: Int, role: String, in workspace: URL) -> URL {
        let safeRole = role.lowercased().filter { $0.isLetter || $0.isNumber }
        return workspace.appendingPathComponent("agents").appendingPathComponent("\(step + 1)-\(safeRole.isEmpty ? "agent" : safeRole)")
    }

    public struct MergeResult: Equatable, Sendable {
        public var merged: [String] = []        // absolute paths in the shared workspace
        public var conflicts: [String] = []     // file names kept only in the agent's private folder
        public var owners: [String: Int] = [:]  // updated file → step ownership
    }

    /// Merges the agent's files into the shared workspace.
    /// - An existing shared file may be replaced only when its owner is an ancestor of `step`
    ///   (the agent saw that result) or when the bytes are identical; otherwise it is a conflict.
    public static func merge(files: [String], step: Int, deps: [[Int]], owners: [String: Int], into workspace: URL) -> MergeResult {
        var r = MergeResult(owners: owners)
        let allowed = AgentPlanGraph.ancestors(of: step, deps).union([step])
        for path in files.sorted() {
            let src = URL(fileURLWithPath: path), name = src.lastPathComponent
            guard let data = try? Data(contentsOf: src), let text = String(data: data, encoding: .utf8) else { r.conflicts.append(name); continue }
            let dest = workspace.appendingPathComponent(name)
            if let owner = r.owners[name], !allowed.contains(owner) {
                if (try? Data(contentsOf: dest)) != data { r.conflicts.append(name); continue }
            }
            if (try? SafeWorkspaceIO.write(text, to: name, in: workspace)) != nil {
                r.merged.append(dest.path); r.owners[name] = step
            } else { r.conflicts.append(name) }
        }
        return r
    }

    public static func digest(_ path: String) -> String? {
        guard let d = try? Data(contentsOf: URL(fileURLWithPath: path)) else { return nil }
        return SHA256.hash(data: d).prefix(6).map { String(format: "%02x", $0) }.joined()
    }
}
