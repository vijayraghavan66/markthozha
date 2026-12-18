import XCTest
@testable import ThozhaCore

/// Exercises the production lifecycle that AppModel's `browser_control` handler calls, against the real TaskStore.
final class BrowserToolLifecycleTests: XCTestCase {
    private func make() throws -> (BrowserToolLifecycle, TaskStore, AppPaths) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("btl-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let paths = AppPaths(root: dir); let tasks = TaskStore(paths: paths)
        return (BrowserToolLifecycle(tasks: tasks), tasks, paths)
    }
    private final class Counter: @unchecked Sendable { var n = 0 }

    func testBrowserCallsShareOneTaskRecordWithCheckpoint() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        let r1 = await l.execute(conversation: "c1", action: "open", params: ["url": "https://a.test"]) { c.n += 1; return ["status": "ok"] }
        let r2 = await l.execute(conversation: "c1", action: "scroll", params: ["direction": "down"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r1["task_id"] as? String, r2["task_id"] as? String)
        let rec = try XCTUnwrap(tasks.get(r1["task_id"] as! String))
        XCTAssertEqual(rec.role, BrowserToolLifecycle.role); XCTAssertEqual(rec.state, .running)
        XCTAssertTrue(rec.checkpoint?.contains("\"phase\":\"ok\"") == true)
        XCTAssertEqual(c.n, 2)
    }

    func testFingerprintCanonicalizesAllParametersDeterministically() {
        let a = BrowserToolLifecycle.fingerprint(action: "interact", params: ["kind": "fill", "id": "e1", "value": "x", "opts": ["b": 1, "a": true]])
        let b = BrowserToolLifecycle.fingerprint(action: "interact", params: ["opts": ["a": true, "b": 1], "value": "x", "id": "e1", "kind": "fill"])
        XCTAssertEqual(a, b)
        // A parameter outside the old fixed list now distinguishes steps.
        XCTAssertNotEqual(a, BrowserToolLifecycle.fingerprint(action: "interact", params: ["kind": "fill", "id": "e1", "value": "y", "opts": ["b": 1, "a": true]]))
        // Long values differing only after 80 chars are distinguished; typed text is not stored.
        let long = String(repeating: "a", count: 100)
        XCTAssertNotEqual(BrowserToolLifecycle.fingerprint(action: "type", params: ["text": long + "1"]),
                          BrowserToolLifecycle.fingerprint(action: "type", params: ["text": long + "2"]))
        XCTAssertFalse(a.contains("x\""))
    }

