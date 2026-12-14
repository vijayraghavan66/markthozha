import XCTest
@testable import ThozhaCore
@testable import ThozhaAX

final class CodingAgentTests: XCTestCase {
    func testQueuedCodingDispatchIsAcceptedButUnavailableIsNot() {
        XCTAssertTrue(TaskDispatchStatus.wasAccepted("queued"))
        XCTAssertTrue(TaskDispatchStatus.wasAccepted("running"))
        XCTAssertFalse(TaskDispatchStatus.wasAccepted("unavailable"))
        XCTAssertFalse(TaskDispatchStatus.wasAccepted(nil))
    }

    final class CountingFinishProvider: ReasoningProvider, @unchecked Sendable {
        let name = "fixture"
        private let lock = NSLock()
        private var count = 0
        var calls: Int { lock.lock(); defer { lock.unlock() }; return count }
        private func increment() { lock.lock(); count += 1; lock.unlock() }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            increment()
            try await Task.sleep(nanoseconds: 100_000_000)
            return ModelReply(text: #"{"tool":"finish","summary":"done"}"#, tokensIn: 0, tokensOut: 0)
        }
    }

    func testCodingClaimFailureDoesNotStartProvider() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects")
        let workspace = projects.appendingPathComponent("fixture")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let paths = AppPaths(root: root)
        let tasks = TaskStore(paths: paths)
        let provider = CountingFinishProvider()
        let agent = CodingAgent(tasks: tasks, backend: .api(provider)); agent.projectsRoot = projects
        let request = CodingRequest(operation: .inspect, objective: "inspect", workspace: workspace, conversation: "c")
        let task = agent.submit(request)
        try FileManager.default.removeItem(at: paths.file("tasks.json"))
        try FileManager.default.createDirectory(at: paths.file("tasks.json"), withIntermediateDirectories: false)
        _ = await agent.run(task.id, request, handle: CodingProcess())
        XCTAssertEqual(provider.calls, 0)
        XCTAssertEqual(tasks.get(task.id)?.state, .queued)
        XCTAssertNotNil(tasks.persistenceFailure)
    }

    func testCodingTaskCannotBeDispatchedTwice() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let projects = root.appendingPathComponent("projects")
        let workspace = projects.appendingPathComponent("fixture")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let tasks = TaskStore(paths: AppPaths(root: root))
        let provider = CountingFinishProvider()
        let agent = CodingAgent(tasks: tasks, backend: .api(provider)); agent.projectsRoot = projects
        let request = CodingRequest(operation: .inspect, objective: "inspect", workspace: workspace, conversation: "c")
        let task = agent.submit(request)
        async let first = agent.run(task.id, request, handle: CodingProcess())
        async let second = agent.run(task.id, request, handle: CodingProcess())
        _ = await (first, second)
        _ = await agent.run(task.id, request, handle: CodingProcess())
        XCTAssertEqual(provider.calls, 1)
        XCTAssertTrue(tasks.get(task.id)?.state.isTerminal == true)
    }

    func testQueuedCodingRecordContainsResumeCheckpointBeforeProcessClaim() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let workspace = root.appendingPathComponent("projects/fixture")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let paths = AppPaths(root: root)
        let tasks = TaskStore(paths: paths)
        let agent = CodingAgent(tasks: tasks, backend: .api(CountingFinishProvider()))
        agent.projectsRoot = root.appendingPathComponent("projects")
        let request = CodingRequest(operation: .build, objective: "recover after restart", workspace: workspace, conversation: "c")
        let task = agent.submit(request)
        let reopened = TaskStore(paths: paths)
        let saved = try XCTUnwrap(reopened.get(task.id))
        XCTAssertEqual(saved.state, .queued)
        let checkpoint = try XCTUnwrap(saved.checkpoint).data(using: .utf8)!
        let decoded = try JSONDecoder().decode(CodingAgent.Checkpoint.self, from: checkpoint)
        XCTAssertEqual(decoded.operation, CodingOperation.build.rawValue)
        XCTAssertEqual(decoded.objective, request.objective)
        XCTAssertEqual(decoded.workspace, workspace.path)
    }
    func testCodexEventParsing() {
        XCTAssertEqual(CodingEventParser.parse(#"{"type":"item.started","item":{"type":"command_execution","command":"python3 -m unittest"}}"#)?.kind, "command")
        XCTAssertEqual(CodingEventParser.parse(#"{"type":"item.completed","item":{"type":"file_change","changes":[{"path":"/x/calc.py","kind":"update"}]}}"#)?.detail, "update calc.py")
        XCTAssertEqual(CodingEventParser.parse(#"{"type":"item.completed","item":{"type":"agent_message","text":"done"}}"#)?.kind, "message")
        XCTAssertNil(CodingEventParser.parse("not json"))
    }

    func testClaudeStreamParsing() {
        let l = #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{"file_path":"/p/app.py"}}]}}"#
        XCTAssertEqual(CodingEventParser.parse(l)?.kind, "files")
        XCTAssertEqual(CodingEventParser.parse(l)?.detail, "Write app.py")
    }

    func testWorkspacePolicyRefusesBroadAndSelf() throws {
        let home = FileManager.default.homeDirectoryForCurrentUser
        XCTAssertThrowsError(try WorkspacePolicy.validateExisting(home))
        XCTAssertThrowsError(try WorkspacePolicy.validateExisting(home.appendingPathComponent("Library")))
        XCTAssertThrowsError(try WorkspacePolicy.validateExisting(URL(fileURLWithPath: "/etc")))
        let repo = home.appendingPathComponent("Projects/Thozha-3.0")
        if FileManager.default.fileExists(atPath: repo.path) { XCTAssertThrowsError(try WorkspacePolicy.validateExisting(repo)) }
    }

    func testFileBlocksConfinedToWorkspace() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let s = "FILE: src/a.py\n```python\nprint(1)\n```\nEND FILE\nFILE: ../evil.py\nx\nEND FILE\nFILE: .env\nK=1\nEND FILE"
        XCTAssertEqual(try CodingAgent.writeFiles(s, into: dir), ["src/a.py"])
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("src/a.py"), encoding: .utf8), "print(1)")
    }

    func testVerifierRequiresChanges() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let snap = CodingVerifier.snapshot(dir)
        let r = await CodingVerifier.verify(dir, before: snap, operation: .build)
        XCTAssertFalse(r.passed, "a model reply with no files is never success")
        try "<!doctype html><html></html>".write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
        let r2 = await CodingVerifier.verify(dir, before: snap, operation: .build)
        XCTAssertTrue(r2.passed)
        XCTAssertNotNil(CodingVerifier.previewEntry(dir))
    }

    func testCodexArgsUseWorkspaceSandbox() {
        let a = CodingAgent.args(.codex, operation: .fix, workspace: URL(fileURLWithPath: "/tmp/p"))
        XCTAssertTrue(a.contains { $0.contains("\"=\"write\"") }); XCTAssertTrue(a.contains("--json")); XCTAssertTrue(a.contains("/tmp/p"))
        let ro = CodingAgent.args(.codex, operation: .inspect, workspace: URL(fileURLWithPath: "/tmp/p"))
        XCTAssertFalse(ro.contains { $0.contains("=\"write\"") }); XCTAssertTrue(ro.contains("permissions.thozha_agent.network.enabled=false"))
    }

    func testGroundingFreshness() {
        let w = CGRect(x: 100, y: 100, width: 800, height: 600); let p = CGPoint(x: 300, y: 300)
        XCTAssertNil(DesktopClick.groundingFresh(capturedPID: 7, livePID: 7, captured: w, live: w, point: p))
        XCTAssertNotNil(DesktopClick.groundingFresh(capturedPID: 7, livePID: 8, captured: w, live: w, point: p), "relaunched app")
        XCTAssertNotNil(DesktopClick.groundingFresh(capturedPID: 7, livePID: 7, captured: w, live: w.offsetBy(dx: 40, dy: 0), point: p), "moved window")
        XCTAssertNotNil(DesktopClick.groundingFresh(capturedPID: 7, livePID: 7, captured: w, live: nil, point: p), "closed window")
    }

    func testRouterKnowsCodingAndTask() throws {
        XCTAssertEqual(try IntentRouter.decode(#"{"route":"coding","objective":"build a site"}"#).route, .coding)
        XCTAssertEqual(try IntentRouter.decode(#"{"route":"task","objective":"stop that"}"#).route, .task)
    }
}
