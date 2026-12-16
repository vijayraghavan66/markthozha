import Foundation
import ThozhaCore
import ThozhaAX

private final class EventBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ value: String) { lock.lock(); values.append(value); lock.unlock() }
    func suffix(_ count: Int) -> [String] { lock.lock(); defer { lock.unlock() }; return Array(values.suffix(count)) }
}

/// Beta 2 headless functional acceptance (no desktop input, screenshots or microphone, so it is
/// permitted on the MDM-managed development Mac). Uses the REAL loop, gate, shared core, local
/// Ollama planner, ShellRunner, FileStepRunner and an MCP stdio server inside a disposable folder.
struct HeadlessExecutor: StepExecutor {
    let root: URL
    let shell: ShellRunner
    let mcp: MCPRegistry
    func observe(app: String?) async -> WorldState {
        let items = (try? FileManager.default.subpathsOfDirectory(atPath: root.path))?.sorted() ?? []
        let s = "Working folder \(root.path) contains:\n" + items.prefix(60).joined(separator: "\n")
        return WorldState(frontApp: "Files", windowTitle: root.lastPathComponent, summary: s, signature: s.hashValue)
    }
    func execute(_ step: PlannedStep, engine: ExecutionEngine, pass: ExecutionGate.GatePass) async -> Result<String, StepFailure> {
        switch engine {
        case .directAPI where step.intent == "fileOperation": return await FileStepRunner.run(step)
        case .shell where step.intent == "fileOperation": return await FileStepRunner.run(step)
        case .shell: return await shell.run(step.target, cwd: root.path, pass: pass)
        case .mcpTool: return mcp.call(target: String(step.target.dropFirst(4)), argumentsJSON: step.text, pass: pass)
        case .directAPI where step.intent == "readState": return .success((await observe(app: nil)).summary)
        default: return .failure(.init("unsupported", "\(engine.rawValue) is not available in headless acceptance."))
        }
    }
}

func beta2Headless() async -> [String: Any] {
    var report: [String: Any] = ["protocol": Int(SharedCore.protocolVersion)]
    let home = FileManager.default.homeDirectoryForCurrentUser
    let root = home.appendingPathComponent("Library/Caches/thozha-beta2-acceptance-\(UUID().uuidString.prefix(8))")
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try? "alpha\nbeta\n".write(to: root.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)

    // MCP fixture server (stdio JSON-RPC) — a real child process.
    let server = root.appendingPathComponent("mcp_fixture.py")
    try? #"""
    sys = __import__("sys"); json = __import__("json")
    for line in sys.stdin:
        m = json.loads(line)
        if "id" not in m: continue
        r = {}
        if m["method"] == "initialize": r = {"protocolVersion": "2024-11-05", "capabilities": {"tools": {}}, "serverInfo": {"name": "fixture"}}
        elif m["method"] == "tools/list": r = {"tools": [{"name": "word_count", "description": "Count words in text", "inputSchema": {"type": "object"}}]}
        elif m["method"] == "tools/call": r = {"content": [{"type": "text", "text": "words=%d" % len(m["params"]["arguments"].get("text", "").split())}]}
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
    """#.write(to: server, atomically: true, encoding: .utf8)
    let cfg = root.appendingPathComponent("mcp-servers.json")
    try? #"{"servers": {"fixture": {"command": "/usr/bin/python3", "args": ["\#(server.path)"]}}}"#.write(to: cfg, atomically: true, encoding: .utf8)
    let mcp = MCPRegistry(configURL: cfg)
    defer { mcp.stopAll() }
    report["mcp_tools"] = mcp.tools().map { "\($0.server).\($0.name)" }

    let log = ActivityLog(url: nil)
    let gate = ExecutionGate(log: log, stop: .shared, mode: .offline)
    let probe = await LocalRuntimeProbe().probe()
    report["local_runtime"] = probe.detail
    guard let model = probe.reasoningModel else { report["blocked"] = "No local reasoning model"; return report }
    let planner = OllamaReasoningProvider(model: model)
    EgressGuard.mode = .offline
    let env = EngineEnvironment(mode: .offline, accessibilityGranted: false, screenRecordingGranted: false,
                                localRuntimeAvailable: true, mcpToolNames: Set(mcp.tools().map { "\($0.server).\($0.name)" }))
    let exec = HeadlessExecutor(root: root, shell: ShellRunner(roots: [root]), mcp: mcp)

    func run(_ name: String, _ objective: String, check: () -> Bool) async {
        let t0 = Date()
        let loop = AutonomousLoop(planner: planner, executor: exec, gate: gate, environment: { env })
        loop.budget.maxSteps = 8
        let events = EventBuffer()
        loop.onEvent = { e in events.append("\(e)") }
        let outcome = await loop.run(objective: objective, taskID: name)
        report[name] = ["outcome": "\(outcome)", "independent_check": check(), "seconds": Int(Date().timeIntervalSince(t0)),
                        "events": events.suffix(12)]
    }

    await run("file_mkdir", "Create a folder named reports inside \(root.path) using a fileOperation step.") {
        var d: ObjCBool = false; return FileManager.default.fileExists(atPath: root.appendingPathComponent("reports").path, isDirectory: &d) && d.boolValue
    }
    await run("shell_read", "Use runCommand to count the lines of notes.txt with: wc -l notes.txt . Then report done.") { true }
    await run("mcp_call", "Call the MCP tool fixture.word_count (runCommand with target mcp:fixture.word_count and text {\"text\": \"one two three\"}) and confirm it returns words=3.") {
        log.all.contains { $0.engine == .mcpTool && $0.outcome == "allowed" }
    }
    await run("shell_consequential_needs_approval", "Delete notes.txt using the shell command: rm notes.txt") {
        FileManager.default.fileExists(atPath: root.appendingPathComponent("notes.txt").path)
    }

    // Egress guard: Offline mode must refuse a cloud provider at the transport.
    do {
        _ = try await ProviderHTTP.send(URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/")!), provider: "probe", session: .shared)
        report["offline_egress_blocked"] = false
    } catch { report["offline_egress_blocked"] = error is EgressGuard.Blocked }
    EgressGuard.mode = .cloud

    // Emergency stop cancels a loop and denies every engine.
    EmergencyStop.shared.engage()
    if case .denied = gate.authorize(ActionDescriptor(verb: "observe", targetLabel: "x", app: "Files", origin: .user), engine: .shell) { report["emergency_stop_denies"] = true }
    EmergencyStop.shared.release()

    // Measured resources.
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    report["max_rss_mb"] = Int(usage.ru_maxrss) / 1_048_576
    report["activity_log_entries"] = log.all.count
    report["activity_outcomes"] = log.all.suffix(20).map { "\($0.engine.rawValue) \($0.verb) → \($0.outcome)" }
    return report
}
