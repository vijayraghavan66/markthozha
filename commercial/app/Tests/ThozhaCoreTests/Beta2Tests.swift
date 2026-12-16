import XCTest
@testable import ThozhaCore

final class Beta2RouterTests: XCTestCase {
    func env(_ mode: OperatingMode, ax: Bool = true, screen: Bool = true, cloud: Bool = true, localG: Bool = false,
             companion: Bool = false) -> EngineEnvironment {
        EngineEnvironment(mode: mode, accessibilityGranted: ax, screenRecordingGranted: screen, browserCompanionConnected: companion,
                          localRuntimeAvailable: localG, localGrounderAvailable: localG, cloudReasoningAvailable: cloud)
    }

    func testPrefersSemanticAccessibilityForActivation() {
        guard case .plan(let c) = ExecutionRouter().route(.init(kind: .locateAndActivate, target: "Save"), env: env(.cloud)) else { return XCTFail() }
        XCTAssertEqual(c.first?.engine, .accessibility)
        XCTAssertTrue(c.contains { $0.engine == .visual }, "visual fallback must remain available")
    }

    func testOfflineExcludesCloudVisualGroundingWithoutLocalModel() {
        guard case .plan(let c) = ExecutionRouter().route(.init(kind: .locateAndActivate, target: "x"), env: env(.offline)) else { return XCTFail() }
        XCTAssertFalse(c.contains { $0.engine == .visual })
    }

    func testOfflineAllowsVisualWithLocalGrounder() {
        guard case .plan(let c) = ExecutionRouter().route(.init(kind: .drag, target: "a -> b"), env: env(.offline, localG: true)) else { return XCTFail() }
        XCTAssertEqual(c.first?.engine, .visual)
    }

    func testPermissionDeniedBlocks() {
        let d = ExecutionRouter().route(.init(kind: .menuCommand, target: "File > Save"), env: env(.cloud, ax: false))
        guard case .blocked = d else { return XCTFail("\(d)") }
    }

    func testHistoryReordersEngines() {
        let hist: [ExecutionEngine: EngineTrackRecord] = [.accessibility: .init(successes: 0, failures: 40), .visual: .init(successes: 40, failures: 0)]
        guard case .plan(let c) = ExecutionRouter().route(.init(kind: .locateAndActivate, target: "x"), env: env(.cloud), history: hist) else { return XCTFail() }
        XCTAssertEqual(c.first?.engine, .visual)
    }

    func testCompanionPreferredForWebPages() {
        guard case .plan(let c) = ExecutionRouter().route(.init(kind: .enterText, target: "q", isWebPage: true), env: env(.cloud, companion: true)) else { return XCTFail() }
        XCTAssertEqual(c.first?.engine, .browserCompanion)
    }
}

final class Beta2PrivacyTests: XCTestCase {
    func testBoundary() {
        XCTAssertFalse(PrivacyBoundary(mode: .offline).permits(.cloudProvider, payload: .text))
        XCTAssertFalse(PrivacyBoundary(mode: .hybrid).permits(.cloudProvider, payload: .screenshot))
        XCTAssertTrue(PrivacyBoundary(mode: .hybrid).permits(.cloudProvider, payload: .text))
        XCTAssertTrue(PrivacyBoundary(mode: .offline).permits(.localhostRuntime, payload: .screenshot))
    }
    func testOnlyLoopbackIsLocal() {
        XCTAssertEqual(PrivacyBoundary.destination(for: URL(string: "http://127.0.0.1:11434")!), .localhostRuntime)
        XCTAssertEqual(PrivacyBoundary.destination(for: URL(string: "http://ollama.example.com")!), .cloudProvider)
        XCTAssertEqual(PrivacyBoundary.destination(for: URL(string: "http://127.0.0.1.evil.com")!), .cloudProvider)
    }
    func testOfflineNeverReturnsCloudProvider() {
        struct P: ReasoningProvider { let name: String; func complete(system: String, user: String, effort: String) async throws -> ModelReply { .init(text: "", tokensIn: 0, tokensOut: 0) } }
        XCTAssertNil(ModeProviderPolicy.reasoning(mode: .offline, cloud: P(name: "c"), local: nil))
        XCTAssertEqual(ModeProviderPolicy.reasoning(mode: .offline, cloud: P(name: "c"), local: P(name: "l"))?.name, "l")
    }
    func testNonLoopbackLocalGrounderRefuses() async {
        let g = OllamaGrounder(baseURL: URL(string: "http://example.com")!)
        let f = GroundingFrame(jpeg: Data(), mapping: Mapping(shotW: 10, shotH: 10, display: .init(id: 1, x: 0, y: 0, widthPt: 10, heightPt: 10, scale: 1)), contentSignature: 0)
        do { _ = try await g.ground("x", in: f); XCTFail("must refuse") } catch {}
    }
    func testGroundingSelectorHybridDropsCloud() {
        struct G: VisualGrounder { let name: String; let destination: DataDestination
            func ground(_ target: String, in frame: GroundingFrame) async throws -> GroundedTarget { .notFound(name, "") } }
        let s = GroundingSelector(cloud: G(name: "c", destination: .cloudProvider), local: G(name: "l", destination: .localhostRuntime))
        XCTAssertEqual(s.ordered(for: .hybrid).map(\.name), ["l"])
        XCTAssertEqual(s.ordered(for: .cloud).map(\.name), ["c", "l"])
    }
}

