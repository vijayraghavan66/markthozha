import XCTest
@testable import ThozhaCore

/// A control that renders asynchronously: absent from the observation the planner saw,
/// present on the next one. Generic (no app-specific names).
private final class LateRenderEnv: DesktopEnvironment, @unchecked Sendable {
    var observeCount = 0; var pressed = 0; let renderAfter: Int
    init(renderAfter: Int) { self.renderAfter = renderAfter }
    func observe(app: String?) async throws -> Observation {
        observeCount += 1
        var els: [UIElement] = []
        if observeCount > renderAfter {
            els = [UIElement(id: "s", role: "button", label: pressed > 0 ? "Expanded" : "Expand", enabled: true, frame: [0, 0, 10, 10])]
        }
        return Observation(app: "Fixture", window: "Form", elements: els, menus: [:], checkedMenus: [])
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        guard step.action == "press", element?.label == "Expand" else { return false }
        pressed += 1; return true
    }
}

private struct OnePlan: ObjectivePlanner {
    let plan: Plan
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan { plan }
}

final class StaleTargetRecoveryTests: XCTestCase {
    func testLateRenderedTargetIsReResolvedFromFreshObservationAndPressedOnce() async {
        let env = LateRenderEnv(renderAfter: 1)
        let planner = OnePlan(plan: Plan(steps: [PlanStep(action: "press", target: "Expand")], completion: "button:expanded", reason: nil))
        let engine = ObjectiveEngine(env: env, planner: planner)
        var stages: [String] = []
        engine.onDiagnostic = { stages.append($0.stage) }
        let r = await engine.run(objective: "expand the panel", app: "Fixture")
        XCTAssertEqual(env.pressed, 1)
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertTrue(stages.contains("stale_target_recovered"))
    }

    func testTargetThatNeverAppearsIsNotFakedAndIsBounded() async {
        let env = LateRenderEnv(renderAfter: .max)
        let planner = OnePlan(plan: Plan(steps: [PlanStep(action: "press", target: "Expand")], completion: "button:expanded", reason: nil))
        let r = await ObjectiveEngine(env: env, planner: planner).run(objective: "expand the panel", app: "Fixture")
        XCTAssertEqual(env.pressed, 0)
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertLessThan(env.observeCount, 80, "re-observation must be bounded")
    }
}
