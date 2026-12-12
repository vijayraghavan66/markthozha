import XCTest
@testable import ThozhaCore

final class VerificationTests: XCTestCase {
    func doc(_ text: String) -> Observation {
        Observation(app: "TextEdit", window: "Untitled", elements: [
            UIElement(id: "e0", role: "textarea", label: "text area", frame: [0, 0, 10, 10], value: text)])
    }
    func testTypedTextIsAValueFact() {
        XCTAssertTrue(doc("Hello Thozha types this.").has("value:thozha types this"))
        XCTAssertFalse(doc("Hello").has("value:thozha"))
    }
    func testStaleContentIsNotNewProof() {
        // Text already present before the objective began must not verify it (history-style false positive).
        let before = doc("408"), after = doc("408")
        XCTAssertFalse(after.newlyHas("value:408", since: before))
        XCTAssertTrue(doc("x 408").newlyHas("value:408", since: doc("x")))
    }
    func testResolveNeverGuessesBetweenCandidates() {
        let o = Observation(app: "A", window: "", elements: [
            UIElement(id: "a", role: "button", label: "Save As"), UIElement(id: "b", role: "button", label: "Save Copy"),
            UIElement(id: "c", role: "textarea", label: "Body")])
        XCTAssertNil(ObjectiveEngine.resolve("Save", in: o))           // ambiguous prefix
        XCTAssertEqual(ObjectiveEngine.resolve("save as", in: o)?.id, "a")
        XCTAssertEqual(ObjectiveEngine.resolve("text area", in: o)?.id, "c")   // unique role
        XCTAssertNil(ObjectiveEngine.resolve("", in: o))
        let duplicates = Observation(app: "A", window: "", elements: [
            UIElement(id: "1", role: "button", label: "Save"),
            UIElement(id: "2", role: "button", label: "Save")])
        XCTAssertNil(ObjectiveEngine.resolve("Save", in: duplicates))
    }
}

final class FixedSkillSafetyTests: XCTestCase {
    final class UnchangedEnvironment: DesktopEnvironment, @unchecked Sendable {
        var performed = 0
        func observe(app: String?) async throws -> Observation {
            Observation(app: "Test", window: "Already open", elements: [])
        }
        func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
            performed += 1
            return true
        }
    }
    struct UnusedPlanner: ObjectivePlanner {
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            throw ProviderError.malformed
        }
    }
    func testInvalidLaterStepPreventsAllDispatch() async {
        let env = UnchangedEnvironment()
        let engine = ObjectiveEngine(env: env, planner: UnusedPlanner())
        let result = await engine.runFixed([PlanStep(action: "key", target: "", text: "x"),
                                            PlanStep(action: "unknown", target: "")], app: nil)
        XCTAssertEqual(result.status, .failed)
        XCTAssertEqual(env.performed, 0)
    }
    func testPreexistingExpectationDoesNotVerifySkill() async {
        let env = UnchangedEnvironment()
        let engine = ObjectiveEngine(env: env, planner: UnusedPlanner())
        let result = await engine.runFixed([PlanStep(action: "key", target: "", text: "x", expect: "window:already open")], app: nil)
        XCTAssertEqual(env.performed, 1)
        XCTAssertEqual(result.status, .unverified)
    }
}
