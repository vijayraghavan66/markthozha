import XCTest
@testable import ThozhaCore

final class ReadOnlyObjectiveTests: XCTestCase {
    final class ReadOnlyFixture: DesktopEnvironment, @unchecked Sendable {
        private(set) var observations = 0
        private(set) var actions = 0

        func observe(app: String?) async throws -> Observation {
            observations += 1
            return Observation(app: "Dia", window: "Thozha fixture", elements: [
                UIElement(id: "status", role: "statictext", label: "State: ready")
            ])
        }

        func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
            actions += 1
            return true
        }
    }

    final class ChangingStatusFixture: DesktopEnvironment, @unchecked Sendable {
        var status = "State: ready"
        var changeOnClick = true

        func observe(app: String?) async throws -> Observation {
            Observation(app: "Dia", window: "Thozha fixture", elements: [
                UIElement(id: "toggle", role: "button", label: "Toggle fixture"),
                UIElement(id: "status", role: "status", label: status)
            ])
        }

        func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
            if changeOnClick && step.action == "click" { status = "State: advanced" }
            return true
        }
    }

    func testReadOnlyQuestionReturnsVerifiedAnswerFromFreshVisibleEvidenceWithoutAction() async {
        let fixture = ReadOnlyFixture()
        let planner = ScriptPlanner(plans: [Plan(
            steps: [PlanStep(action: "done", target: "")],
            answer: "The status reads “State: ready”.",
            evidence: ["value:State: ready"]
        )])

        let result = await ObjectiveEngine(env: fixture, planner: planner)
            .run(objective: "What status is displayed? Do not click or type.", app: "Dia")

        XCTAssertEqual(result.status, .verified)
        XCTAssertTrue(result.summary.contains("State: ready"))
        XCTAssertEqual(fixture.actions, 0)
        XCTAssertEqual(fixture.observations, 2, "the answer must be checked against a fresh observation")
    }

    func testReadOnlyAnswerWithoutMatchingEvidenceRemainsUnverified() async {
        let fixture = ReadOnlyFixture()
        let planner = ScriptPlanner(plans: [Plan(
            steps: [PlanStep(action: "done", target: "")],
            answer: "The status reads “State: advanced”.",
            evidence: ["value:State: advanced"]
        )])

        let result = await ObjectiveEngine(env: fixture, planner: planner)
            .run(objective: "What status is displayed?", app: "Dia")

        XCTAssertEqual(result.status, .unverified)
        XCTAssertEqual(fixture.actions, 0)
    }

    func testVisibleCompletionFactCanBeNormalizedIntoExtractiveReadOnlyAnswer() async {
        let fixture = ReadOnlyFixture()
        let planner = ScriptPlanner(plans: [Plan(
            steps: [PlanStep(action: "done", target: ""), PlanStep(action: "done", target: "")],
            completion: "status:State: ready"
        )])

        let result = await ObjectiveEngine(env: fixture, planner: planner)
            .run(objective: "Observe the page and report its status. Do not click or change anything.", app: "Dia")

        XCTAssertEqual(result.status, .verified)
        XCTAssertEqual(result.summary, "The page shows “State: ready”.")
        XCTAssertEqual(fixture.actions, 0)
    }

    func testChangedStatusVerifiesClickEvenWhenPlannerGuessesWrongStatusLabel() async {
        let fixture = ChangingStatusFixture()
        let planner = ScriptPlanner(plans: [Plan(
            steps: [PlanStep(action: "click", target: "Toggle fixture", expect: "status:State: basic"),
                    PlanStep(action: "done", target: "")],
            completion: "status:State: basic"
        )])

        let result = await ObjectiveEngine(env: fixture, planner: planner)
            .run(objective: "Click Toggle fixture and confirm the status changed.", app: "Dia")

        XCTAssertEqual(result.status, .verified)
        XCTAssertEqual(fixture.status, "State: advanced")
        XCTAssertTrue(result.summary.contains("status:State: advanced"))
    }

    func testClickWithNoStatusChangeDoesNotVerifyAStatusPostcondition() async {
        let fixture = ChangingStatusFixture(); fixture.changeOnClick = false
        let planner = ScriptPlanner(plans: [Plan(
            steps: [PlanStep(action: "click", target: "Toggle fixture", expect: "status:State: basic"),
                    PlanStep(action: "done", target: "")],
            completion: "status:State: basic"
        )])

        let result = await ObjectiveEngine(env: fixture, planner: planner)
            .run(objective: "Click Toggle fixture and confirm the status changed.", app: "Dia")

        XCTAssertEqual(result.status, .unverified)
        XCTAssertEqual(fixture.status, "State: ready")
    }

    func testActionInstructionsCannotUseReadOnlyCompletionPath() {
        XCTAssertFalse(ReadOnlyObjectiveClassifier.isReadOnly("Open the fixture and report its status."))
        XCTAssertFalse(ReadOnlyObjectiveClassifier.isReadOnly("Can you click Save?"))
        XCTAssertFalse(ReadOnlyObjectiveClassifier.isReadOnly("Can you go to the fixture and report its status?"))
        XCTAssertTrue(ReadOnlyObjectiveClassifier.isReadOnly("What status is displayed?"))
        XCTAssertTrue(ReadOnlyObjectiveClassifier.isReadOnly("What status is displayed? Do not click or type anything."))
        XCTAssertTrue(ReadOnlyObjectiveClassifier.isReadOnly("Observe the authorized localhost fixture and report its visible status. Do not click, type, or change anything."))
        XCTAssertFalse(ReadOnlyObjectiveClassifier.isReadOnly("What happens if I click Save?"))
        XCTAssertTrue(ReadOnlyObjectiveClassifier.isReadOnly("Fixture status enna?"))
        XCTAssertFalse(ReadOnlyObjectiveClassifier.isReadOnly("Calculator open panni 25 into 16 calculate pannu."))
        XCTAssertTrue(ReadOnlyObjectiveClassifier.isReadOnly("திரையில் என்ன இருக்கிறது?"))
        XCTAssertFalse(ReadOnlyObjectiveClassifier.isReadOnly("இந்த பக்கத்தில் என்ன இருக்கிறது, குறிப்பு சேமி."))
    }
}
