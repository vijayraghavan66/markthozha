import Foundation

/// Puts `browser_control` tool calls on the same task lifecycle (`TaskStore` / `TaskRecord`) as native
/// computer control. One durable "browser_live" record per conversation spans a run of browser calls, so
/// pause, resume, cancel, `cancel_all`, emergency stop and restart recovery all act on a real record.
///
/// Rules (no executor of its own — the caller supplies the work):
/// - paused / cancelled sessions do not dispatch anything;
/// - a side-effecting step is checkpointed *before* dispatch and updated after, so a crash leaves
///   "dispatched, outcome unknown" on disk;
/// - a step whose outcome is unknown or unverified is never repeated automatically (same fingerprint);
/// - after a restart the session becomes `interrupted` and is never resumed or replayed.
public final class BrowserToolLifecycle: @unchecked Sendable {
    public static let role = "browser_live"
    /// Read-only actions run without a checkpoint and never need dedupe.
    public static let readOnly: Set<String> = ["state", "windows", "inspect", "read_selection", "compare", "context", "resolve",
                                               "downloads", "wait_for", "look_status", "cancel_research", "cancel"]

    public struct Step: Codable, Equatable, Sendable {
        public var n: Int; public var action: String; public var fingerprint: String; public var phase: String  // dispatched|ok|unverified|failed
    }
    public struct Checkpoint: Codable, Equatable, Sendable { public var steps: [Step] }

    private let tasks: TaskStore
    private let idleLimit: TimeInterval
    private let now: @Sendable () -> Date
    private let lock = NSLock()

    public init(tasks: TaskStore, idleLimit: TimeInterval = 120, now: @escaping @Sendable () -> Date = { Date() }) {
        self.tasks = tasks; self.idleLimit = idleLimit; self.now = now
    }

    public static func fingerprint(action: String, params: [String: Any]) -> String {
        // Every parameter participates, canonicalized (sorted keys, normalized numbers/bools,
        // recursive), then hashed so typed text never lands in the checkpoint.
        let canon = canonical(params)
        var h: UInt64 = 0xcbf29ce484222325           // FNV-1a 64, deterministic across launches
        for b in (action + "|" + canon).utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return action + "#" + String(h, radix: 16) + "#" + String(canon.utf8.count)
    }