final class Beta2GateTests: XCTestCase {
    func testGateDeniesAfterEmergencyStopAndLogs() {
        let stop = EmergencyStop(); let log = ActivityLog(url: nil)
        let g = ExecutionGate(log: log, stop: stop, mode: .cloud)
        let a = ActionDescriptor(verb: "press", targetLabel: "OK", app: "TextEdit", origin: .plan)
        guard case .proceed = g.authorize(a, engine: .accessibility) else { return XCTFail() }
        stop.engage()
        guard case .denied = g.authorize(a, engine: .accessibility) else { return XCTFail() }
        XCTAssertEqual(log.all.count, 2)
    }
    func testConsequentialNeedsApprovalThenOnce() {
        let g = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud)
        let a = ActionDescriptor(verb: "press", targetLabel: "Send", app: "Mail", origin: .user)
        guard case .needsApproval = g.authorize(a, engine: .accessibility) else { return XCTFail() }
        g.approveOnce(a)
        guard case .proceed = g.authorize(a, engine: .accessibility) else { return XCTFail() }
        guard case .needsApproval = g.authorize(a, engine: .accessibility) else { return XCTFail("approval must be single-use") }
    }
    func testCredentialTypingNeedsApproval() {
        let g = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud)
        guard case .needsApproval = g.authorize(.init(verb: "type", targetLabel: "Password", app: "Safari", origin: .plan), engine: .visual) else { return XCTFail() }
    }
    func testUntrustedOriginDenied() {
        let g = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud)
        guard case .denied = g.authorize(.init(verb: "press", targetLabel: "OK", app: "X", origin: .untrustedContent), engine: .visual) else { return XCTFail() }
    }
    func testOfflineGateBlocksCodex() {
        let g = ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .offline)
        guard case .denied = g.authorize(.init(verb: "press", targetLabel: "x", app: "y", origin: .plan), engine: .codex) else { return XCTFail() }
    }
}

