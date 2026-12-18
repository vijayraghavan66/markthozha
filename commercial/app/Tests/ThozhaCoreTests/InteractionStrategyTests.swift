import XCTest
@testable import ThozhaCore

/// App whose Save button's AX reference expires; the same command is available as an enabled menu.
private final class StaleRefEnv: DesktopEnvironment, @unchecked Sendable {
    var saved = false
    var performed: [String] = []
    let failCode: Int
    init(failCode: Int) { self.failCode = failCode }
    func observe(app: String?) async throws -> Observation {
        Observation(app: "Editor", window: saved ? "Doc — Saved" : "Doc — Edited",
                    elements: [UIElement(id: "s", role: "button", label: "Save")],
                    menus: ["File > Save": true, "File > Save As…": true])
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        performed.append("\(step.action):\(step.target)")
        if step.action == "menu" { saved = true; return true }
        throw NSError(domain: "com.thozha.ax.action", code: failCode)
    }
}

private struct OnePlan: ObjectivePlanner {
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        if observation.window.hasSuffix("Saved") { return Plan(steps: [], completion: "window:doc — saved", reason: "done") }
        return Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved", reason: nil)
    }
}

final class InteractionStrategyTests: XCTestCase {
    let obs = Observation(app: "A", window: "W", elements: [UIElement(id: "1", role: "button", label: "Save")],
                          menus: ["File > Save": true, "File > Save As…": true, "Edit > Copy": false])

    func testMenuEquivalentIsUniqueAndEnabledOnly() {
        XCTAssertEqual(InteractionStrategy.menuEquivalent(for: "Save", in: obs), "File > Save")
        XCTAssertEqual(InteractionStrategy.menuEquivalent(for: "button \"Save\"", in: obs), "File > Save")
        XCTAssertNil(InteractionStrategy.menuEquivalent(for: "Copy", in: obs), "disabled menu is not an alternative")
    }

    func testDeliveredFailuresAreNeverRetriedWithAnotherMethod() {
        let step = PlanStep(action: "press", target: "Save")
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility], step: step, failureCategory: "action_execution_error", fresh: obs, element: nil), .none)
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility], step: step, failureCategory: nil, fresh: obs, element: nil), .none)
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility], step: PlanStep(action: "type", target: "x"), failureCategory: "ax_target_unavailable", fresh: obs, element: nil), .none)
    }

    func testMethodOrderRebindThenMenuThenVisual() {
        let step = PlanStep(action: "press", target: "Save")
        let el = obs.elements[0]
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility], step: step, failureCategory: "ax_reference_expired", fresh: obs, element: el), .rebind)
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility, .rebind], step: step, failureCategory: "ax_reference_expired", fresh: obs, element: el), .menu)
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility, .rebind, .menu], step: step, failureCategory: "ax_reference_expired", fresh: obs, element: el), .visual)
        let ocr = UIElement(id: "o", role: OCRAugmentedEnvironment.role, label: "Save")
        XCTAssertEqual(InteractionStrategy.next(after: [.accessibility], step: step, failureCategory: "ax_reference_expired", fresh: obs, element: ocr), .menu, "OCR text is never rebound as an AX control")
    }

    func testVerifierIgnoresOCROnlyChangesAndDetectsContradictions() {
        let step = PlanStep(action: "press", target: "Go")
        let before = Observation(app: "A", window: "W", elements: [])
        var after = before
        after.elements = (0..<5).map { UIElement(id: "o\($0)", role: OCRAugmentedEnvironment.role, label: "t\($0)") }
        XCTAssertEqual(OutcomeVerifier.verify(step: step, before: before, after: after), .noEvidence)
        var mine = before; mine.ownedByAssistant = true
        if case .contradicted = OutcomeVerifier.verify(step: step, before: before, after: mine) {} else { XCTFail() }
        var renamed = before; renamed.window = "W2"
        if case .verified = OutcomeVerifier.verify(step: step, before: before, after: renamed) {} else { XCTFail() }
    }

    /// Production engine: an expired AX reference falls back to the enabled same-named menu
    /// once, and success comes only from the fresh window-title evidence.
    func testEngineFallsBackToMenuOnUndeliveredPressAndVerifies() async {
        let env = StaleRefEnv(failCode: 6)
        let r = await ObjectiveEngine(env: env, planner: OnePlan()).run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(env.performed.filter { $0 == "menu:File > Save" }.count, 1, "alternative method used exactly once")
    }

    func testEngineDoesNotSwitchMethodAfterPossiblyDeliveredFailure() async {
        let env = StaleRefEnv(failCode: 99)   // unknown error: may have reached the app
        _ = await ObjectiveEngine(env: env, planner: OnePlan()).run(objective: "save the document", app: "Editor")
        XCTAssertFalse(env.performed.contains("menu:File > Save"))
    }
}
