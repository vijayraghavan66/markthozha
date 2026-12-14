import XCTest
@testable import ThozhaCore
@testable import ThozhaAX

/// P0 coverage: enforced verifier isolation, symlink-safe writes, verifier cancellation,
/// evidence levels, workspace exclusivity, input ownership, dialog causality, diagnostics.
final class SelfHealingSecurityTests: XCTestCase {
    var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("shs-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    func write(_ name: String, _ s: String, in d: URL? = nil) {
        let u = (d ?? dir).appendingPathComponent(name)
        try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! s.write(to: u, atomically: true, encoding: .utf8)
    }

    // MARK: sandbox

    func testSandboxSelfCheckIsSealed() async {
        let p = await CodingSandbox.selfCheck(scratchRoot: dir)
        XCTAssertNil(p, "sandbox must block network and outside writes: \(String(describing: p))")
    }

    func testGeneratedCodeCannotEscapeOrUseNetwork() async throws {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let marker = dir.deletingLastPathComponent().appendingPathComponent("escape-\(UUID().uuidString.prefix(6)).txt").path
        write("probe.py", """
        out = []; import socket, os
        try:
            socket.create_connection(("1.1.1.1", 80), timeout=2); out.append("NET")
        except Exception: pass
        try:
            open(\(String(reflecting: marker)), "w").write("x"); out.append("WRITE")
        except Exception: pass
        try:
            os.listdir(\(String(reflecting: home + "/Documents"))); out.append("HOMEREAD")
        except Exception: pass
        try:
            out.append("ENV" if any(k.endswith("_API_KEY") or k.endswith("_TOKEN") for k in os.environ) else "")
        except Exception: pass
        print("RESULT:" + ",".join(x for x in out if x))
        """)
        let stage = try CodingSandbox.stage(dir, under: dir.appendingPathComponent("scratch"))
        let py = try XCTUnwrap(CodingSandbox.python())
        let r = await CodingSandbox.run([py, "-I", "-B", "probe.py"], stage: stage, timeout: 20, handle: nil)
        XCTAssertTrue(r.output.contains("RESULT:"), r.output)
        XCTAssertFalse(r.output.contains("NET"), "network reachable from sandbox")
        XCTAssertFalse(r.output.contains("WRITE")); XCTAssertFalse(FileManager.default.fileExists(atPath: marker))
        XCTAssertFalse(r.output.contains("HOMEREAD"), "home folder readable from sandbox")
        XCTAssertFalse(r.output.contains("ENV"), "credentials leaked into sandbox env")
    }

