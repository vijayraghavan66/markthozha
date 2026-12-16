import XCTest
@testable import ThozhaCore

/// Two apps; open_app switches which one is observed. "Go" only exists in B.
private final class TwoApps: DesktopEnvironment, @unchecked Sendable {
    var front = "A"; var pressed = false; var opened: [String] = []
    private(set) var observations = 0
    func observe(app: String?) async throws -> Observation {
        observations += 1
        let a = app ?? front
        var els: [UIElement] = []
        if a == "B" { els = [UIElement(id: "go", role: "button", label: pressed ? "Done" : "Go", enabled: true, frame: [0, 0, 10, 10])] }
        return Observation(app: a, window: a + " window", elements: els, menus: [:], checkedMenus: [])
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        switch step.action {
        case "open_app": opened.append(step.target); front = step.target; return true
        case "press": pressed = true; return true
        default: return false
        }
    }
}

private final class RecordingPlanner: ObjectivePlanner, @unchecked Sendable {
    var contexts: [String] = []; var calls = 0
    let script: [Plan]
    init(_ s: [Plan]) { script = s }
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        contexts.append(context); defer { calls += 1 }
        return script[min(calls, script.count - 1)]
    }
}

private final class QuitTargetEnvironment: DesktopEnvironment, @unchecked Sendable {
    var terminated = false
    var launches = 0

    func observe(app: String?) async throws -> Observation {
        let closed = terminated
        return Observation(app: app ?? "Fixture App", window: closed ? "" : "Fixture Window", elements: [],
                           menus: closed ? [:] : ["App > Quit Fixture App": true], appTerminated: closed)
    }

    func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
        if step.action == "open_app" { launches += 1; terminated = false; return true }
        if step.action == "menu", step.target == "App > Quit Fixture App" { terminated = true; return true }
        return false
    }
}

final class AdaptiveRecoveryTests: XCTestCase {
    func testOpenAppMovesObjectiveToNewAppAndCompletes() async {
        let env = TwoApps()
        let p = RecordingPlanner([
            Plan(steps: [PlanStep(action: "open_app", target: "B")], completion: nil, reason: nil),
            Plan(steps: [PlanStep(action: "press", target: "Go")], completion: "button:done", reason: nil),
        ])
        let r = await ObjectiveEngine(env: env, planner: p).run(objective: "press go in B", app: "A")
        XCTAssertEqual(env.opened, ["B"])
        XCTAssertEqual(r.status, .verified, r.summary)
    }

    func testOpenAppTransitionReusesTheFreshTargetObservation() async {
        let env = TwoApps()
        let planner = RecordingPlanner([
            Plan(steps: [PlanStep(action: "open_app", target: "B")]),
            Plan(steps: [PlanStep(action: "done", target: "")], completion: "app:B")
        ])
        let result = await ObjectiveEngine(env: env, planner: planner).run(objective: "Open B", app: "A")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(env.observations, 2, "Replanning after open_app should reuse its already fresh target snapshot")
    }

    func testMissingTargetProducesDiagnosisForNextPlan() {
        let e = TraceEntry(step: PlanStep(action: "press", target: "Advanced"), outcome: .failed, ms: 0, note: "target not present in fresh observation")
        let g = ModelPlanner.recoveryGuidance([e])
        XCTAssertTrue(g.contains("scroll"), g)
        let r = TraceEntry(step: PlanStep(action: "press", target: "Delete"), outcome: .refused, ms: 0, note: "consequential")
        XCTAssertTrue(ModelPlanner.recoveryGuidance([r]).contains("do not retry"))
        XCTAssertEqual(ModelPlanner.recoveryGuidance([]), "")
    }

    func testQuittingAnAppIsVerifiedFromItsProcessExitWithoutRelaunch() async {
        let env = QuitTargetEnvironment()
        let plan = Plan(steps: [PlanStep(action: "menu", target: "App > Quit Fixture App")],
                        completion: "app-state:closed")
        let result = await ObjectiveEngine(env: env, planner: RecordingPlanner([plan]))
            .run(objective: "close the Fixture App application", app: "Fixture App")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertTrue(env.terminated)
        XCTAssertEqual(env.launches, 0, "verifying a quit must not re-open its target")
        XCTAssertTrue(result.trace.contains { $0.outcome == .verified && $0.note.contains("no longer running") })
    }
}
