import Foundation

/// Spec F-TASK. Authoritative task/agent state. The UI only renders this; no
/// component may display progress that is not recorded here.
public struct TaskRecord: Codable, Equatable, Sendable, Identifiable {
    public enum State: String, Codable, Sendable {
        case queued, running, awaitingApproval, verifying, done, unverified, failed, cancelled, interrupted, paused
        public var isTerminal: Bool { [.done, .unverified, .failed, .cancelled, .interrupted].contains(self) }
    }
    public struct Event: Codable, Equatable, Sendable { public var at: Date; public var kind: String; public var detail: String }
    public var id: String
    public var parentID: String?
    public var conversationID: String
    public var role: String           // supervisor, research, development, verification, general, computer
    public var objective: String
    public var state: State
    public var dependsOn: [String]
    public var created: Date
    public var updated: Date
    public var events: [Event]
    public var result: String?
    public var artifacts: [String]
    public var checkpoint: String?    // opaque JSON for resumable steps
    public var resumable: Bool        // false => needs user review after restart
    public var tokensIn: Int
    public var tokensOut: Int
}

/// A queued task has been accepted by its executor even though work has not
/// started yet; callers must not describe that state as a failed dispatch.
public enum TaskDispatchStatus {
    public static func wasAccepted(_ status: String?) -> Bool { status == "queued" || status == "running" }
}

public final class TaskStore: @unchecked Sendable {
    private let store: JSONStore<[TaskRecord]>
    private var tasks: [TaskRecord]
    private let lock = NSLock()
    private var persistenceProblem: String?
    public var onChange: (@Sendable () -> Void)?

    public init(paths: AppPaths) {
        store = JSONStore(url: paths.file("tasks.json"))
        tasks = store.load(default: [])
        persistenceProblem = store.lastFailure
    }

    private func mutate<T>(_ body: (inout [TaskRecord]) -> T) -> T {
        lock.lock()
        let r = body(&tasks)
        if persistenceProblem == nil {
            do { try store.save(tasks) }
            catch { persistenceProblem = store.lastFailure ?? "Task changes could not be saved." }
        }
        lock.unlock()
        onChange?()
        return r
    }

    public var all: [TaskRecord] { lock.lock(); defer { lock.unlock() }; return tasks }
    /// Non-nil means the in-memory task list cannot be relied on for restart recovery.
    public var persistenceFailure: String? { lock.lock(); defer { lock.unlock() }; return persistenceProblem }

    /// Explicitly retry writes after a transient error. A failed initial read
    /// remains protected by JSONStore and cannot be overwritten this way.
    @discardableResult
    public func retryPersistence() -> Bool {
        lock.lock(); defer { lock.unlock() }
        do { try store.save(tasks); persistenceProblem = nil; return true }
        catch { persistenceProblem = store.lastFailure ?? "Task changes could not be saved."; return false }
    }
    public func get(_ id: String) -> TaskRecord? { all.first { $0.id == id } }
    public func children(of id: String) -> [TaskRecord] { all.filter { $0.parentID == id } }
    public var running: [TaskRecord] { all.filter { !$0.state.isTerminal } }

    @discardableResult
    public func create(objective: String, role: String, conversation: String, parent: String? = nil,
                       dependsOn: [String] = [], resumable: Bool = false, checkpoint: String? = nil) -> TaskRecord {
        let now = Date()
        let t = TaskRecord(id: newID("task"), parentID: parent, conversationID: conversation, role: role,
                           objective: objective, state: .queued, dependsOn: dependsOn, created: now, updated: now,
                           events: [.init(at: now, kind: "created", detail: role)], result: nil, artifacts: [],
                           checkpoint: checkpoint, resumable: resumable, tokensIn: 0, tokensOut: 0)
        mutate { $0.append(t) }
        return t
    }

    /// Creates a task only when its queued record is durably saved. Executors that
    /// can cause side effects must use this before acquiring resources or dispatching.
    @discardableResult
    public func createDurable(objective: String, role: String, conversation: String, parent: String? = nil,
                              dependsOn: [String] = [], resumable: Bool = false, checkpoint: String? = nil) -> TaskRecord? {
        let now = Date()
        let task = TaskRecord(id: newID("task"), parentID: parent, conversationID: conversation, role: role,
                              objective: objective, state: .queued, dependsOn: dependsOn, created: now, updated: now,
                              events: [.init(at: now, kind: "created", detail: role)], result: nil, artifacts: [],
                              checkpoint: checkpoint, resumable: resumable, tokensIn: 0, tokensOut: 0)
        lock.lock()
        guard persistenceProblem == nil else { lock.unlock(); return nil }
        var next = tasks
        next.append(task)
        do { try store.save(next) }
        catch {
            persistenceProblem = store.lastFailure ?? "Task changes could not be saved."
            lock.unlock(); onChange?(); return nil
        }
        tasks = next
        lock.unlock(); onChange?()
        return task
    }

