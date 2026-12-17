import XCTest
@testable import ThozhaCore

/// Production-path tests: the same lifecycle + ledger + task store the Live handler composes.
final class ProductionPathTests: XCTestCase {
    private final class Counter: @unchecked Sendable { var n = 0 }
    private func make() throws -> (BrowserToolLifecycle, TaskStore) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pp-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let t = TaskStore(paths: AppPaths(root: dir)); return (BrowserToolLifecycle(tasks: t), t)
    }

    func testEmergencyStopCancelsBrowserAndNativeButNotFinishedOnes() async throws {
        let (l, tasks) = try make(); let c = Counter()
        let b = try XCTUnwrap(l.session(conversation: "A")?.id)
        let native = try XCTUnwrap(tasks.createDurable(objective: "native", role: "computer", conversation: "A")?.id)
        tasks.setState(native, .running)
        let done = try XCTUnwrap(tasks.createDurable(objective: "old", role: "computer", conversation: "A")?.id)
        tasks.setState(done, .done, result: "ok")
        for t in tasks.all where !t.state.isTerminal { tasks.setState(t.id, .cancelled) }   // cancel_all semantics
        XCTAssertEqual(tasks.get(b)?.state, .cancelled)
        XCTAssertEqual(tasks.get(native)?.state, .cancelled)
        XCTAssertEqual(tasks.get(done)?.state, .done)
        let r = await l.execute(conversation: "A", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(c.n, 1)                               // a new session starts fresh
        XCTAssertNotEqual(r["task_id"] as? String, b)
    }

    func testPauseResumeDoesNotReplayCompletedStep() async throws {
        let (l, tasks) = try make(); let c = Counter()
        _ = await l.execute(conversation: "A", action: "click", params: ["id": "e1"]) { c.n += 1; return ["status": "ok"] }
        let id = try XCTUnwrap(l.session(conversation: "A")?.id)
        tasks.setState(id, .paused)
        let p = await l.execute(conversation: "A", action: "click", params: ["id": "e2"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(p["status"] as? String, "paused")
        tasks.setState(id, .running)
        _ = await l.execute(conversation: "A", action: "click", params: ["id": "e2"]) { c.n += 1; return ["status": "ok"] }
        XCTAssertEqual(c.n, 2)
    }

    func testCrossSurfaceHandoffThenInterruptionDropsStalePlan() async throws {
        let (l, _) = try make(); let ledger = WorkspaceLedger()
        ledger.beginPlan(from: "search the web for lasagna then save it in TextEdit")
        let r = await l.execute(conversation: "A", action: "navigate", params: ["url": "https://a.test"]) { ["status": "ok", "title": "Lasagna"] }
        let out = ledger.finishBrowserCall(params: ["action": "navigate"], result: r)
        XCTAssertNotNil(out["handoff"])
        ledger.beginPlan(from: "actually open Safari and search for cats")   // user changes mind
        let next = ledger.finishBrowserCall(params: ["action": "navigate"], result: ["status": "ok", "title": "Cats"])
        XCTAssertFalse(String(describing: next["handoff"] as Any).contains("Lasagna"))
        ledger.cancelPlan()
        XCTAssertNil(ledger.finishBrowserCall(params: ["action": "scroll"], result: ["status": "ok"])["handoff"])
    }

    func testCancelledStepIsNotReportedVerified() async throws {
        let (l, tasks) = try make(); let ledger = WorkspaceLedger()
        let id = try XCTUnwrap(l.session(conversation: "A")?.id); tasks.setState(id, .paused)
        let r = await l.execute(conversation: "A", action: "click", params: ["id": "e1"]) { ["status": "ok"] }
        _ = ledger.finishBrowserCall(params: ["action": "click"], result: r)
        XCTAssertNotEqual(ledger.recent().last?.verified, true)
    }

    func testUnverifiedDuplicateIsRefusedNotRepeated() async throws {
        let (l, _) = try make(); let c = Counter()
        for _ in 0..<2 { _ = await l.execute(conversation: "A", action: "interact", params: ["kind": "click", "id": "buy"]) { c.n += 1; return ["status": "unverified"] } }
        XCTAssertEqual(c.n, 1)
    }
}

final class LocalRuntimePolicyTests: XCTestCase {
    func testCloudModeNeverAutoProbesLocalRuntime() {
        XCTAssertFalse(LocalRuntimePolicy.shouldAutoProbe(mode: .cloud))
        XCTAssertTrue(LocalRuntimePolicy.shouldAutoProbe(mode: .hybrid))
        XCTAssertTrue(LocalRuntimePolicy.shouldAutoProbe(mode: .offline))
    }
    func testCloudRoutingWorksWithoutLocalModel() {
        struct P: ReasoningProvider {
            var name: String { "cloud" }; var modelIdentifier: String { "m" }
            func complete(system: String, user: String, effort: String) async throws -> ModelReply { fatalError("unused") }
        }
        XCTAssertNotNil(ModeProviderPolicy.reasoning(mode: .cloud, cloud: P(), local: nil))
        XCTAssertNil(ModeProviderPolicy.reasoning(mode: .cloud, cloud: nil, local: nil), "No cloud key and no local model yields nil, not a crash")
        XCTAssertNil(ModeProviderPolicy.reasoning(mode: .offline, cloud: nil, local: nil))
    }
}

final class ExecutionProgressTests: XCTestCase {
    private func rec(_ id: String, _ role: String, _ st: TaskRecord.State, _ detail: String, at: TimeInterval) -> TaskRecord {
        TaskRecord(id: id, parentID: nil, conversationID: "c", role: role, objective: "obj \(id)", state: st, dependsOn: [],
                   created: Date(timeIntervalSince1970: 0), updated: Date(timeIntervalSince1970: at),
                   events: [.init(at: Date(), kind: "step", detail: detail)], result: nil, artifacts: [], checkpoint: nil,
                   resumable: true, tokensIn: 0, tokensOut: 0)
    }
    func testReportsOnlyRealActiveWork() {
        XCTAssertNil(ExecutionProgress.line(from: []))
        XCTAssertNil(ExecutionProgress.line(from: [rec("a", "browser_live", .done, "x", at: 1)]))
        let l = ExecutionProgress.line(from: [rec("a", "browser_live", .running, "click Buy", at: 5), rec("b", "computer", .running, "open Finder", at: 2)])
        XCTAssertEqual(l?.surface, "Browser"); XCTAssertEqual(l?.text, "click Buy"); XCTAssertEqual(l?.running, 2)
    }
    func testApprovalAndPauseAreNotShownAsWork() {
        XCTAssertEqual(ExecutionProgress.line(from: [rec("a", "computer", .awaitingApproval, "x", at: 1)])?.text, "Waiting for your approval")
        let p = ExecutionProgress.line(from: [rec("a", "computer", .paused, "x", at: 1)])
        XCTAssertEqual(p?.text, "Paused"); XCTAssertEqual(p?.running, 0); XCTAssertEqual(p?.paused, 1)
    }
}