    static func canonical(_ v: Any) -> String {
        switch v {
        case let d as [String: Any]:
            return "{" + d.keys.sorted().map { "\($0):\(canonical(d[$0]!))" }.joined(separator: ",") + "}"
        case let a as [Any]:
            return "[" + a.map(canonical).joined(separator: ",") + "]"
        case let n as NSNumber:
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return n.boolValue ? "true" : "false" }
            return "n" + String(n.doubleValue)
        case let s as String:
            return "\"" + s.precomposedStringWithCanonicalMapping + "\""
        case is NSNull: return "null"
        default: return "\"" + String(describing: v) + "\""
        }
    }

    /// Marks leftover sessions after launch: never resumed, never replayed.
    public func recoverAfterRestart() {
        for t in tasks.all where t.role == Self.role && !t.state.isTerminal {
            let uncertain = Self.decode(t)?.steps.contains { $0.phase == "dispatched" } ?? false
            tasks.setState(t.id, .interrupted, result: uncertain
                ? "Interrupted while a browser step was in flight; its outcome is unknown and it was not repeated."
                : "Browser session interrupted by restart; nothing was replayed.")
        }
    }

    private static func decode(_ t: TaskRecord) -> Checkpoint? {
        t.checkpoint.flatMap { try? JSONDecoder().decode(Checkpoint.self, from: Data($0.utf8)) }
    }

    /// The live session for a conversation (created on demand; idle sessions are closed first).
    @discardableResult
    public func session(conversation: String) -> TaskRecord? {
        lock.lock(); defer { lock.unlock() }
        if let t = tasks.all.first(where: { $0.role == Self.role && $0.conversationID == conversation && !$0.state.isTerminal }) {
            if t.state == .running, now().timeIntervalSince(t.updated) > idleLimit {
                tasks.setState(t.id, .done, result: "Browser session finished (idle).")
            } else { return t }
        }
        guard let t = tasks.createDurable(objective: "Browser activity", role: Self.role, conversation: conversation) else { return nil }
        tasks.setState(t.id, .running)
        return tasks.persistenceFailure == nil ? tasks.get(t.id) : nil
    }

    private func mutate(_ id: String, _ body: (inout Checkpoint) -> Void) {
        lock.lock(); defer { lock.unlock() }
        guard let t = tasks.get(id) else { return }
        var cp = Self.decode(t) ?? Checkpoint(steps: [])
        body(&cp)
        if cp.steps.count > 20 { cp.steps.removeFirst(cp.steps.count - 20) }
        let s = (try? JSONEncoder().encode(cp)).map { String(decoding: $0, as: UTF8.self) }
        tasks.update(id) { $0.checkpoint = s }
    }

    /// Idempotent actions: repeating them cannot duplicate a consequential side effect.
    static let idempotent: Set<String> = ["navigate", "open", "search", "reload", "switch_tab", "select_tab", "focus_window", "reopen_tab"]

    /// Relative scroll/zoom are NOT idempotent (a failed call may have partly moved the page), so
    /// they retry only when they target an absolute position.
    static func canAutoRetry(action: String, params: [String: Any] = [:]) -> Bool {
        if readOnly.contains(action) || idempotent.contains(action) { return true }
        if action == "scroll" { return params["to"] != nil }
        return false
    }

    /// Stale references are never retried with the same parameters for acting calls: the model must
    /// re-read context and resolve the target again. Only pure reads may retry on staleness.
    static func shouldRetry(action: String, params: [String: Any], failure: Failure) -> Bool {
        guard failure.retryable, canAutoRetry(action: action, params: params) else { return false }
        if failure.cause == "stale_reference" { return readOnly.contains(action) }
        return true
    }

    public struct Failure: Equatable, Sendable { public var cause: String; public var retryable: Bool; public var hint: String }

    /// Maps a failed tool result to a cause and a concrete next step for the model.
    public static func classify(_ r: [String: Any]) -> Failure {
        let text = ((r["status"] as? String ?? "") + " " + (r["error"] as? String ?? "") + " " + (r["note"] as? String ?? "")).lowercased()
        func has(_ k: [String]) -> Bool { k.contains { text.contains($0) } }
        if has(["stale_target", "stale", "no longer", "not found", "missing"]) {
            return Failure(cause: "stale_reference", retryable: true,
                           hint: "The element changed. Re-read the page context, resolve the target again, then act once.")
        }
        if has(["timeout", "timed out", "network", "offline", "connection", "could not connect", "failed to load"]) {
            return Failure(cause: "network_or_timeout", retryable: true,
                           hint: "Loading failed or timed out. Check the page state; try again or use another source.")
        }
        if has(["covered", "occluded", "overlay", "dialog", "hidden", "disabled"]) {
            return Failure(cause: "blocked_target", retryable: false,
                           hint: "Something blocks the target. Handle the dialog or overlay, scroll it into view, or try another interaction method.")
        }
        if has(["private", "excluded", "consent", "denied", "approval", "refused", "sensitive"]) {
            return Failure(cause: "policy", retryable: false,
                           hint: "A safety rule applies. Do not work around it; tell the user what is blocked.")
        }
        return Failure(cause: "unknown", retryable: false,
                       hint: "Re-observe the page, then choose a different method. Do not claim success.")
    }

    static func normalise(_ status: String) -> String {
        switch status { case "ok", "verified", "done", "started", "queued": return "ok"
        case "unverified", "pending", "outcome_uncertain": return "unverified"
        case "cancelled": return "cancelled"
        default: return "failed" }
    }

    /// WebKit stop is synchronous, but it cannot prove whether a dispatched navigation
    /// committed before stopLoading took effect. Preserve uncertainty instead of returning
    /// a false `cancelled` or `ok` result.
    public static func navigationCancellationResult(currentURL: String?) -> [String: Any] {
        ["status": "outcome_uncertain", "url": String((currentURL ?? "").prefix(1000)),
         "cancellation": "dispatched_navigation", "note": "Stop arrived after navigation was dispatched; check the current page before retrying."]
    }

    /// The single production entry point for a browser tool call.
    public func execute(conversation: String, action: String, params: [String: Any],
                        body: () async -> [String: Any]) async -> [String: Any] {
        let sideEffect = !Self.readOnly.contains(action)
        let fp = Self.fingerprint(action: action, params: params)
        guard let task = session(conversation: conversation) else {
            if sideEffect { return ["status": "unavailable", "note": "Task state could not be saved, so no browser action was dispatched."] }
            return await body()
        }
        // Read the live state: a pause/cancel issued from the UI or another surface applies immediately.
        if let cur = tasks.get(task.id) {
            if cur.state == .paused {
                return ["status": "paused", "task_id": task.id, "note": "Browser work is paused. Nothing was done; resume it first."]
            }
            if cur.state.isTerminal {
                return ["status": "cancelled", "task_id": task.id, "note": "That browser task was stopped; nothing was done."]
            }
        }
        var step = 0
        if sideEffect {
            if tasks.persistenceFailure != nil {
                return ["status": "unavailable", "note": "Task state could not be saved, so no browser action was dispatched."]
            }
            var blocked = false
            mutate(task.id) { cp in
                // Idempotent navigation (open/search/back…) can never duplicate a side effect; refusing it left the
                // user stuck ("repeat of uncertain step: open", session 18 Dec).
                if !Self.idempotent.contains(action),
                   cp.steps.contains(where: { $0.fingerprint == fp && ($0.phase == "dispatched" || $0.phase == "unverified") }) { blocked = true; return }
                step = (cp.steps.last?.n ?? 0) + 1
                cp.steps.append(Step(n: step, action: action, fingerprint: fp, phase: "dispatched"))
            }
            if blocked {
                tasks.event(task.id, "refused", "repeat of uncertain step: \(action)")
                return ["status": "refused", "task_id": task.id,
                        "note": "The same step ran earlier and its outcome is not confirmed. It was not repeated; re-read the page state to see what happened."]
            }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        var r = await body()
        // Bounded recovery: one automatic retry, only for read-only or idempotent actions whose
        // failure is transient or caused by stale references. Never for side-effecting actions.
        var attempts = 1
        if Self.normalise(r["status"] as? String ?? "failed") == "failed",
           Self.shouldRetry(action: action, params: params, failure: Self.classify(r)),
           tasks.get(task.id).map({ $0.state == .running }) ?? false {
            attempts = 2
            r = await body()
        }
        if Self.normalise(r["status"] as? String ?? "failed") == "failed" {
            let c = Self.classify(r)
            r["failure_cause"] = c.cause
            r["recovery_hint"] = c.hint
        }
        if attempts > 1 { r["attempts"] = attempts }
        let norm = Self.normalise(r["status"] as? String ?? "failed")
        if sideEffect { mutate(task.id) { cp in if let i = cp.steps.lastIndex(where: { $0.n == step }) { cp.steps[i].phase = norm } } }
        // Monotonic dispatch→result latency, persisted so real sessions yield measurable p50/p95.
        let ms = (DispatchTime.now().uptimeNanoseconds &- started) / 1_000_000
        let cause = norm == "failed" ? " (\(r["failure_cause"] as? String ?? "unknown"))" : ""
        tasks.event(task.id, "browser", "\(action) \(norm)\(cause) \(ms)ms")
        r["task_id"] = task.id
        if let cur = tasks.get(task.id), cur.state.isTerminal { r["task_note"] = "The task was stopped while this step ran; the step's own status above is accurate." }
        return r
    }
}
