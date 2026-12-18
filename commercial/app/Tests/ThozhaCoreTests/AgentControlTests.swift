import XCTest
@testable import ThozhaCore

/// Production-path tests for individual agent control, provider back-pressure, Git worktree
/// isolation and Ghost Mode routing. They drive the real `Supervisor`, `TaskStore` and Git.
final class AgentControlTests: XCTestCase {
    private func paths() -> AppPaths {
        AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thz-ctl-\(UUID().uuidString)"))
    }

    final class Slow: ReasoningProvider, @unchecked Sendable {
        let name = "slow"
        let plan: String
        let handler: @Sendable (String, Int) async throws -> String
        private let l = NSLock(); private var counts: [String: Int] = [:]
        init(plan: String, handler: @escaping @Sendable (String, Int) async throws -> String) { self.plan = plan; self.handler = handler }
        func calls(_ key: String) -> Int { l.withLock { counts.filter { $0.key.contains(key) }.values.reduce(0, +) } }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            if system.contains("Split the objective") { return ModelReply(text: plan, tokensIn: 0, tokensOut: 0) }
            let n: Int = l.withLock { counts[user, default: 0] += 1; return counts[user]! }
            return ModelReply(text: try await handler(user, n), tokensIn: 0, tokensOut: 0)
        }
    }

    private func sup(_ p: AppPaths, _ t: TaskStore, _ prov: ReasoningProvider) -> Supervisor {
        let s = Supervisor(tasks: t, provider: prov, memory: MemoryStore(paths: p))
        s.slots = AgentSlots(maxSlots: 4, limit: { 4 }); s.rateLimitBackoff = 0.2
        return s
    }

    private func waitFor(_ timeout: TimeInterval = 5, _ cond: () -> Bool) async {
        let end = Date().addingTimeInterval(timeout)
        while !cond() && Date() < end { try? await Task.sleep(nanoseconds: 20_000_000) }
    }

    func testCancellingOneAgentSkipsItsDependentsButOthersFinish() async throws {
        let p = paths(), tasks = TaskStore(paths: p)
        let prov = Slow(plan: #"{"subtasks":[{"role":"research","objective":"slow","after":[]},{"role":"research","objective":"fast","after":[]},{"role":"development","objective":"usesSlow","after":[0]},{"role":"verification","objective":"check"}]}"#) { user, _ in
            if user.contains("Objective: slow") { try await Task.sleep(nanoseconds: 20_000_000_000) }
            if user.contains("Objective: usesSlow") { XCTFail("dependent of a cancelled agent must not run") }
            return "FILE: \(user.contains("fast") ? "fast" : "x").txt\nok\nEND FILE"
        }
        let s = sup(p, tasks, prov)
        let run = Task { await s.run(objective: "o", conversation: "c", workspace: p.root.appendingPathComponent("ws")) }
        await waitFor { tasks.all.contains { $0.objective == "slow" && $0.state == .running } }
        let slow = try XCTUnwrap(tasks.all.first { $0.objective == "slow" })
        let started = Date()
        XCTAssertTrue(Supervisor.cancelAgent(slow.id, tasks: tasks))
        let pid = await run.value
        XCTAssertLessThan(Date().timeIntervalSince(started), 5, "individual cancel stops the in-flight call")
        XCTAssertEqual(tasks.get(slow.id)?.state, .cancelled)
        XCTAssertEqual(tasks.all.first { $0.objective == "fast" }?.state, .done, "independent agent completes")
        XCTAssertNil(tasks.all.first { $0.objective == "usesSlow" && $0.state == .done }, "dependent never marked done")
        XCTAssertEqual(tasks.get(pid)?.state, .unverified)
        XCTAssertTrue(tasks.get(pid)?.result?.contains("cancelled or skipped") == true, "no false completeness claim")
        XCTAssertTrue(tasks.get(pid)?.events.contains { $0.kind == "skip" } == true)
    }

    func testPausingOneAgentHoldsOnlyThatAgentAndResumeReRunsIt() async throws {
        let p = paths(), tasks = TaskStore(paths: p)
        let prov = Slow(plan: #"{"subtasks":[{"role":"research","objective":"held","after":[]},{"role":"research","objective":"free","after":[]}]}"#) { user, n in
            if user.contains("Objective: held"), n == 1 { try await Task.sleep(nanoseconds: 20_000_000_000) }
            return "result-\(n)"
        }
        let s = sup(p, tasks, prov)
        let run = Task { await s.run(objective: "o", conversation: "c", workspace: p.root.appendingPathComponent("ws")) }
        await waitFor { tasks.all.contains { $0.objective == "held" && $0.state == .running } }
        let held = try XCTUnwrap(tasks.all.first { $0.objective == "held" })
        XCTAssertTrue(Supervisor.pauseAgent(held.id, tasks: tasks))
        await waitFor { tasks.all.first { $0.objective == "free" }?.state == .done }
        XCTAssertEqual(tasks.all.first { $0.objective == "free" }?.state, .done, "other agent keeps working")
        XCTAssertEqual(tasks.get(held.id)?.state, .paused, "paused agent stays paused")
        XCTAssertTrue(Supervisor.resumeAgent(held.id, tasks: tasks))
        let pid = await run.value
        XCTAssertEqual(tasks.get(held.id)?.state, .done, "\(tasks.get(held.id)!.events.map { "\($0.kind):\($0.detail)" })")
        XCTAssertEqual(prov.calls("Objective: held"), 2, "interrupted step re-runs once on resume; its first reply was discarded")
        XCTAssertEqual(tasks.get(pid)?.state, .unverified)
    }

    func testRateLimitedAgentBacksOffAndRetriesOnce() async throws {
        let p = paths(), tasks = TaskStore(paths: p)
        let prov = Slow(plan: #"{"subtasks":[{"role":"research","objective":"limited","after":[]}]}"#) { _, n in
            if n == 1 { throw NSError(domain: "x", code: 429, userInfo: [NSLocalizedDescriptionKey: "HTTP 429 rate limit"]) }
            return "recovered"
        }
        let s = sup(p, tasks, prov)
        let pid = await s.run(objective: "o", conversation: "c", workspace: p.root.appendingPathComponent("ws"))
        let child = try XCTUnwrap(tasks.children(of: pid).first)
        XCTAssertEqual(child.state, .done)
        XCTAssertTrue(child.events.contains { $0.kind == "rate-limit" })
        XCTAssertEqual(prov.calls("limited"), 2)
    }

    func testPersistentRateLimitFailsInsteadOfLooping() async throws {
        let p = paths(), tasks = TaskStore(paths: p)
        let prov = Slow(plan: #"{"subtasks":[{"role":"research","objective":"limited","after":[]}]}"#) { _, _ in
            throw NSError(domain: "x", code: 429, userInfo: [NSLocalizedDescriptionKey: "HTTP 429 rate limit"])
        }
        let pid = await sup(p, tasks, prov).run(objective: "o", conversation: "c", workspace: p.root.appendingPathComponent("ws"))
        XCTAssertEqual(tasks.get(pid)?.state, .failed)
        XCTAssertEqual(prov.calls("limited"), 2, "bounded: one retry only")
    }

    func testSlotsHonourProviderThrottle() async {
        let slots = AgentSlots(maxSlots: 2, limit: { 2 })
        slots.throttle(for: 0.3)
        XCTAssertNotNil(slots.throttledUntil)
        let t0 = Date()
        let ok = await slots.acquire()
        XCTAssertTrue(ok)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(t0), 0.25)
        slots.release()
    }

    // MARK: Git worktrees

    private func repo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thz-git-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "base\n".write(to: dir.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(CodingWorktree.git(["init", "-q", "-b", "main"], in: dir.path).code, 0)
        CodingWorktree.git(["add", "-A"], in: dir.path)
        XCTAssertEqual(CodingWorktree.git(["-c", "commit.gpgsign=false", "commit", "-q", "-m", "init"], in: dir.path).code, 0)
        return dir.resolvingSymlinksInPath()
    }

    func testParallelWorktreesAreIsolatedAndIntegrateSafely() throws {
        try XCTSkipUnless(CodingWorktree.available, "git is not runnable on this machine")
        let r = try repo(), root = r.deletingLastPathComponent().appendingPathComponent("wt-\(UUID().uuidString)")
        XCTAssertNotNil(CodingWorktree.repository(r))
        let a = try XCTUnwrap(CodingWorktree.create(repo: r.path, task: "t-aaa", under: root))
        let b = try XCTUnwrap(CodingWorktree.create(repo: r.path, task: "t-bbb", under: root))
        try "from A\n".write(to: URL(fileURLWithPath: a.path).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try "from B\n".write(to: URL(fileURLWithPath: b.path).appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("a.txt"), encoding: .utf8), "base\n", "user's checkout untouched while agents work")
        let ca = CodingWorktree.commit(a, message: "A"), cb = CodingWorktree.commit(b, message: "B")
        XCTAssertEqual(CodingWorktree.integrate(a, commit: ca), .fastForwarded(commit: ca!))
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("a.txt"), encoding: .utf8), "from A\n")
        guard case .keptOnBranch = CodingWorktree.integrate(b, commit: cb) else { return XCTFail("conflicting second agent must not be merged") }
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("a.txt"), encoding: .utf8), "from A\n", "no overwrite")
        CodingWorktree.remove(a, keepBranch: false); CodingWorktree.remove(b, keepBranch: true)
        XCTAssertEqual(CodingWorktree.git(["rev-parse", "--verify", b.branch], in: r.path).code, 0, "unmerged work preserved on its branch")
        XCTAssertFalse(FileManager.default.fileExists(atPath: a.path))
    }

    func testIntegrationRefusedWhenCheckoutIsDirty() throws {
        try XCTSkipUnless(CodingWorktree.available, "git is not runnable on this machine")
        let r = try repo(), root = r.deletingLastPathComponent().appendingPathComponent("wt-\(UUID().uuidString)")
        let a = try XCTUnwrap(CodingWorktree.create(repo: r.path, task: "t-dirty", under: root))
        try "agent\n".write(to: URL(fileURLWithPath: a.path).appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
        let c = CodingWorktree.commit(a, message: "agent")
        try "user edit\n".write(to: r.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        guard case .keptOnBranch(let why) = CodingWorktree.integrate(a, commit: c) else { return XCTFail("must not merge into a dirty checkout") }
        XCTAssertTrue(why.contains("uncommitted"))
        XCTAssertEqual(try String(contentsOf: r.appendingPathComponent("a.txt"), encoding: .utf8), "user edit\n")
        XCTAssertNil(CodingWorktree.commit(CodingWorktree.create(repo: r.path, task: "t-empty", under: root)!, message: "none"), "no changes → no commit")
        CodingWorktree.remove(a, keepBranch: true)
    }

    // MARK: Ghost Mode

    func testGhostModeRoutesOnlyIsolatedSurfacesToTheBackground() {
        XCTAssertEqual(GhostMode.decide("search the web for the best espresso grinders"), .background(.browser))
        XCTAssertEqual(GhostMode.decide("research battery chemistry trends"), .background(.research))
        XCTAssertEqual(GhostMode.decide("fix the bug in the python script"), .background(.coding))
        XCTAssertEqual(GhostMode.decide("draft a memo about the offsite"), .background(.document))
        guard case .needsForeground = GhostMode.decide("type hello in TextEdit") else { return XCTFail("native app is never ghosted") }
        guard case .needsForeground = GhostMode.decide("look up flights and save them in a Finder folder") else { return XCTFail("cross-surface with native needs foreground") }
        guard case .needsForeground = GhostMode.decide("hmm") else { return XCTFail("unclear objectives are not ghosted") }
    }

    func testGhostSupervisorRecordsBackgroundOnlyExecution() async throws {
        let p = paths(), tasks = TaskStore(paths: p)
        let prov = Slow(plan: #"{"subtasks":[{"role":"research","objective":"r","after":[]}]}"#) { _, _ in "ok" }
        let s = sup(p, tasks, prov); s.ghost = true
        let pid = await s.run(objective: "o", conversation: "c", workspace: p.root.appendingPathComponent("ws"))
        XCTAssertTrue(tasks.get(pid)?.events.contains { $0.kind == "ghost" } == true)
        XCTAssertTrue(tasks.get(pid)?.checkpoint?.contains("\"ghost\":true") == true)
    }

    func testBrowserAgentLimitFollowsResourceRecommendation() {
        XCTAssertEqual(BackgroundWorkload.browserAgentLimit(recommended: 1), 1)
        XCTAssertEqual(BackgroundWorkload.browserAgentLimit(recommended: 8), 3)
        XCTAssertFalse(BackgroundWorkload.canStartBrowserAgent(running: 1, recommended: 1))
        XCTAssertTrue(BackgroundWorkload.canStartBrowserAgent(running: 1, recommended: 3))
    }
}