    public func update(_ id: String, _ body: (inout TaskRecord) -> Void) {
        mutate { ts in
            guard let i = ts.firstIndex(where: { $0.id == id }) else { return }
            // Terminal states are final; late events cannot resurrect a task.
            let wasTerminal = ts[i].state.isTerminal
            var copy = ts[i]; body(&copy)
            if wasTerminal { copy.state = ts[i].state }
            copy.updated = Date(); ts[i] = copy
        }
    }

    public func event(_ id: String, _ kind: String, _ detail: String) {
        update(id) { $0.events.append(.init(at: Date(), kind: kind, detail: Redactor.redact(detail))) }
    }

    public func setState(_ id: String, _ s: TaskRecord.State, result: String? = nil) {
        update(id) { t in
            // Terminal results are final: a late writer must not contradict them.
            if t.state.isTerminal { t.events.append(.init(at: Date(), kind: "ignored", detail: "late \(s.rawValue) after \(t.state.rawValue)")); return }
            t.state = s; if let r = result { t.result = Redactor.redactForUser(r) }
            t.events.append(.init(at: Date(), kind: "state", detail: s.rawValue)) }
    }

    /// Claim a recoverable supervisor atomically before any new provider call.
    public func claimSupervisorResume(_ id: String) -> TaskRecord? {
        lock.lock()
        guard persistenceProblem == nil, let i = tasks.firstIndex(where: {
            $0.id == id && $0.role == "supervisor" && ($0.state == .queued || $0.state == .paused) && $0.resumable
        }) else { lock.unlock(); return nil }
        var next = tasks
        next[i].state = .running
        next[i].updated = Date()
        next[i].events.append(.init(at: next[i].updated, kind: "state", detail: "running"))
        do { try store.save(next) }
        catch {
            persistenceProblem = store.lastFailure ?? "Task changes could not be saved."
            lock.unlock(); onChange?(); return nil
        }
        let claimed = next[i]; tasks = next
        lock.unlock(); onChange?()
        return claimed
    }

    /// A queued coding task may be dispatched only once and only after its
    /// running state has been persisted. This also prevents a duplicate caller
    /// from sharing the same workspace lock under the same task ID.
    public func claimCodingStart(_ id: String) -> TaskRecord? {
        lock.lock()
        guard persistenceProblem == nil, let i = tasks.firstIndex(where: {
            $0.id == id && $0.role == "coding" && $0.state == .queued
        }) else { lock.unlock(); return nil }
        var next = tasks
        next[i].state = .running
        next[i].updated = Date()
        next[i].events.append(.init(at: next[i].updated, kind: "state", detail: "running"))
        do { try store.save(next) }
        catch {
            persistenceProblem = store.lastFailure ?? "Task changes could not be saved."
            lock.unlock(); onChange?(); return nil
        }
        let claimed = next[i]; tasks = next
        lock.unlock(); onChange?()
        return claimed
    }

    /// Atomically claims a terminal coding record as the sole source for a resume.
    /// The transition is intentionally limited to explicit recovery states; this
    /// closes the window where two UI/voice resume requests could fork two agents.
    public func claimCodingResume(_ id: String) -> TaskRecord? {
        lock.lock()
        guard persistenceProblem == nil, let i = tasks.firstIndex(where: {
            $0.id == id && $0.role == "coding" &&
                [.interrupted, .failed, .cancelled, .unverified].contains($0.state) && $0.checkpoint != nil &&
                !tasks.contains(where: { $0.parentID == id && $0.role == "coding" })
        }) else { lock.unlock(); return nil }
        var next = tasks
        next[i].state = .running
        next[i].updated = Date()
        next[i].events.append(.init(at: next[i].updated, kind: "resume-claimed", detail: "single resume owner"))
        do { try store.save(next) }
        catch {
            persistenceProblem = store.lastFailure ?? "Task changes could not be saved."
            lock.unlock(); onChange?(); return nil
        }
        let claimed = next[i]; tasks = next
        lock.unlock(); onChange?()
        return claimed
    }

