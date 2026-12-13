import XCTest
@testable import ThozhaCore

/// Coverage for the independent review findings fixed after 863682e.
final class StabilizationReviewTests: XCTestCase {
    var dir: URL!
    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("stab-\(UUID().uuidString.prefix(6))").resolvingSymlinksInPath()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    // Screenshot authorization derives from the user's utterance, not the tool call.
    func testVisualAuthorizationNeedsUserRequest() {
        XCTAssertTrue(VisualAuthorization.authorizes(utterance: "click the Settings gear", target: "settings gear"))
        XCTAssertTrue(VisualAuthorization.authorizes(utterance: "antha button-a click pannu", target: "Submit order"))  // deictic
        XCTAssertTrue(VisualAuthorization.authorizes(utterance: "show me where Export is", target: "Export"))
        XCTAssertFalse(VisualAuthorization.authorizes(utterance: "what's the weather today", target: "Export"))
        XCTAssertFalse(VisualAuthorization.authorizes(utterance: "", target: "Export"))
        XCTAssertFalse(VisualAuthorization.authorizes(utterance: "click Save", target: "Delete account"))
    }

    // Central policy applies to direct clicks too.
    func testPolicyClassifiesDirectClickTargets() {
        let p = AuthorizationPolicy()
        XCTAssertEqual(p.decide(.init(verb: "press", targetLabel: "Next", app: "Safari", origin: .user)), .allow)
        if case .needsApproval = p.decide(.init(verb: "press", targetLabel: "Send", app: "Mail", origin: .user)) {} else { XCTFail() }
        if case .needsApproval = p.decide(.init(verb: "press", targetLabel: "Sign in", app: "Chrome", origin: .plan)) {} else { XCTFail() }
        if case .deny = p.decide(.init(verb: "press", targetLabel: "OK", app: "Terminal", origin: .user)) {} else { XCTFail() }
    }

    // Ownership does not expire while the owner heartbeats; a silent owner can be displaced.
    func testDesktopLockHeartbeatPreventsExpiry() async throws {
        let l = DesktopInputLock()
        XCTAssertNil(l.acquire("a", staleAfter: 0.3))
        for _ in 0..<4 { try await Task.sleep(for: .milliseconds(120)); XCTAssertTrue(l.heartbeat("a")) }
        XCTAssertEqual(l.acquire("b", staleAfter: 0.3), "a")   // 480 ms elapsed, still owned
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertNil(l.acquire("b", staleAfter: 0.3))          // silent owner displaced
        XCTAssertFalse(l.heartbeat("a"))                        // a's next probe sees loss → cancels
    }

    // A recycled pid must not match a captured (pid, start-time) identity.
    func testProcessIdentityIncludesStartTime() throws {
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sleep"); p.arguments = ["5"]
        try p.run(); defer { p.terminate() }
        let pid = p.processIdentifier
        let st = try XCTUnwrap(CodingProcess.startTime(pid))
        XCTAssertEqual(CodingProcess.startTime(pid), st)
        p.terminate(); p.waitUntilExit()
        XCTAssertNotEqual(CodingProcess.startTime(pid), st)
    }

