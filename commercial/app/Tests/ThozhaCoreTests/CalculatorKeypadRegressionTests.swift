import XCTest
@testable import ThozhaCore

/// Regression (held-out run 3, `calculator_share`): a word problem that is not parsed as
/// arithmetic used `click` on keypad buttons. After All Clear the re-entry was refused as
/// "already performed; not repeated", exhausting the step budget.
final class CalculatorKeypadRegressionTests: XCTestCase {
    final class ScriptedPlanner: ObjectivePlanner, @unchecked Sendable {
        var plans: [Plan]; private(set) var calls = 0
        init(_ plans: [Plan]) { self.plans = plans }
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            calls += 1
            return plans.isEmpty ? Plan(steps: [PlanStep(action: "fail", target: "")]) : plans.removeFirst()
        }
    }

    private func keys(_ action: String, _ labels: [String]) -> [PlanStep] {
        labels.map { PlanStep(action: action, target: "button \"\($0)\"") }
    }

    func testKeypadClicksMayRepeatAfterAllClearForWordProblems() async {
        let pad = StabilizationRecoveryTests.Keypad()
        let entry = ["8", "4", "Divide", "7", "Equals"]
        // First plan claims a wrong proof so the engine replans; the second re-enters after All Clear.
        let planner = ScriptedPlanner([
            Plan(steps: keys("click", entry), completion: "value:13"),
            Plan(steps: keys("click", ["All Clear"] + entry), completion: "value:12"),
        ])
        let engine = ObjectiveEngine(env: pad, planner: planner)
        let r = await engine.run(objective: "Using Calculator, split 84 sweets equally between 7 children and show how many each gets.", app: "Calculator")
        XCTAssertFalse(r.trace.contains { $0.outcome == .refused }, r.trace.map { "\($0.step.target) \($0.outcome)" }.joined(separator: ", "))
        XCTAssertEqual(pad.display, "12")
        XCTAssertEqual(r.status, .verified, r.summary)
    }

    func testNonKeypadClicksOutsideCalculatorStillRefuseDuplicates() {
        XCTAssertFalse(ObjectiveEngine.isKeypadKey("button \"Delete\""))
        XCTAssertTrue(ObjectiveEngine.isKeypadKey("button \"8\""))
        XCTAssertTrue(ObjectiveEngine.isKeypadKey("Divide"))
    }
}
