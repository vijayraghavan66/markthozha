import XCTest
@testable import ThozhaCore

final class C4Tests: XCTestCase {
    func tmp() -> AppPaths { AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thz-c4-\(UUID().uuidString)")) }

    // MARK: reliability
    func testRetryAfterHonouredAndCapped() {
        XCTAssertEqual(ProviderHealth.retryDelay(attempt: 0, retryAfter: "3"), 3)
        XCTAssertEqual(ProviderHealth.retryDelay(attempt: 0, retryAfter: "999"), 60)
        XCTAssertEqual(ProviderHealth.retryDelay(attempt: 2, retryAfter: nil, jitter: 0), 3.2, accuracy: 0.001)
        XCTAssertEqual(ProviderHealth.retryDelay(attempt: 10, retryAfter: nil, jitter: 0), 20)
    }

    func testCircuitOpensAfterConsecutiveFailuresAndClosesOnSuccess() {
        let h = ProviderHealth(); h.failureThreshold = 3; h.cooldown = 30
        let now = Date()
        for _ in 0..<2 { h.record("G", status: 429, latencyMs: 1, retry: false, now: now) }
        XCTAssertNil(h.blockedUntil("G", now: now))
        h.record("G", status: 503, latencyMs: 1, retry: true, now: now)
        XCTAssertNotNil(h.blockedUntil("G", now: now))
        XCTAssertNil(h.blockedUntil("G", now: now.addingTimeInterval(31)))
        h.record("G", status: 200, latencyMs: 1, retry: false, now: now.addingTimeInterval(31))
        let s = h.snapshot("G"); XCTAssertEqual(s.rateLimited, 2); XCTAssertEqual(s.serverErrors, 1); XCTAssertEqual(s.successes, 1); XCTAssertEqual(s.retries, 1)
    }

    // MARK: skill reuse without provider calls
    func testParameterisedSkillMatchesLocally() throws {
        let s = SkillStore(paths: tmp())
        let k = s.propose(name: "write a note", from: [DemoEvent(app: "TextEdit", action: "menu", target: "File > New"),
                                                       DemoEvent(app: "TextEdit", action: "type", target: "text area", typed: "x")])
        XCTAssertNil(s.matchWithArgs("write a note: hello"), "proposed skills must not run")
        s.approve(k.id)
        let m = try XCTUnwrap(s.matchWithArgs("please write a note saying \"buy milk\""))
        XCTAssertEqual(m.args, ["text1": "buy milk"])
        XCTAssertEqual(try s.instantiate(m.skill, m.args).last?.text, "buy milk")
        XCTAssertNil(s.matchWithArgs("rewrite a notebook"), "whole-phrase match only")
        XCTAssertNil(s.matchWithArgs("write a note"), "missing argument falls through to routing")
    }

    func testAmbiguousSkillsFallThrough() {
        let s = SkillStore(paths: tmp())
        for n in ["open log", "open dir"] { let k = s.propose(name: n, from: [DemoEvent(app: "Finder", action: "menu", target: "File > New")]); s.approve(k.id) }
        XCTAssertNotNil(s.matchWithArgs("open log"))
        let k = s.propose(name: "open log", from: [DemoEvent(app: "Finder", action: "menu", target: "File > New")]); s.approve(k.id)
        XCTAssertNil(s.matchWithArgs("open log"), "two equally specific skills: don't guess")
    }

    func testSkillRevocationAndExplicitInvocation() throws {
        let s = SkillStore(paths: tmp())
        let k = s.propose(name: "open log", from: [DemoEvent(app: "Finder", action: "menu", target: "File > New")])
        s.approve(k.id)
        let snapshot = try XCTUnwrap(s.match("open log"))
        XCTAssertNil(s.match("don't open log"))
        XCTAssertNil(s.match("open log and delete it"))
        s.disable(k.id)
        XCTAssertThrowsError(try s.instantiate(snapshot, [:]))
        s.approve(k.id)
        let active = try XCTUnwrap(s.match("open log"))
        s.edit(k.id, steps: [PlanStep(action: "menu", target: "File > Open")])
        XCTAssertThrowsError(try s.instantiate(active, [:]))
    }

    func testCannotApproveMixedAppOrInvalidSkills() {
        let s = SkillStore(paths: tmp())
        let mixed = s.propose(name: "mixed", from: [DemoEvent(app: "Finder", action: "menu", target: "File > New"), DemoEvent(app: "TextEdit", action: "press", target: "Save")])
        s.approve(mixed.id)
        XCTAssertEqual(s.all.first { $0.id == mixed.id }?.status, .proposed)
        let invalid = s.propose(name: "invalid", from: [DemoEvent(app: "Finder", action: "menu", target: "")])
        s.approve(invalid.id)
        XCTAssertEqual(s.all.first { $0.id == invalid.id }?.status, .proposed)
    }

    func testVerifiedTraceBecomesProposedSkillWithExpectations() throws {
        let s = SkillStore(paths: tmp())
        let tr = [TraceEntry(step: PlanStep(action: "menu", target: "File > New", expect: "window:untitled 2"), outcome: .verified, ms: 5, note: ""),
                  TraceEntry(step: PlanStep(action: "press", target: "Bold"), outcome: .failed, ms: 1, note: ""),
                  TraceEntry(step: PlanStep(action: "type", target: "text area", text: "hi"), outcome: .executed, ms: 2, note: "")]
        let k = try XCTUnwrap(s.proposeFromTrace(name: "new doc", app: "TextEdit", trace: tr))
        XCTAssertEqual(k.status, .proposed)
        XCTAssertEqual(k.steps.map(\.action), ["menu", "type"])
        XCTAssertEqual(k.steps.first?.expect, "window:untitled 2")
        XCTAssertEqual(k.steps.last?.text, "{text1}", "typed content is a parameter, never stored")
    }

    // MARK: autopilot pause/resume
    struct CountingProvider: ReasoningProvider {
        let name = "fake"; let counter: Counter
        final class Counter: @unchecked Sendable { var n = 0; let l = NSLock(); func inc() -> Int { l.lock(); defer { l.unlock() }; n += 1; return n } }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            _ = counter.inc()
            if system.contains("Split the objective") {
                return ModelReply(text: #"{"subtasks":[{"role":"research","objective":"a"},{"role":"development","objective":"b"},{"role":"verification","objective":"c"}]}"#, tokensIn: 1, tokensOut: 1)
            }
            return ModelReply(text: system.contains("verification") ? "ok\nVERDICT: PASS" : "result", tokensIn: 1, tokensOut: 1)
        }
    }

    func testPauseAtBoundaryThenResumeWithoutRepeatingChildren() async {
        let p = tmp(); let tasks = TaskStore(paths: p); let c = CountingProvider.Counter()
        let sup = Supervisor(tasks: tasks, provider: CountingProvider(counter: c), memory: MemoryStore(paths: p))
        let parent = tasks.create(objective: "x", role: "supervisor", conversation: "c1", resumable: true)
        tasks.requestPause(parent.id)                    // pause before the first child
        // Drive by resume() from queued, which honours the pause at the first boundary.
        await sup.resume(parent.id)
        XCTAssertEqual(tasks.get(parent.id)?.state, .paused)
        XCTAssertEqual(tasks.children(of: parent.id).count, 0)
        // Paused tasks survive a restart untouched (not marked interrupted).
        let after = TaskStore(paths: p).recoverAfterRestart()
        XCTAssertFalse(after.interrupted.contains(parent.id))
        let tasks2 = TaskStore(paths: p)
        await Supervisor(tasks: tasks2, provider: CountingProvider(counter: c), memory: MemoryStore(paths: p)).resume(parent.id)
        XCTAssertEqual(tasks2.get(parent.id)?.state, .unverified)
        XCTAssertEqual(tasks2.children(of: parent.id).map(\.role), ["research", "development", "verification"])
        XCTAssertEqual(tasks2.children(of: parent.id).filter { $0.conversationID == "c1" }.count, 3)
    }

    // MARK: routines
    struct FakeSensors: RoutineSensors {
        var disk: Double; var crashes = 0
        func freeDiskGB() -> Double? { disk }
        func crashReports(since: Date, appName: String) -> Int { crashes }
    }

    func testRoutinesNotifyRateLimitAndRespectQuietHoursAndPause() {
        let p = tmp(); let r = RoutineStore(paths: p)
        r.add(.lowDisk, name: "disk", threshold: 10, minInterval: 3600)
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let noon = cal.date(from: DateComponents(year: 2026, month: 1, day: 5, hour: 12))!
        XCTAssertEqual(r.evaluate(now: noon, tasks: [], sensors: FakeSensors(disk: 4), calendar: cal).count, 1)
        XCTAssertEqual(r.evaluate(now: noon.addingTimeInterval(60), tasks: [], sensors: FakeSensors(disk: 4), calendar: cal).count, 0, "rate limited")
        XCTAssertEqual(r.evaluate(now: noon.addingTimeInterval(7200), tasks: [], sensors: FakeSensors(disk: 40), calendar: cal).count, 0, "condition false")
        r.setQuietHours(start: 13 * 60, end: 15 * 60)
        XCTAssertEqual(r.evaluate(now: noon.addingTimeInterval(7200), tasks: [], sensors: FakeSensors(disk: 4), calendar: cal).count, 0, "quiet hours")
        XCTAssertTrue(RoutineStore.inQuiet(30, start: 22 * 60, end: 7 * 60), "wraps midnight")
        r.setQuietHours(start: nil, end: nil); r.setPaused(true)
        XCTAssertEqual(r.evaluate(now: noon.addingTimeInterval(9000), tasks: [], sensors: FakeSensors(disk: 4), calendar: cal).count, 0, "paused")
        r.setPaused(false)
        XCTAssertEqual(r.evaluate(now: noon.addingTimeInterval(9000), tasks: [], sensors: FakeSensors(disk: 4), calendar: cal).count, 1)
        XCTAssertEqual(RoutineStore(paths: p).snapshot.history.count, 2, "history persisted")
    }
}
