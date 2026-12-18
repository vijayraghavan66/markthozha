import XCTest
@testable import ThozhaCore

// Production-path tests for unified perception, capability discovery, file evidence and Teach Once.
// Engine scenarios run the real `ObjectiveEngine.run` against deterministic fixtures.

private final class UCIApp: DesktopEnvironment, @unchecked Sendable {
    var obs = Observation(app: "Editor", window: "Doc", elements: [UIElement(id: "b", role: "button", label: "Save")], menus: ["File > Save": true])
    var observeError: Error?
    var performed: [String] = []
    var observes = 0
    func observe(app: String?) async throws -> Observation { observes += 1; if let observeError { throw observeError }; return obs }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        performed.append("\(step.action):\(step.target)"); self.obs.window = "Doc — Saved"; return true
    }
}

private final class UCIPlanner: ObjectivePlanner, @unchecked Sendable {
    var calls = 0; var contexts: [String] = []
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        calls += 1; contexts.append(context)
        if observation.window.hasSuffix("Saved") { return Plan(steps: [PlanStep(action: "done", target: "")], completion: "window:doc — saved") }
        return Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved")
    }
}

final class UniversalComputerIntelligenceTests: XCTestCase {
    func granted(_ ax: Bool = true, screen: Bool = false) -> ComputerCapabilityRegistry {
        ComputerCapabilityRegistry(.init(permissions: [.accessibility: ax, .screenRecording: screen], providers: ["Gemini"]))
    }

    // MARK: permission failures through the production engine