    /// Claims a quota-paused computer objective only when the persisted checkpoint
    /// proves no action step ran. Replaying a partially executed objective could
    /// duplicate clicks, typing, sends, or other side effects, so those stay review-only.
    /// `approvedSteps` is the number of recorded steps the recovery policy approved after a fresh
    /// observation; the claim fails if the checkpoint changed since that decision.
    public func claimComputerResume(_ id: String, approvedSteps: Int = 0) -> TaskRecord? {
        lock.lock()
        guard persistenceProblem == nil, let i = tasks.firstIndex(where: { task in
            guard task.id == id, task.role == "computer", [.paused, .queued].contains(task.state),
                  task.resumable, let raw = task.checkpoint,
                  let data = raw.data(using: .utf8),
                  let cp = try? JSONDecoder().decode(ComputerObjectiveCheckpoint.self, from: data)
            else { return false }
            return !cp.objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && ComputerResume.recordedSteps(cp).count == approvedSteps
        }) else { lock.unlock(); return nil }
        var next = tasks
        next[i].state = .running
        next[i].updated = Date()
        next[i].events.append(.init(at: next[i].updated, kind: "resume-claimed", detail: approvedSteps == 0 ? "zero-action checkpoint" : "\(approvedSteps)-step checkpoint after fresh observation"))
        do { try store.save(next) }
        catch {
            persistenceProblem = store.lastFailure ?? "Task changes could not be saved."
            lock.unlock(); onChange?(); return nil
        }
        let claimed = next[i]; tasks = next
        lock.unlock(); onChange?()
        return claimed
    }

    /// Called at launch. Anything that was mid-flight is not silently resumed:
    /// resumable tasks go back to queued; others become `interrupted` for review.
    @discardableResult
    public func recoverAfterRestart() -> (requeued: [String], interrupted: [String]) {
        var rq: [String] = [], ir: [String] = []
        mutate { ts in
            // If a resume child finished just before a crash, reconcile its terminal
            // result onto the claimed source so recovery does not leave it running.
            let completedResumes = Dictionary(ts.compactMap { task -> (String, TaskRecord)? in
                guard task.role == "coding", let parent = task.parentID, task.state.isTerminal else { return nil }
                return (parent, task)
            }, uniquingKeysWith: { first, _ in first })
            for i in ts.indices where ts[i].role == "coding" && !ts[i].state.isTerminal {
                if let child = completedResumes[ts[i].id] {
                    ts[i].state = child.state
                    ts[i].result = "Resumed task \(child.id) ended \(child.state.rawValue): \(child.result ?? "")"
                    ts[i].events.append(.init(at: Date(), kind: "resume-reconciled", detail: child.state.rawValue))
                }
            }
            for i in ts.indices where !ts[i].state.isTerminal && ts[i].state != .paused &&
                (ts[i].state != .queued || ts[i].role == "coding") {
                if ts[i].resumable { ts[i].state = .queued; rq.append(ts[i].id) }
                else { ts[i].state = .interrupted; ir.append(ts[i].id) }
                ts[i].events.append(.init(at: Date(), kind: "restart", detail: ts[i].state.rawValue))
            }
        }
        return (rq, ir)
    }

    /// Requests a pause. Takes effect at the next safe boundary (between child
    /// tasks); a model call already in flight finishes and is checkpointed.
    public func requestPause(_ id: String) {
        lock.lock(); pauseRequestsRaw.insert(id); lock.unlock()
        event(id, "pause", "requested")
    }
    public func pauseRequested(_ id: String) -> Bool { lock.lock(); defer { lock.unlock() }; return pauseRequestsRaw.contains(id) }
    public func clearPause(_ id: String) { lock.lock(); pauseRequestsRaw.remove(id); lock.unlock() }
    private var pauseRequestsRaw = Set<String>()

    /// Island summary: derived only from real records.
    public var agentsWorking: Bool { running.contains { $0.state == .running || $0.state == .verifying } }
}

/// Real execution progress for the voice UI, derived only from task records and their recorded events.
public enum ExecutionProgress {
    public struct Line: Equatable, Sendable { public var surface: String; public var text: String; public var running: Int; public var paused: Int }

    public static func line(from tasks: [TaskRecord]) -> Line? {
        let active = tasks.filter { !$0.state.isTerminal }
        guard !active.isEmpty else { return nil }
        let working = active.filter { $0.state == .running || $0.state == .verifying || $0.state == .awaitingApproval }
        let pick = (working.isEmpty ? active : working).max { $0.updated < $1.updated }!
        let surface = pick.role == "browser_live" ? "Browser" : (pick.role == "research" ? "Research" : "Mac")
        var detail = pick.events.last(where: { !$0.detail.isEmpty })?.detail ?? pick.objective
        detail = String(detail.replacingOccurrences(of: "\n", with: " ").prefix(70))
        if pick.state == .awaitingApproval { detail = "Waiting for your approval" }
        if pick.state == .paused { detail = "Paused" }
        return Line(surface: surface, text: detail, running: working.count, paused: active.filter { $0.state == .paused }.count)
    }
}