    func testStageNeverFollowsSymlinks() throws {
        write("a.py", "x=1")
        let secret = dir.deletingLastPathComponent().appendingPathComponent("secret-\(UUID().uuidString.prefix(4)).txt")
        try "SECRET".write(to: secret, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: secret) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("leak.txt"), withDestinationURL: secret)
        let stage = try CodingSandbox.stage(dir, under: dir.appendingPathComponent("scratch"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: stage.appendingPathComponent("a.py").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: stage.appendingPathComponent("leak.txt").path))
    }

    // MARK: verifier evidence levels

    func testPassingTestsAreTestsPassedLevel() async {
        write("calc.py", "def add(a,b):\n    return a+b\n")
        write("test_calc.py", "import unittest\nfrom calc import add\nclass T(unittest.TestCase):\n    def test_add(self): self.assertEqual(add(2,3),5)\n")
        let r = await CodingVerifier.verify(dir, before: [:], operation: .build, scratch: dir.appendingPathComponent("s"))
        XCTAssertTrue(r.passed, r.evidence.joined(separator: "; ")); XCTAssertEqual(r.level, .testsPassed); XCTAssertEqual(r.testsRun, 1)
    }

    func testFailingTestsReturnRepairableFailure() async {
        write("calc.py", "def add(a,b):\n    return a-b\n")
        write("test_calc.py", "import unittest\nfrom calc import add\nclass T(unittest.TestCase):\n    def test_add(self): self.assertEqual(add(2,3),5)\n")
        let r = await CodingVerifier.verify(dir, before: [:], operation: .fix, scratch: dir.appendingPathComponent("s"))
        XCTAssertFalse(r.passed); XCTAssertNotNil(r.failure); XCTAssertTrue(r.failure!.contains("AssertionError") || r.failure!.contains("FAIL"), r.failure!)
    }

    func testZeroTestsIsNotFunctionalVerification() async {
        write("app.py", "print('hi')\n")
        write("test_empty.py", "import unittest\n")
        let r = await CodingVerifier.verify(dir, before: [:], operation: .build, scratch: dir.appendingPathComponent("s"))
        XCTAssertFalse(r.passed); XCTAssertEqual(r.testsRun, 0); XCTAssertNotEqual(r.level, .testsPassed)
    }

    func testSourceWithoutTestsIsUnverified() async {
        write("app.py", "print('hi')\n")
        let r = await CodingVerifier.verify(dir, before: [:], operation: .build, scratch: dir.appendingPathComponent("s"))
        XCTAssertFalse(r.passed); XCTAssertEqual(r.level, .staticChecksPassed)
    }

    func testStaticSiteMissingAssetFails() async {
        write("index.html", "<!doctype html><html><link href=\"style.css\" rel=stylesheet><script src=\"app.js\"></script></html>")
        write("style.css", "body{}")
        let r = await CodingVerifier.verify(dir, before: [:], operation: .build)
        XCTAssertFalse(r.passed); XCTAssertTrue(r.failure?.contains("app.js") == true)
        write("app.js", "1")
        let r2 = await CodingVerifier.verify(dir, before: [:], operation: .build)
        XCTAssertTrue(r2.passed); XCTAssertEqual(r2.level, .staticSite)
    }

    func testCancelDuringVerificationStopsVerifier() async throws {
        write("app.py", "x=1\n")
        write("test_slow.py", "import unittest, time\nclass T(unittest.TestCase):\n    def test_slow(self): time.sleep(60)\n")
        let h = CodingProcess()
        let t0 = Date()
        let task = Task { await CodingVerifier.verify(dir, before: [:], operation: .build, handle: h, scratch: dir.appendingPathComponent("s")) }
        // wait until the unittest run is attached
        for _ in 0..<80 where h.livePIDs.isEmpty || Date().timeIntervalSince(t0) < 1.5 { try await Task.sleep(for: .milliseconds(100)) }
        let pids = h.livePIDs.flatMap { CodingProcess.descendants(of: $0) + [$0] }
        XCTAssertFalse(pids.isEmpty)
        h.cancel()
        let r = await task.value
        XCTAssertTrue(r.cancelled); XCTAssertLessThan(Date().timeIntervalSince(t0), 20)
        try await Task.sleep(for: .seconds(4))
        XCTAssertTrue(pids.allSatisfy { !CodingProcess.isAlive($0) }, "verifier processes survived cancellation")
    }

    // MARK: workspace confinement

    func testSymlinkedDirectoryWriteIsRefused() throws {
        let outside = dir.deletingLastPathComponent().appendingPathComponent("out-\(UUID().uuidString.prefix(4))")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("src"), withDestinationURL: outside)
        XCTAssertThrowsError(try SafeWorkspaceIO.write("x", to: "src/evil.py", in: dir))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("evil.py").path))
        XCTAssertThrowsError(try SafeWorkspaceIO.write("x", to: "../evil.py", in: dir))
        XCTAssertThrowsError(try SafeWorkspaceIO.write("x", to: "/etc/evil", in: dir))
        try SafeWorkspaceIO.write("ok", to: "pkg/mod.py", in: dir)
        XCTAssertEqual(try SafeWorkspaceIO.read("pkg/mod.py", in: dir), "ok")
    }

    func testFileBlocksIgnoreSymlinkEscape() throws {
        let outside = dir.deletingLastPathComponent().appendingPathComponent("o2-\(UUID().uuidString.prefix(4))")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: outside) }
        try FileManager.default.createSymbolicLink(at: dir.appendingPathComponent("lib"), withDestinationURL: outside)
        let written = try CodingAgent.writeFiles("FILE: lib/x.py\nx=1\nEND FILE\nFILE: ok.py\ny=2\nEND FILE", into: dir)
        XCTAssertEqual(written, ["ok.py"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("x.py").path))
    }

    func testRevalidateRefusesSwappedWorkspace() throws {
        let root = dir.appendingPathComponent("projects"); let ws = root.appendingPathComponent("p")
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        XCTAssertNoThrow(try WorkspacePolicy.revalidate(ws, projectsRoot: root))
        try FileManager.default.removeItem(at: ws)
        XCTAssertThrowsError(try WorkspacePolicy.revalidate(ws, projectsRoot: root))
    }

    func testWorkspaceLockPreventsConcurrentWriters() {
        XCTAssertNil(WorkspaceLocks.shared.acquire(dir, task: "a"))
        XCTAssertEqual(WorkspaceLocks.shared.acquire(dir, task: "b"), "a")
        WorkspaceLocks.shared.release(dir, task: "b")   // non-owner release is a no-op
        XCTAssertEqual(WorkspaceLocks.shared.owner(dir), "a")
        WorkspaceLocks.shared.release(dir, task: "a")
        XCTAssertNil(WorkspaceLocks.shared.acquire(dir, task: "b")); WorkspaceLocks.shared.release(dir, task: "b")
    }

    func testDesktopInputLockIsExclusive() {
        let l = DesktopInputLock()
        XCTAssertNil(l.acquire("t1")); XCTAssertEqual(l.acquire("t2"), "t1"); XCTAssertNil(l.acquire("t1"))
        l.release("t1"); XCTAssertNil(l.acquire("t2"))
    }

    func testDesktopInputLockWaitsForOwnerAndHonorsCancellation() async throws {
        let lock = DesktopInputLock()
        XCTAssertNil(lock.acquire("owner"))
        let waiting = Task { await lock.waitAndAcquire("queued", timeout: 2) }
        try await Task.sleep(for: .milliseconds(60))
        XCTAssertEqual(lock.acquire("later"), "owner", "a new caller cannot jump the queued request")
        lock.release("owner")
        let acquired = await waiting.value
        XCTAssertTrue(acquired)
        XCTAssertEqual(lock.current, "queued")
        lock.release("queued")
        let cancelled = await lock.waitAndAcquire("cancelled", timeout: 1, isCancelled: { true })
        XCTAssertFalse(cancelled)
        XCTAssertNil(lock.current)

        let secondLock = DesktopInputLock()
        XCTAssertNil(secondLock.acquire("owner"))
        let started = Date()
        let cancelledInQueue = await secondLock.waitAndAcquire("abandoned", timeout: 1,
            isCancelled: { Date().timeIntervalSince(started) > 0.05 })
        XCTAssertFalse(cancelledInQueue)
        secondLock.release("owner")
        XCTAssertNil(secondLock.acquire("next"), "a cancelled waiter must not block the next task")
        secondLock.release("next")
    }

    // MARK: task lifecycle

    func testQueuedUntilRunAndConcurrentRunRefused() async throws {
        let store = TaskStore(paths: AppPaths(root: dir.appendingPathComponent("p1")))
        let agent = CodingAgent(tasks: store, backend: .api(UnconfiguredProvider(reason: "test")))
        let ws = dir.appendingPathComponent("proj"); try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        agent.projectsRoot = dir
        let t = agent.submit(CodingRequest(operation: .build, objective: "x", workspace: ws, conversation: "c"))
        XCTAssertEqual(store.get(t.id)?.state, .queued)
        XCTAssertNil(WorkspaceLocks.shared.acquire(ws, task: "other"))
        let r = await agent.run(t.id, CodingRequest(operation: .build, objective: "x", workspace: ws, conversation: "c"), handle: CodingProcess())
        XCTAssertEqual(r?.state, .failed); XCTAssertTrue(r?.result?.contains("conflicting") == true)
        WorkspaceLocks.shared.release(ws, task: "other")
    }

    func testLateEventsCannotOverwriteTerminalState() {
        let store = TaskStore(paths: AppPaths(root: dir.appendingPathComponent("p2")))
        let t = store.create(objective: "x", role: "coding", conversation: "c")
        store.setState(t.id, .cancelled, result: "Cancelled")
        store.setState(t.id, .done, result: "late")
        XCTAssertEqual(store.get(t.id)?.state, .cancelled)
        XCTAssertEqual(store.get(t.id)?.result, "Cancelled")
    }

    func testDiagnosticsClassification() {
        XCTAssertEqual(Diagnostics.classify("Error: 401 Unauthorized"), .authentication)
        XCTAssertEqual(Diagnostics.classify("You've hit your usage limit"), .rateLimit)
        XCTAssertEqual(Diagnostics.classify("codex: command not found"), .unavailable)
    }

    // MARK: click evidence

    func testFocusAloneIsNotAnEffect() {
        var a = DesktopClick.State(); a.focused = "AXButton OK"
        var b = a; b.focused = "AXTextField Name"
        XCTAssertNotNil(a.diff(b)); XCTAssertNil(DesktopClick.effect(a, b))
        b.dialog = "Saved"; XCTAssertNotNil(DesktopClick.effect(a, b))
    }

    func testHitMatchRequiresTargetIdentity() {
        XCTAssertTrue(DesktopClick.hitMatches(target: "Save", groundedLabel: "Save draft", hitLabel: "Save draft", hitRole: "Button"))
        XCTAssertFalse(DesktopClick.hitMatches(target: "Save", groundedLabel: "Save", hitLabel: "Delete account", hitRole: "Button"))
        XCTAssertTrue(DesktopClick.hitMatches(target: "gear", groundedLabel: "settings gear", hitLabel: "", hitRole: "Button"))
        XCTAssertFalse(DesktopClick.hitMatches(target: "gear", groundedLabel: "settings gear", hitLabel: "", hitRole: "Group"))
    }

    func testLearningPrefersVisualAfterRepeatedAXIneffective() {
        let l = ExecutionLearning(url: nil)
        XCTAssertFalse(l.prefersVisual(app: "Dia"))
        l.noteAXIneffective(app: "Dia"); l.noteAXIneffective(app: "dia")
        XCTAssertTrue(l.prefersVisual(app: "Dia"))
        l.record(.init(capability: "click", app: "Dia", strategies: ["ax_press", "pointer_click"], outcome: "done", failure: nil, ms: 900))
        XCTAssertEqual(l.summary(app: "Dia").first, "click in Dia: ax_press→pointer_click ⇒ done")
    }
}