    // Swapping a directory for a symlink between hops cannot redirect a write.
    func testDescriptorRelativeWriteRefusesSwappedDirectory() throws {
        let ws = dir.appendingPathComponent("ws"), outside = dir.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: ws.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try SafeWorkspaceIO.write("ok", to: "src/a.py", in: ws)
        try FileManager.default.removeItem(at: ws.appendingPathComponent("src"))
        try FileManager.default.createSymbolicLink(at: ws.appendingPathComponent("src"), withDestinationURL: outside)
        XCTAssertThrowsError(try SafeWorkspaceIO.write("x", to: "src/b.py", in: ws))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.appendingPathComponent("b.py").path))
        // Hard link to an outside file is refused (st_nlink > 1).
        try "secret".write(to: outside.appendingPathComponent("s"), atomically: true, encoding: .utf8)
        XCTAssertEqual(link(outside.appendingPathComponent("s").path, ws.appendingPathComponent("h.txt").path), 0)
        XCTAssertThrowsError(try SafeWorkspaceIO.write("x", to: "h.txt", in: ws))
        XCTAssertEqual(try String(contentsOf: outside.appendingPathComponent("s"), encoding: .utf8), "secret")
    }

    // A folder replaced at the same path after approval is refused at run time.
    func testReplacedWorkspaceInodeIsRefused() async throws {
        let paths = AppPaths(root: dir.appendingPathComponent("app"))
        let store = TaskStore(paths: paths)
        let ws = try WorkspacePolicy.newProject(paths, objective: "inode probe")
        let agent = CodingAgent(tasks: store, backend: .api(NeverProvider()))
        agent.projectsRoot = WorkspacePolicy.projectsRoot(paths)
        let r = CodingRequest(operation: .build, objective: "x", workspace: ws, conversation: "c")
        let t = agent.submit(r)
        try FileManager.default.removeItem(at: ws)
        try FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let rec = await agent.run(t.id, r, handle: CodingProcess())
        XCTAssertEqual(rec?.state, .failed)
        XCTAssertTrue(rec?.result?.contains("replaced") == true, rec?.result ?? "")
    }

    // Learned evidence changes the executed strategy order, and decays on AX success.
    func testLearningChangesStrategyOrder() {
        let l = ExecutionLearning(url: nil)
        XCTAssertEqual(l.clickOrder(app: "Dia").first, "ax_press")
        l.noteAXIneffective(app: "Dia"); l.noteAXIneffective(app: "Dia")
        XCTAssertEqual(l.clickOrder(app: "Dia").first, "pointer_click")
        l.noteAXEffective(app: "Dia")
        XCTAssertEqual(l.clickOrder(app: "Dia").first, "ax_press")
    }

    // A dialog appearing long after our last action is not attributed to it.
    func testLateDialogIsNotAutoConfirmed() async {
        let app = LateDialogApp()
        let plan = Plan(steps: [PlanStep(action: "type", target: "text area", text: "hi")], completion: "value:never")
        let e = ObjectiveEngine(env: app, planner: ScriptPlanner(plans: [plan, plan]))
        e.dialogCausalityWindow = 0   // any delay exceeds the window
        _ = await e.run(objective: "type", app: "Doc")
        XCTAssertFalse(app.presses.contains("OK"))
    }

    // Approval wait: the target must still be the same control afterwards.
    func testTargetChangedDuringApprovalIsNotPressed() async {
        let app = SwapOnApprovalApp()
        let plan = Plan(steps: [PlanStep(action: "press", target: "Send")], completion: "value:sent")
        let e = ObjectiveEngine(env: app, planner: ScriptPlanner(plans: [plan]))
        e.requestApproval = { _, _ in app.swapped = true; return true }
        let r = await e.run(objective: "send", app: "Mail")
        XCTAssertFalse(app.presses.contains("Send"), r.summary)
        XCTAssertNotEqual(r.status, .verified)
    }
}

struct NeverProvider: ReasoningProvider {
    let name = "never"
    func complete(system: String, user: String, effort: String) async throws -> ModelReply { throw ProviderError.malformed }
}

/// "type" raises a confirmation (implausible cause: typing never raises our own confirmations).
final class LateDialogApp: DesktopEnvironment, @unchecked Sendable {
    var sheet: ModalDialog?; var presses: [String] = []
    func observe(app: String?) async throws -> Observation {
        var els = [UIElement(id: "t", role: "textarea", label: "text area")]
        if let s = sheet { els.append(UIElement(id: "b", role: "button", label: s.defaultButton!)) }
        return Observation(app: "Doc", window: "Untitled", elements: els, dialog: sheet)
    }
    func perform(_ s: PlanStep, on el: UIElement?, in o: Observation) async throws -> Bool {
        presses.append(s.target)
        if s.action == "type" { sheet = ModalDialog(title: "Software update available", buttons: ["Later", "OK"], defaultButton: "OK") }
        return true
    }
}

/// While the user is approving "Send", the button is replaced by a different control.
final class SwapOnApprovalApp: DesktopEnvironment, @unchecked Sendable {
    var swapped = false; var presses: [String] = []
    func observe(app: String?) async throws -> Observation {
        Observation(app: "Mail", window: "Draft", elements: [UIElement(id: "b", role: "button", label: swapped ? "Send All" : "Send")])
    }
    func perform(_ s: PlanStep, on el: UIElement?, in o: Observation) async throws -> Bool { presses.append(s.target); return true }
}

import ThozhaAX
final class GeometryIdentityTests: XCTestCase {
    func testUnlabeledHitNeedsTightGeometry() {
        let box = CGRect(x: 100, y: 100, width: 260, height: 70)
        XCTAssertTrue(DesktopClick.geometryMatches(hitFrame: CGRect(x: 98, y: 98, width: 264, height: 74), hitRole: "Group", grounded: box))
        XCTAssertFalse(DesktopClick.geometryMatches(hitFrame: CGRect(x: 0, y: 0, width: 1400, height: 900), hitRole: "Group", grounded: box))
        XCTAssertFalse(DesktopClick.geometryMatches(hitFrame: CGRect(x: 98, y: 98, width: 264, height: 74), hitRole: "WebArea", grounded: box))
        XCTAssertFalse(DesktopClick.geometryMatches(hitFrame: CGRect(x: 600, y: 100, width: 260, height: 70), hitRole: "Group", grounded: box))
        XCTAssertFalse(DesktopClick.geometryMatches(hitFrame: nil, hitRole: "Group", grounded: box))
    }
}
