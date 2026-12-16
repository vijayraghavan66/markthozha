import XCTest
@testable import ThozhaCore

/// Verifies the Swift adapter really calls the Rust shared core (protocol v1) and fails closed.
final class SharedCoreTests: XCTestCase {
    func testProtocolVersion() { XCTAssertEqual(SharedCore.protocolVersion, SharedCore.expectedProtocol) }

    func testCoreCommandMappingAcceptsKnownValuesAndRejectsUnknownValues() {
        XCTAssertEqual(CoreCommandMapping.engine("directApi"), .directAPI)
        XCTAssertEqual(CoreCommandMapping.engine("accessibility"), .accessibility)
        XCTAssertNil(CoreCommandMapping.engine("unexpectedEngine"))
        XCTAssertEqual(CoreCommandMapping.intent("click"), .locateAndActivate)
        XCTAssertEqual(CoreCommandMapping.intent("mcp"), .runCommand)
        XCTAssertNil(CoreCommandMapping.intent("unexpectedIntent"))
    }

    func testUnknownOpFailsClosed() {
        let r = SharedCore.call(["op": "nope"])
        XCTAssertEqual(r["ok"] as? Bool, false)
        XCTAssertEqual(SharedCore.decision(r), .deny("Shared core unavailable: unknown op nope"))
    }

    func testGateOrdering() {
        let observe = ActionDescriptor(verb: "observe", targetLabel: "x", app: "Notes", origin: .user)
        guard case .deny = SharedCore.gate(observe, mode: .cloud, destination: .onDevice, payload: .text, stopped: true, approvedOnce: false) else { return XCTFail() }
        guard case .deny = SharedCore.gate(observe, mode: .hybrid, destination: .cloudProvider, payload: .screenshot, stopped: false, approvedOnce: false) else { return XCTFail() }
        let pw = ActionDescriptor(verb: "type", targetLabel: "Password", app: "Safari", origin: .plan)
        guard case .needsApproval = SharedCore.gate(pw, mode: .cloud, destination: .onDevice, payload: .text, stopped: false, approvedOnce: false) else { return XCTFail() }
        let mcp = ActionDescriptor(verb: "observe", targetLabel: "fixture", app: "MCP", origin: .plan)
        let mcpGate = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .offline)
        guard case .denied = mcpGate.authorize(mcp, engine: .mcpTool) else { return XCTFail("MCP may contact remote servers and is blocked offline") }
    }

    func testExecutionGateUsesCoreAndApprovalIsOneShot() {
        let gate = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud)
        let del = ActionDescriptor(verb: "press", targetLabel: "Delete", app: "Finder", origin: .user)
        guard case .needsApproval = gate.authorize(del, engine: .accessibility) else { return XCTFail() }
        gate.approveOnce(del)
        guard case .proceed = gate.authorize(del, engine: .accessibility) else { return XCTFail() }
        guard case .needsApproval = gate.authorize(del, engine: .visual) else { return XCTFail("approval must be consumed") }
    }

    func testSymlinkEscapeRefused() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("thz-sc-\(UUID().uuidString)")
        let root = base.appendingPathComponent("root"), out = base.appendingPathComponent("out")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("link"), withDestinationURL: out)
        XCTAssertNoThrow(try SharedCore.confine(root.appendingPathComponent("a.txt").path, roots: [root]).get())
        XCTAssertThrowsError(try SharedCore.confine(root.appendingPathComponent("link/x.txt").path, roots: [root]).get())
        XCTAssertThrowsError(try SharedCore.confine(root.path + "/../out/x", roots: [root]).get())
        let tools = FileToolPolicy(roots: [root])
        XCTAssertThrowsError(try tools.authorize(root.appendingPathComponent("link/x.txt").path))
    }

    func testRoutingThroughCore() {
        let env = EngineEnvironment(mode: .offline, accessibilityGranted: true, screenRecordingGranted: true, codexAvailable: true)
        guard case .blocked = ExecutionRouter().route(StepIntent(kind: .codeChange), env: env) else { return XCTFail("Offline has no local code executor") }
        guard case .plan(let f) = ExecutionRouter().route(StepIntent(kind: .fileOperation), env: env) else { return XCTFail() }
        XCTAssertEqual(f.first?.engine, .directAPI)
    }

    func testConcurrencyTarget() {
        XCTAssertEqual(SharedCore.recommendedConcurrency(physicalGB: 16, freeGB: 6, thermal: 0), 3)
        XCTAssertEqual(SharedCore.recommendedConcurrency(physicalGB: 16, freeGB: 6, thermal: 2), 1)
    }
}
