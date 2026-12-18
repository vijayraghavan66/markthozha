import XCTest
@testable import ThozhaCore

/// Production-path tests: they drive the real `Supervisor` with a scripted provider and a real `TaskStore`.
final class ParallelAgentsTests: XCTestCase {
    private func paths() -> AppPaths {
        AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thz-par-\(UUID().uuidString)"))
    }

    /// Records concurrent calls and the prompts each agent received.
    final class Script: ReasoningProvider, @unchecked Sendable {
        let name = "script"
        let plan: String
        let reply: @Sendable (String, String) -> String
        let delayMs: UInt64
        private let l = NSLock()
        private var inFlight = 0
        private(set) var peak = 0
        private(set) var prompts: [String] = []
        init(plan: String, delayMs: UInt64 = 120, reply: @escaping @Sendable (String, String) -> String) {
            self.plan = plan; self.delayMs = delayMs; self.reply = reply
        }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            if system.contains("Split the objective") { return ModelReply(text: plan, tokensIn: 1, tokensOut: 1) }
            l.withLock { inFlight += 1; peak = max(peak, inFlight); prompts.append(user) }
            defer { l.withLock { inFlight -= 1 } }
            try await Task.sleep(nanoseconds: delayMs * 1_000_000)
            return ModelReply(text: reply(system, user), tokensIn: 1, tokensOut: 1)
        }
    }

    private func supervisor(_ p: AppPaths, _ tasks: TaskStore, _ prov: ReasoningProvider, slots: Int = 4) -> Supervisor {
        let s = Supervisor(tasks: tasks, provider: prov, memory: MemoryStore(paths: p))
        s.slots = AgentSlots(maxSlots: slots, limit: { slots })
        return s
    }

    func testIndependentAgentsRunConcurrentlyInPrivateWorkspacesAndShareOnlyWithDependents() async throws {
        let p = paths(), tasks = TaskStore(paths: p), ws = p.root.appendingPathComponent("ws")
        let prov = Script(plan: #"{"subtasks":[{"role":"research","objective":"alpha","after":[]},{"role":"research","objective":"beta","after":[]},{"role":"development","objective":"build","after":[0]},{"role":"verification","objective":"check"}]}"#) { system, user in
            if user.contains("Objective: alpha") { return "ALPHA-FACT\nFILE: a.txt\nA\nEND FILE" }
            if user.contains("Objective: beta") { return "BETA-FACT\nFILE: b.txt\nB\nEND FILE" }
            if user.contains("Objective: build") { return "FILE: out.txt\nbuilt\nEND FILE" }
            return "review"
        }
        let id = await supervisor(p, tasks, prov).run(objective: "o", conversation: "c", workspace: ws)
        XCTAssertEqual(tasks.get(id)?.state, .unverified)
        XCTAssertGreaterThanOrEqual(prov.peak, 2, "independent agents must overlap in time")
        let kids = tasks.children(of: id)
        XCTAssertEqual(kids.count, 4)
        let build = try XCTUnwrap(prov.prompts.first { $0.contains("Objective: build") })
        XCTAssertTrue(build.contains("ALPHA-FACT"), "dependent receives its dependency's result")
        XCTAssertFalse(build.contains("BETA-FACT"), "unrelated agent's result is not shared")
        let verify = try XCTUnwrap(prov.prompts.first { $0.contains("Objective: check") })
        XCTAssertTrue(verify.contains("ALPHA-FACT") && verify.contains("BETA-FACT"), "verification sees every agent")
        for f in ["a.txt", "b.txt", "out.txt"] { XCTAssertTrue(FileManager.default.fileExists(atPath: ws.appendingPathComponent(f).path), f) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: ws.appendingPathComponent("agents/1-research/a.txt").path), "private agent workspace")
        XCTAssertEqual(kids.first { $0.objective == "build" }?.dependsOn, [kids.first { $0.objective == "alpha" }!.id])
    }

    func testConflictingWritesFromIndependentAgentsAreNotSilentlyOverwritten() async throws {
        let p = paths(), tasks = TaskStore(paths: p), ws = p.root.appendingPathComponent("ws")
        let prov = Script(plan: #"{"subtasks":[{"role":"development","objective":"one","after":[]},{"role":"development","objective":"two","after":[]}]}"#) { _, user in
            user.contains("Objective: one") ? "FILE: shared.txt\nFROM-ONE\nEND FILE" : "FILE: shared.txt\nFROM-TWO\nEND FILE"
        }
        let id = await supervisor(p, tasks, prov).run(objective: "o", conversation: "c", workspace: ws)
        // Outcomes are applied as each agent finishes: whichever independent agent finishes first owns
        // the file; the other must not overwrite it and keeps its version privately.
        let text = try String(contentsOf: ws.appendingPathComponent("shared.txt"), encoding: .utf8)
        XCTAssertTrue(["FROM-ONE", "FROM-TWO"].contains(text))
        let loser = text == "FROM-ONE" ? "two" : "one"
        let kid = try XCTUnwrap(tasks.children(of: id).first { $0.objective == loser })
        XCTAssertTrue(kid.events.contains { $0.kind == "conflict" && $0.detail.contains("shared.txt") }, "conflict recorded on the later agent")
        let dir = loser == "one" ? "agents/1-development" : "agents/2-development"
        XCTAssertEqual(try String(contentsOf: ws.appendingPathComponent("\(dir)/shared.txt"), encoding: .utf8), loser == "one" ? "FROM-ONE" : "FROM-TWO", "conflicting version preserved privately")
    }

    func testDependentAgentMayUpdateItsDependencysFile() async throws {
        let p = paths(), tasks = TaskStore(paths: p), ws = p.root.appendingPathComponent("ws")
        let prov = Script(plan: #"{"subtasks":[{"role":"development","objective":"draft","after":[]},{"role":"development","objective":"refine","after":[0]}]}"#) { _, user in
            user.contains("Objective: draft") ? "FILE: doc.txt\nv1\nEND FILE" : "FILE: doc.txt\nv2\nEND FILE"
        }
        _ = await supervisor(p, tasks, prov).run(objective: "o", conversation: "c", workspace: ws)
        XCTAssertEqual(try String(contentsOf: ws.appendingPathComponent("doc.txt"), encoding: .utf8), "v2")
    }

    func testCancelStopsInFlightAgentsImmediately() async throws {
        let p = paths(), tasks = TaskStore(paths: p), ws = p.root.appendingPathComponent("ws")
        let prov = Script(plan: #"{"subtasks":[{"role":"research","objective":"a","after":[]},{"role":"research","objective":"b","after":[]}]}"#, delayMs: 20_000) { _, _ in "FILE: late.txt\nlate\nEND FILE" }
        let sup = supervisor(p, tasks, prov)
        let run = Task { await sup.run(objective: "o", conversation: "c", workspace: ws) }
        var parent: TaskRecord?
        for _ in 0..<200 {
            parent = tasks.all.first { $0.role == "supervisor" }
            if let parent, AgentCallRegistry.shared.activeCount(parent.id) == 2 { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        let pid = try XCTUnwrap(parent).id
        XCTAssertEqual(AgentCallRegistry.shared.activeCount(pid), 2, "both agents in flight at once")
        let started = Date()
        tasks.setState(pid, .cancelled)
        XCTAssertEqual(AgentCallRegistry.shared.cancel(pid), 2)
        _ = await run.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 3, "cancel must not wait for the 20 s provider calls")
        XCTAssertTrue(tasks.children(of: pid).allSatisfy { $0.state == .cancelled })
        XCTAssertFalse(FileManager.default.fileExists(atPath: ws.appendingPathComponent("late.txt").path))
    }

    func testGlobalSlotLimitIsHonouredAcrossAgents() async throws {
        let p = paths(), tasks = TaskStore(paths: p), ws = p.root.appendingPathComponent("ws")
        let prov = Script(plan: #"{"subtasks":[{"role":"research","objective":"a","after":[]},{"role":"research","objective":"b","after":[]},{"role":"research","objective":"c","after":[]}]}"#, delayMs: 60) { _, _ in "ok" }
        let id = await supervisor(p, tasks, prov, slots: 1).run(objective: "o", conversation: "c", workspace: ws)
        XCTAssertEqual(prov.peak, 1, "slot limit of one serialises agents")
        XCTAssertEqual(tasks.children(of: id).filter { $0.state == .done }.count, 3)
    }

    func testResumeRunsOnlyUnfinishedParallelAgents() async throws {
        let p = paths(), tasks = TaskStore(paths: p), prov = Script(plan: "") { _, _ in "fresh" }
        let parent = tasks.create(objective: "o", role: "supervisor", conversation: "c", resumable: true)
        var cp = Supervisor.Checkpoint(subtasks: [.init(role: "research", objective: "a", after: []), .init(role: "research", objective: "b", after: []),
                                                  .init(role: "verification", objective: "v")],
                                       completed: 1, prior: "", prev: nil, workspace: p.root.appendingPathComponent("w").path)
        cp.done = [1]; cp.results = ["1": "B-RESULT"]
        tasks.update(parent.id) { $0.checkpoint = String(decoding: try! JSONEncoder().encode(cp), as: UTF8.self) }
        _ = await supervisor(p, tasks, prov).resume(parent.id)
        XCTAssertEqual(tasks.get(parent.id)?.state, .unverified)
        XCTAssertFalse(prov.prompts.contains { $0.contains("Objective: b") }, "finished agent is not repeated")
        XCTAssertTrue(prov.prompts.contains { $0.contains("Objective: a") })
        XCTAssertTrue(prov.prompts.first { $0.contains("Objective: v") }?.contains("B-RESULT") == true)
    }

    func testGraphNormalisation() {
        typealias S = Supervisor.Checkpoint.Sub
        let d = AgentPlanGraph.dependencies([S(role: "research", objective: "a", after: [3, 0, -1]), S(role: "research", objective: "b"),
                                             S(role: "development", objective: "c", after: [0, 0, 2]), S(role: "verification", objective: "v", after: [])])
        XCTAssertEqual(d, [[], [0], [0], [0, 1, 2]], "self/forward refs dropped, legacy sequential, verification waits for all")
        XCTAssertEqual(AgentPlanGraph.ready(d, done: []), [0])
        XCTAssertEqual(AgentPlanGraph.ready(d, done: [0]), [1, 2])
        XCTAssertEqual(AgentPlanGraph.ancestors(of: 3, d), [0, 1, 2])
    }

    func testSlotsRefuseWhenCancelledWhileWaiting() async {
        let s = AgentSlots(maxSlots: 1, limit: { 1 })
        let first = await s.acquire()
        XCTAssertTrue(first)
        let second = await s.acquire(isCancelled: { true })
        XCTAssertFalse(second)
        XCTAssertEqual(s.active, 1)
        s.release(); XCTAssertEqual(s.active, 0); XCTAssertEqual(s.peakActive, 1)
    }
}
