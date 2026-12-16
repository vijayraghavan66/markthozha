import XCTest
@testable import ThozhaCore

final class MCPClientTests: XCTestCase {
    private func fixture() throws -> (URL, MCPServerConfig) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thz-mcp-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let script = root.appendingPathComponent("server.py")
        try #"""
        __import__("sys"); import_ = __import__; sys = import_("sys"); time = import_("time"); json = import_("json")
        for line in sys.stdin:
            req = json.loads(line)
            if "id" not in req:
                continue
            if req["method"] == "initialize":
                result = {"protocolVersion":"2024-11-05","capabilities":{},"serverInfo":{"name":"fixture"}}
            elif req["method"] in ("tools/list", "tools/call"):
                time.sleep(5)
                result = {"tools": []} if req["method"] == "tools/list" else {"content": []}
            else:
                result = {}
            print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":result}), flush=True)
        """#.write(to: script, atomically: true, encoding: .utf8)
        return (root, MCPServerConfig(command: "/usr/bin/python3", args: [script.path]))
    }

    func testSilentServerTimesOutAndIsTerminated() throws {
        let (root, config) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = MCPClient(name: "fixture", config: config, requestTimeout: 0.15, toolTimeout: 1)
        let start = Date()
        XCTAssertThrowsError(try client.listTools()) { error in
            XCTAssertEqual((error as? StepFailure)?.category, "timeout")
        }
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
        XCTAssertFalse(client.isRunningForTesting)
    }

    func testCancellationTerminatesInFlightToolProcess() async throws {
        let (root, config) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = MCPClient(name: "fixture", config: config, requestTimeout: 1, toolTimeout: 10)
        let gate = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud)
        let action = ActionDescriptor(verb: "observe", targetLabel: "fixture", app: "MCP", origin: .user)
        guard case .proceed(let pass) = gate.authorize(action, engine: .mcpTool) else { return XCTFail("expected MCP gate pass") }
        let cancelled = MCPCancellationFlag()
        let call = Task.detached {
            try client.call("slow", arguments: [:], pass: pass, isCancelled: { cancelled.isCancelled })
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        cancelled.cancel()
        client.cancel()
        do {
            _ = try await call.value
            XCTFail("cancelled MCP operation must not succeed")
        } catch let error as StepFailure {
            XCTAssertEqual(error.category, "cancelled")
        }
        XCTAssertFalse(client.isRunningForTesting)
    }

    func testRegistryCancellationFindsTheConfiguredServerFromMcpTarget() async throws {
        let (root, config) = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let configURL = root.appendingPathComponent("mcp-servers.json")
        let json = try JSONSerialization.data(withJSONObject: ["servers": ["fixture": ["command": config.command, "args": config.args ?? []]]])
        try json.write(to: configURL)
        let registry = MCPRegistry(configURL: configURL)
        let gate = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud)
        let action = ActionDescriptor(verb: "observe", targetLabel: "fixture", app: "MCP", origin: .user)
        guard case .proceed(let pass) = gate.authorize(action, engine: .mcpTool) else { return XCTFail("expected MCP gate pass") }
        let cancelled = MCPCancellationFlag()
        let call = Task.detached {
            registry.call(target: "fixture.slow", argumentsJSON: "{}", pass: pass, isCancelled: { cancelled.isCancelled })
        }
        try await Task.sleep(nanoseconds: 250_000_000)
        cancelled.cancel()
        registry.cancel(target: "mcp:fixture.slow")
        guard case .failure(let error) = await call.value else { return XCTFail("cancelled registry call must fail") }
        XCTAssertEqual(error.category, "cancelled")
    }
}
