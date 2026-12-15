import XCTest
@testable import ThozhaCore

/// Regression: the planner claimed completion with `statictext:17 × 23` (an
/// unevaluated expression) and the engine reported Verified.
final class UnevaluatedExpressionProofTests: XCTestCase {
    let obs = Observation(app: "Calculator", window: "Calculator", elements: [])

    func testExpressionProofIsIncomplete() {
        for p in ["statictext:17 × 23", "value:17 × 23", "value:12+4", "value:9 ÷ 3", "value:8 - 2"] {
            XCTAssertNotNil(ObjectiveEngine.incompleteObjectiveReason(objective: "work out the area", proof: p, obs: obs, trace: []), p)
        }
    }

    func testResultsAndOrdinaryTextAreNotFlagged() {
        for p in ["value:391", "statictext \"391\"", "value:-5", "window:untitled 32", "value:2026-12-15", "file:/tmp/a-b.txt"] {
            XCTAssertNil(ObjectiveEngine.incompleteObjectiveReason(objective: "work out the area", proof: p, obs: obs, trace: []), p)
        }
    }
}
