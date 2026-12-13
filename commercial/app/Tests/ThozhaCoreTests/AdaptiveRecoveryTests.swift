import XCTest
@testable import ThozhaCore

/// Two apps; open_app switches which one is observed. "Go" only exists in B.
private final class TwoApps: DesktopEnvironment, @unchecked Sendable {
    var front = "A"; var pressed = false; var opened: [String] = []
    func observe(app: String?) async throws -> Observation {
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

    func testMissingTargetProducesDiagnosisForNextPlan() {
        let e = TraceEntry(step: PlanStep(action: "press", target: "Advanced"), outcome: .failed, ms: 0, note: "target not present in fresh observation")
        let g = ModelPlanner.recoveryGuidance([e])
        XCTAssertTrue(g.contains("scroll"), g)
        let r = TraceEntry(step: PlanStep(action: "press", target: "Delete"), outcome: .refused, ms: 0, note: "consequential")
        XCTAssertTrue(ModelPlanner.recoveryGuidance([r]).contains("do not retry"))
        XCTAssertEqual(ModelPlanner.recoveryGuidance([]), "")
    }
}