    func testCancellingOneConversationLeavesConcurrentOneRunning() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        let idA = try XCTUnwrap(l.session(conversation: "A")?.id)
        _ = try XCTUnwrap(l.session(conversation: "B")?.id)
        tasks.setState(idA, .cancelled)
        let ra = await l.execute(conversation: "A", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "ok"] }
        let rb = await l.execute(conversation: "B", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(rb["status"] as? String, "ok")
        XCTAssertNotEqual(ra["task_id"] as? String, idA)
    }

    func testPausedSessionDispatchesNothingThenResumes() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        let id = try XCTUnwrap(l.session(conversation: "c1")?.id)
        tasks.setState(id, .paused)
        let r = await l.execute(conversation: "c1", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r["status"] as? String, "paused"); XCTAssertEqual(c.n, 0)
        tasks.setState(id, .running)
        let r2 = await l.execute(conversation: "c1", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r2["status"] as? String, "ok"); XCTAssertEqual(c.n, 1)
    }

    func testCancelledSessionDispatchesNothingAndNewSessionIsFresh() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        let id = try XCTUnwrap(l.session(conversation: "c1")?.id)
        tasks.setState(id, .cancelled)
        // A cancelled task is terminal: the next call opens a fresh session rather than reviving the old one.
        let r = await l.execute(conversation: "c1", action: "open", params: ["url": "https://b.test"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertNotEqual(r["task_id"] as? String, id); XCTAssertEqual(tasks.get(id)?.state, .cancelled)
    }

    func testUncertainStepIsNeverRepeated() async throws {
        let (l, _, _) = try make(); let c = Counter()
        let p: [String: Any] = ["kind": "click", "id": "buy"]
        _ = await l.execute(conversation: "c1", action: "interact", params: p) { c.n += 1; return ["status": "unverified"] }
        let r = await l.execute(conversation: "c1", action: "interact", params: p) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r["status"] as? String, "refused"); XCTAssertEqual(c.n, 1)
        // A different target is a different step.
        let r3 = await l.execute(conversation: "c1", action: "interact", params: ["kind": "click", "id": "other"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r3["status"] as? String, "ok")
    }

    /// Session 18 Dec: an `open` whose first result was "loading" was refused on retry, leaving the user stuck.
    func testIdempotentNavigationIsNeverRefusedAsUncertain() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        _ = await l.execute(conversation: "c1", action: "open", params: ["url": "flipkart.com"]) { c.n += 1; return ["status": "pending"] }
        let r = await l.execute(conversation: "c1", action: "open", params: ["url": "flipkart.com"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r["status"] as? String, "ok"); XCTAssertEqual(c.n, 2)
        // Latency is recorded with every step for p50/p95 analysis.
        let rec = try XCTUnwrap(tasks.get(r["task_id"] as! String))
        XCTAssertTrue(rec.events.contains { $0.detail.range(of: #"^open ok \d+ms$"#, options: .regularExpression) != nil })
    }

    func testFailureCauseIsRecordedInEvent() async throws {
        let (l, tasks, _) = try make()
        let r = await l.execute(conversation: "c1", action: "type", params: ["element": "e3", "text": "x"]) { ["status": "error", "error": "That element no longer exists."] }
        let rec = try XCTUnwrap(tasks.get(r["task_id"] as! String))
        XCTAssertTrue(rec.events.contains { $0.detail.hasPrefix("type failed (stale_reference)") })
    }

    func testFailedStepMayBeRetried() async throws {
        let (l, _, _) = try make(); let c = Counter()
        let p: [String: Any] = ["kind": "click", "id": "x"]
        _ = await l.execute(conversation: "c1", action: "interact", params: p) { c.n += 1; return ["status": "failed"] }
        let r = await l.execute(conversation: "c1", action: "interact", params: p) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r["status"] as? String, "ok"); XCTAssertEqual(c.n, 2)
    }

    func testRestartInterruptsSessionAndNeverReplays() async throws {
        let (l, tasks, paths) = try make(); let c = Counter()
        // Simulate a crash mid-step: the dispatched phase is on disk, the body never returns a result.
        let id = try XCTUnwrap(l.session(conversation: "c1")?.id)
        let cp = BrowserToolLifecycle.Checkpoint(steps: [.init(n: 1, action: "interact", fingerprint: "interact|kind=click|id=buy", phase: "dispatched")])
        tasks.update(id) { $0.checkpoint = String(decoding: try! JSONEncoder().encode(cp), as: UTF8.self) }
        let reloaded = TaskStore(paths: paths); let l2 = BrowserToolLifecycle(tasks: reloaded)
        l2.recoverAfterRestart()
        let rec = try XCTUnwrap(reloaded.get(id))
        XCTAssertEqual(rec.state, .interrupted); XCTAssertTrue(rec.result?.contains("not repeated") == true)
        let r = await l2.execute(conversation: "c1", action: "interact", params: ["kind": "click", "id": "buy"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertNotEqual(r["task_id"] as? String, id)   // fresh session, not a resume of the old one
    }

    func testReadOnlyActionsNeedNoCheckpointAndRepeat() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        for _ in 0..<3 { _ = await l.execute(conversation: "c1", action: "state", params: [:]) { c.n += 1; return ["status": "ok"] } }
        XCTAssertEqual(c.n, 3)
        let id = try XCTUnwrap(tasks.all.first { $0.role == BrowserToolLifecycle.role }?.id)
        XCTAssertNil(tasks.get(id)?.checkpoint)
    }

    func testConcurrentConversationsAreIsolated() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        let a = try XCTUnwrap(l.session(conversation: "A")?.id), b = try XCTUnwrap(l.session(conversation: "B")?.id)
        XCTAssertNotEqual(a, b)
        tasks.setState(a, .cancelled)
        let r = await l.execute(conversation: "B", action: "open", params: ["url": "https://c.test"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r["task_id"] as? String, b); XCTAssertEqual(c.n, 1)
    }

    func testPersistenceFailureBlocksSideEffects() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("btl-bad-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: dir.appendingPathComponent("tasks.json"))
        let l = BrowserToolLifecycle(tasks: TaskStore(paths: AppPaths(root: dir))); let c = Counter()
        let r = await l.execute(conversation: "c1", action: "open", params: ["url": "https://d.test"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(r["status"] as? String, "unavailable"); XCTAssertEqual(c.n, 0)
    }

    func testStaleReadOnlyFailureRetriesOnceWithCause() async throws {
        let (l, _, _) = try make(); let c = Counter()
        let r = await l.execute(conversation: "r", action: "inspect", params: [:]) { c.n += 1; return ["status": "failed", "error": "stale_target"] }
        XCTAssertEqual(c.n, 2); XCTAssertEqual(r["attempts"] as? Int, 2)
        XCTAssertEqual(r["failure_cause"] as? String, "stale_reference")
        XCTAssertNotNil(r["recovery_hint"])
    }

    func testSideEffectFailureIsNeverAutoRetried() async throws {
        let (l, _, _) = try make(); let c = Counter()
        let r = await l.execute(conversation: "r2", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "failed", "error": "timeout"] }
        XCTAssertEqual(c.n, 1); XCTAssertNil(r["attempts"])
        XCTAssertEqual(r["failure_cause"] as? String, "network_or_timeout")
    }

    func testRelativeScrollIsNotRetriedButAbsoluteScrollIs() async throws {
        let (l, _, _) = try make(); let c = Counter()
        _ = await l.execute(conversation: "s1", action: "scroll", params: ["direction": "down"]) { c.n += 1; return ["status": "failed", "error": "timeout"] }
        XCTAssertEqual(c.n, 1)
        let d = Counter()
        let r = await l.execute(conversation: "s2", action: "scroll", params: ["to": "top"]) { d.n += 1; return ["status": "failed", "error": "timeout"] }
        XCTAssertEqual(d.n, 2); XCTAssertEqual(r["attempts"] as? Int, 2)
    }

    func testStaleActingCallIsNotRetriedWithSameParameters() async throws {
        let (l, _, _) = try make(); let c = Counter()
        let r = await l.execute(conversation: "s3", action: "navigate", params: ["url": "https://a.test"]) { c.n += 1; return ["status": "failed", "error": "stale_target"] }
        XCTAssertEqual(c.n, 1); XCTAssertEqual(r["failure_cause"] as? String, "stale_reference")
    }

    func testCancelledDuringFirstAttemptStopsRetry() async throws {
        let (l, tasks, _) = try make(); let c = Counter()
        let r = await l.execute(conversation: "s4", action: "inspect", params: [:]) {
            c.n += 1
            if let t = tasks.all.first(where: { $0.state == .running }) { tasks.update(t.id) { $0.state = .cancelled } }
            return ["status": "failed", "error": "stale_target"]
        }
        XCTAssertEqual(c.n, 1); XCTAssertNil(r["attempts"])
    }

    func testPolicyFailureIsNotRetriedAndNotWorkedAround() async throws {
        let (l, _, _) = try make(); let c = Counter()
        let r = await l.execute(conversation: "r3", action: "state", params: [:]) { c.n += 1; return ["status": "failed", "error": "private tab"] }
        XCTAssertEqual(c.n, 1); XCTAssertEqual(r["failure_cause"] as? String, "policy")
    }
}