final class Beta2GroundingTests: XCTestCase {
    let m = Mapping(shotW: 1280, shotH: 800, display: .init(id: 1, x: 0, y: 0, widthPt: 1440, heightPt: 900, scale: 2))
    func testDeixisPointParse() {
        let r = DeixisFormat.parse(#"sure {"x": 500, "y": 500}"#, mapping: m, grounder: "t")
        XCTAssertTrue(r.found); XCTAssertEqual(r.point.x, 720.6, accuracy: 1); XCTAssertEqual(r.point.y, 450.6, accuracy: 1)
    }
    func testDeixisNotFoundAndMalformed() {
        XCTAssertFalse(DeixisFormat.parse(#"{"not_found": true}"#, mapping: m, grounder: "t").found)
        XCTAssertFalse(DeixisFormat.parse("nope", mapping: m, grounder: "t").found)
        XCTAssertFalse(DeixisFormat.parse(#"{"x": 1500, "y": 2}"#, mapping: m, grounder: "t").found)
        XCTAssertFalse(DeixisFormat.parse(#"{"x": true, "y": 2}"#, mapping: m, grounder: "t").found)
    }
    func testBoxParse() {
        let r = DeixisFormat.parse(#"{"box": [0, 0, 1000, 1000]}"#, mapping: m, grounder: "t")
        XCTAssertTrue(r.found); XCTAssertEqual(r.box?.count, 4)
    }
    func testValidator() {
        let f = GroundingFrame(jpeg: Data(), mapping: m, capturedAt: Date(), contentSignature: 7)
        let ok = DeixisFormat.parse(#"{"x": 500, "y": 500}"#, mapping: m, grounder: "t")
        XCTAssertNil(CoordinateValidator.validate(ok, frame: f, displays: [m.display], liveSignature: 7))
        XCTAssertEqual(CoordinateValidator.validate(ok, frame: f, displays: [m.display], liveSignature: 8), .contentChanged)
        let old = GroundingFrame(jpeg: Data(), mapping: m, capturedAt: Date().addingTimeInterval(-60), contentSignature: 7)
        XCTAssertEqual(CoordinateValidator.validate(ok, frame: old, displays: [m.display], liveSignature: 7), .staleFrame)
        var low = ok; low.confidence = 0.1
        XCTAssertEqual(CoordinateValidator.validate(low, frame: f, displays: [m.display], liveSignature: nil), .lowConfidence)
    }
    func testFreefallMultiMonitorMapping() {
        let left = Mapping(shotW: 1280, shotH: 720, display: .init(id: 2, x: -1920, y: -200, widthPt: 1920, heightPt: 1080, scale: 1))
        let p = left.toGlobal(0, 0)
        XCTAssertEqual(p.x, -1919.2, accuracy: 0.1)
        XCTAssertNil(left.toShot(10, 10))
    }
    func testEventPlannerChunksTyping() throws {
        var held = HeldState()
        let ev = try EventPlanner.plan(.type(text: String(repeating: "a", count: 45)), mapping: nil, held: &held)
        XCTAssertEqual(ev.map { $0.text?.count ?? 0 }, [20, 20, 5])
    }
}

final class Beta2MemoryTests: XCTestCase {
    func testStrategyMemoryScrubsAndDeletes() {
        let s = StrategyMemory(paths: nil)
        s.recordCorrection(objective: "rename the report file", correction: "use password: hunter2 and Finder")
        XCTAssertFalse(s.entries.first!.summary.contains("hunter2"))
        XCTAssertFalse(s.hints(for: "rename report file in Finder").isEmpty)
        s.delete(s.entries.first!.id); XCTAssertTrue(s.entries.isEmpty)
    }
    func testEngineTrackRecord() {
        let s = StrategyMemory(paths: nil)
        s.recordEngine(.drag, engine: .visual, ok: true); s.recordEngine(.drag, engine: .visual, ok: false)
        XCTAssertEqual(s.trackRecord(.drag)[.visual], EngineTrackRecord(successes: 1, failures: 1))
    }
    func testTakeoverDetectsDeliberateMove() {
        var t = Takeover(); t.taskStarted(at: 10)
        XCTAssertFalse(t.moved(x: 5, y: 0, at: 10.1))
        XCTAssertTrue(t.moved(x: 40, y: 0, at: 10.15))
    }
}

/// Loop behaviour with scripted planner/executor (test doubles only; production uses real engines).
final class Beta2LoopTests: XCTestCase {
    final class Script: ReasoningProvider, @unchecked Sendable {
        let name = "script"; var replies: [String]; let lock = NSLock()
        init(_ r: [String]) { replies = r }
        private func nextReply() -> String {
            lock.lock(); defer { lock.unlock() }
            return replies.isEmpty ? "{}" : replies.removeFirst()
        }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            return .init(text: nextReply(), tokensIn: 0, tokensOut: 0)
        }
    }
    struct Exec: StepExecutor {
        let fail: Set<ExecutionEngine>
        func observe(app: String?) async -> WorldState { .init(frontApp: "TextEdit", windowTitle: "Untitled", summary: "", signature: 1) }
        func execute(_ step: PlannedStep, engine: ExecutionEngine, pass: ExecutionGate.GatePass) async -> Result<String, StepFailure> {
            fail.contains(engine) ? .failure(.init("x", "y")) : .success("ok")
        }
    }
    static let environment: @Sendable () -> EngineEnvironment = {
        .init(mode: .cloud, accessibilityGranted: true, screenRecordingGranted: true, cloudReasoningAvailable: true)
    }
    func gate() -> ExecutionGate { ExecutionGate(log: ActivityLog(url: nil), stop: EmergencyStop(), mode: .cloud) }

    func testClaimedDoneRequiresVerification() async {
        let p = Script([#"{"done": true}"#, #"{"met": false}"#, #"{"done": true}"#, #"{"met": false}"#,
                        #"{"done": true}"#, #"{"met": false}"#, #"{"done": true}"#, #"{"met": false}"#])
        let out = await AutonomousLoop(planner: p, executor: Exec(fail: []), gate: gate(), environment: Self.environment).run(objective: "x")
        guard case .unverified = out else { return XCTFail("\(out)") }
    }
    func testFallsBackToAlternativeEngineThenCompletes() async {
        let p = Script([#"{"intent":"locateAndActivate","target":"Bold","expect":"bold on"}"#, #"{"met": true}"#,
                        #"{"done": true}"#, #"{"met": true}"#])
        let out = await AutonomousLoop(planner: p, executor: Exec(fail: [.accessibility]), gate: gate(), environment: Self.environment).run(objective: "bold")
        guard case .completed = out else { return XCTFail("\(out)") }
    }
    func testConsequentialStepPausesForApproval() async {
        let p = Script([#"{"intent":"locateAndActivate","app":"Mail","target":"Send","expect":"sent"}"#])
        let out = await AutonomousLoop(planner: p, executor: Exec(fail: []), gate: gate(), environment: Self.environment).run(objective: "send")
        guard case .needsApproval = out else { return XCTFail("\(out)") }
    }
    func testPlannerClarificationIsReturnedWithoutClaimingSuccess() async {
        let p = Script([#"{"intent":"ask","text":"Which folder should I use?"}"#])
        let out = await AutonomousLoop(planner: p, executor: Exec(fail: []), gate: gate(), environment: Self.environment).run(objective: "save the file")
        XCTAssertEqual(out, .needsInput("Which folder should I use?"))
    }
    func testBlockerReported() async {
        let p = Script([#"{"blocker":"Login required"}"#])
        let out = await AutonomousLoop(planner: p, executor: Exec(fail: []), gate: gate(), environment: Self.environment).run(objective: "x")
        XCTAssertEqual(out, .blocked("Login required"))
    }
}