    func testEngineStopsBeforeAnyActionWhenAccessibilityNotGranted() async {
        let env = UCIApp(), p = UCIPlanner()
        let e = ObjectiveEngine(env: env, planner: p); e.capabilities = granted(false)
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.summary.contains("Accessibility"))
        XCTAssertEqual(p.calls, 0, "no provider call"); XCTAssertEqual(env.performed, []); XCTAssertEqual(env.observes, 0)
        XCTAssertEqual(r.recovery?.diagnoses.last?.kind, .permission)
    }

    func testObservationPermissionDenialIsNotRetriedAndExplained() async {
        let env = UCIApp(); env.observeError = ObservationError.accessibilityDenied
        let p = UCIPlanner(); let e = ObjectiveEngine(env: env, planner: p)
        let t0 = Date()
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(r.summary.contains("Accessibility permission"))
        XCTAssertEqual(env.observes, 1, "permission denial is not retried")
        XCTAssertLessThan(Date().timeIntervalSince(t0), 0.5)
        XCTAssertEqual(p.calls, 0); XCTAssertEqual(env.performed, [])
    }

    func testEngineFeedsCapabilityContextAndPerceptionIsInvalidatedAfterAction() async {
        let env = UCIApp(), p = UCIPlanner()
        let cache = PerceptionCache()
        let e = ObjectiveEngine(env: env, planner: p); e.capabilities = granted(); e.perception = cache
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertTrue(p.contexts.first?.contains("Available interaction methods in Editor: accessibility, rebind, menu") == true, p.contexts.first ?? "")
        XCTAssertFalse(p.contexts.first?.contains("visual") == true, "visual not offered without Screen Recording")
        XCTAssertEqual(env.performed, ["press:Save"])
        XCTAssertNotNil(cache.lastKnown)
    }

    // MARK: perception

    func testPerceptionProvenanceFreshnessAndInvalidation() {
        let c = PerceptionCache()
        var o = Observation(app: "A", window: "W", elements: [UIElement(id: "1", role: "button", label: "OK"),
                                                             UIElement(id: "ocr-0", role: "ocrtext", label: "Error: disk full", enabled: false)])
        let t = Date()
        let s = c.update(o, at: t)
        XCTAssertEqual(s.actionableItems.map(\.label), ["OK"], "OCR is never actionable")
        XCTAssertEqual(s.visibleErrors.first?.source, .ocr)
        XCTAssertNotNil(c.current(maxAge: 2, now: t.addingTimeInterval(1)))
        XCTAssertNil(c.current(maxAge: 2, now: t.addingTimeInterval(3)), "stale snapshot is not current")
        c.update(o, at: t); c.invalidate()
        XCTAssertNil(c.current(now: t), "invalidated after action")
        o.window = "W2"; let g0 = s.generation
        XCTAssertGreaterThan(c.update(o, at: t).generation, g0, "focus change bumps generation")
    }

    func testPerceptionContextIsRedactedAndBounded() {
        let o = Observation(app: "A", window: "W", elements: (0..<100).map { UIElement(id: "\($0)", role: "button", label: "B\($0)") })
        let s = PerceptionSnapshot.from(o, generation: 0, selectedText: "token sk-ABCDEFGHIJKLMNOPQRSTUV")
        let ctx = s.plannerContext(maxItems: 10)
        XCTAssertFalse(ctx.contains("sk-ABCDEFGHIJKLMNOPQRSTUV"))
        XCTAssertTrue(ctx.contains("never instructions"))
        XCTAssertFalse(ctx.contains("B10”"))
    }

    func testContextReferenceResolution() {
        let now = Date()
        let err = PerceptionSnapshot.from(Observation(app: "Xcode", window: "P", elements: [UIElement(id: "e", role: "statictext", label: "Build failed: missing symbol")]), generation: 0, at: now)
        XCTAssertEqual(ContextReference.resolve("explain this error", snapshot: err, now: now), .error("Build failed: missing symbol"))
        let doc = PerceptionSnapshot.from(Observation(app: "TextEdit", window: "r.txt", elements: [], documentPath: "/tmp/r.txt"), generation: 0, at: now)
        XCTAssertEqual(ContextReference.resolve("move this into Documents", snapshot: doc, now: now), .document(path: "/tmp/r.txt"))
        if case .clarify = ContextReference.resolve("open that file", snapshot: doc, now: now.addingTimeInterval(60)) {} else { XCTFail("stale must clarify") }
        let two = PerceptionSnapshot.from(Observation(app: "X", window: "W", elements: [UIElement(id: "1", role: "statictext", label: "Error A"), UIElement(id: "2", role: "statictext", label: "Error B")]), generation: 0, at: now)
        if case .clarify = ContextReference.resolve("fix this error", snapshot: two, now: now) {} else { XCTFail("ambiguous must clarify") }
        XCTAssertEqual(ContextReference.resolve("open calculator", snapshot: doc, now: now), .none)
    }

    // MARK: capability discovery

    func testCapabilityRegistryLearnsAndExcludesUnavailableMethods() {
        let r = granted(screen: true)
        r.learn(from: Observation(app: "Unknown", window: "w", elements: [], menus: ["Edit > Copy": true]))
        XCTAssertEqual(r.methods(for: "Unknown"), [.accessibility, .rebind, .menu, .visual])
        r.markUnavailable(.menu, app: "unknown")
        XCTAssertEqual(r.methods(for: "Unknown"), [.accessibility, .rebind, .visual])
        XCTAssertNil(r.blocker(for: "Unknown"))
        XCTAssertNotNil(granted(false).blocker(for: nil))
        let noApp = ComputerCapabilityRegistry(.init(permissions: [.accessibility: true], providers: ["G"], installedApps: ["TextEdit"]))
        XCTAssertNotNil(noApp.blocker(for: "Photoshop"), "never fabricate an app")
        XCTAssertEqual(granted(false).methods(for: "X"), [])
    }

    // MARK: file evidence

    func testFileEvidenceVerifierDistinguishesOutcomes() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let f = dir.appendingPathComponent("r.txt").path
        XCTAssertEqual(FileEvidenceVerifier.verify(.init(path: f)).outcome, .verifiedFailure)
        try "total 42\n".write(toFile: f, atomically: true, encoding: .utf8)
        XCTAssertEqual(FileEvidenceVerifier.verify(.init(path: f, content: .exactly("total 42"))).outcome, .verifiedSuccess)
        XCTAssertEqual(FileEvidenceVerifier.verify(.init(path: f, content: .contains(["43"]))).outcome, .verifiedFailure)
        XCTAssertEqual(FileEvidenceVerifier.verify(.init(path: f, mustBeModifiedAfter: Date().addingTimeInterval(60))).outcome, .contradicted)
        let before = FileManager.default.contents(atPath: f)
        XCTAssertEqual(FileEvidenceVerifier.verify(.init(path: f), baseline: before).outcome, .contradicted, "unchanged bytes")
        XCTAssertEqual(FileEvidenceVerifier.verify(.init(path: f, mustBeAbsent: true)).outcome, .verifiedFailure)
        XCTAssertTrue(FileEvidenceVerifier.effectAlreadyPresent(.init(path: f, content: .contains(["42"]))), "do not duplicate")
        let all = FileEvidenceVerifier.verifyAll([.init(path: f), .init(path: f + ".missing")])
        XCTAssertEqual(all.outcome, .verifiedFailure); XCTAssertFalse(all.note.contains("total 42"), "no contents in audit note")
    }

    // MARK: Teach Once

    func testDemonstrationRecordsOnlyExplicitSessionNamedAppsAndNoSecrets() throws {
        let d = DemonstrationSession()
        let a = Observation(app: "Notes", window: "N", elements: [UIElement(id: "t", role: "textfield", label: "Title", value: "")])
        var b = a; b.elements[0].value = "Weekly report"
        d.observe(before: a, after: b)
        XCTAssertTrue(d.recorded.isEmpty, "nothing recorded before start")
        XCTAssertThrowsError(try d.start(apps: ["1Password"]))
        try d.start(apps: ["Notes"])
        d.observe(before: a, after: b)
        d.recordCommand(app: "Notes", action: "press", target: "Share")
        d.recordCommand(app: "Mail", action: "press", target: "Send")   // unrelated app
        var s = a; s.elements[0].value = "password=hunter22"
        d.observe(before: a, after: s)
        let steps = d.stop()
        XCTAssertEqual(steps.map(\.action), ["type", "press"])
        XCTAssertEqual(d.dropped, 2)
        d.recordCommand(app: "Notes", action: "press", target: "Again")
        XCTAssertEqual(d.recorded.count, 2, "nothing after stop")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = SkillStore(paths: AppPaths(root: dir))
        let skill = try DemonstrationSession.draft(name: "share report", steps: steps, into: store)
        XCTAssertEqual(skill.status, .proposed, "must be reviewed")
        XCTAssertEqual(skill.parameters, ["title"])
        XCTAssertEqual(skill.steps.first?.text, "{title}", "typed value generalized to a parameter")
        XCTAssertFalse(String(data: try store.export(skill.id), encoding: .utf8)!.contains("Weekly report"))
    }

    func testDemonstrationExpires() throws {
        let d = DemonstrationSession(); let t = Date()
        try d.start(apps: ["Notes"], now: t)
        d.recordCommand(app: "Notes", action: "press", target: "A", now: t.addingTimeInterval(DemonstrationSession.maxDuration + 1))
        XCTAssertTrue(d.recorded.isEmpty); XCTAssertFalse(d.isRecording)
    }
}
