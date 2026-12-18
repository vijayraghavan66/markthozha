import XCTest
@testable import ThozhaCore

private struct Flaky: Error {}

/// Observation fails transiently (Accessibility timeout) for the first N calls.
private final class FlakyObserveEnv: DesktopEnvironment, @unchecked Sendable {
    var failures: Int; var pressed = 0; var calls = 0
    init(failures: Int) { self.failures = failures }
    func observe(app: String?) async throws -> Observation {
        calls += 1
        if failures > 0 { failures -= 1; throw Flaky() }
        let label = pressed > 0 ? "Done" : "Go"
        return Observation(app: "Fixture", window: "W",
                           elements: [UIElement(id: "b", role: "button", label: label, enabled: true, frame: [0, 0, 1, 1])],
                           menus: [:], checkedMenus: [])
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        guard element?.label == "Go" else { return false }
        pressed += 1; return true
    }
}

/// A control whose press never changes anything; a second control actually works.
private final class DeadControlEnv: DesktopEnvironment, @unchecked Sendable {
    var applied = false; var deadPresses = 0
    func observe(app: String?) async throws -> Observation {
        var els = [UIElement(id: "a", role: "button", label: "Apply", enabled: true, frame: [0, 0, 1, 1]),
                   UIElement(id: "b", role: "button", label: "Use Alternate", enabled: true, frame: [0, 2, 1, 1])]
        if applied { els.append(UIElement(id: "s", role: "status", label: "Applied", enabled: true, frame: [0, 4, 1, 1])) }
        return Observation(app: "Fixture", window: "W", elements: els, menus: [:], checkedMenus: [])
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        if element?.label == "Apply" { deadPresses += 1; return true }
        if element?.label == "Use Alternate" { applied = true; return true }
        return false
    }
}

/// Switches approach only after the engine tells it the previous approach made no progress.
private final class AdaptivePlanner: ObjectivePlanner, @unchecked Sendable {
    var sawHint = false
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        if context.contains("did not work") {
            sawHint = true
            return Plan(steps: [PlanStep(action: "press", target: "Use Alternate")], completion: "status:applied", reason: nil)
        }
        return Plan(steps: [PlanStep(action: "press", target: "Apply")], completion: "status:applied", reason: nil)
    }
}

private struct FixedPlanner: ObjectivePlanner {
    let plan: Plan
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan { plan }
}

final class SelfCorrectionTests: XCTestCase {
    func testTransientObservationFailureIsRetriedThroughProductionEngine() async {
        let env = FlakyObserveEnv(failures: 2)
        let planner = FixedPlanner(plan: Plan(steps: [PlanStep(action: "press", target: "Go")], completion: "button:done", reason: nil))
        let engine = ObjectiveEngine(env: env, planner: planner)
        var outcomes: [String] = []
        engine.onDiagnostic = { outcomes.append($0.outcome) }
        let r = await engine.run(objective: "press go", app: nil)
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(env.pressed, 1)
        XCTAssertEqual(outcomes.filter { $0 == "observation_retry" }.count, 2)
    }

    func testPersistentObservationFailureFailsHonestly() async {
        let env = FlakyObserveEnv(failures: 100)
        let planner = FixedPlanner(plan: Plan(steps: [PlanStep(action: "press", target: "Go")], completion: "button:done", reason: nil))
        let r = await ObjectiveEngine(env: env, planner: planner).run(objective: "press go", app: nil)
        XCTAssertEqual(r.status, .failed)
        XCTAssertEqual(env.pressed, 0)
        XCTAssertLessThanOrEqual(env.calls, 3, "observation retries must be bounded")
    }

    func testRepeatedStateTriggersReplanWithDifferentApproach() async {
        let env = DeadControlEnv()
        let planner = AdaptivePlanner()
        let engine = ObjectiveEngine(env: env, planner: planner)
        var outcomes: [String] = []
        engine.onDiagnostic = { outcomes.append($0.outcome) }
        let r = await engine.run(objective: "apply the setting", app: nil)
        XCTAssertTrue(planner.sawHint, "planner must receive no-progress guidance")
        XCTAssertTrue(outcomes.contains("self_correction_replan"))
        XCTAssertTrue(env.applied)
        XCTAssertEqual(r.status, .verified, r.summary)
    }

    func testStubbornPlannerStillStopsWithoutFalseSuccess() async {
        let env = DeadControlEnv()
        let planner = FixedPlanner(plan: Plan(steps: [PlanStep(action: "press", target: "Apply")], completion: "status:applied", reason: nil))
        let r = await ObjectiveEngine(env: env, planner: planner).run(objective: "apply the setting", app: nil)
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertFalse(env.applied)
    }
}
