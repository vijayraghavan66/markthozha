import XCTest
@testable import ThozhaCore

/// A generic two-application handoff. No Calculator→TextEdit workflow is encoded
/// in the engine; the planner supplies the ordered stages and their proofs.
final class ObjectiveDecompositionTests: XCTestCase {
    private final class TwoAppFixture: DesktopEnvironment, @unchecked Sendable {
        var front = "App A"
        var destinationText = ""
        var destinationWindow = "B"
        var performedActions = 0
        let failDestinationType: Bool
        let updateWindowOnType: Bool

        init(failDestinationType: Bool = false, updateWindowOnType: Bool = true, initialDestinationText: String = "") {
            self.failDestinationType = failDestinationType
            self.updateWindowOnType = updateWindowOnType
            self.destinationText = initialDestinationText
        }

        func activate(app: String) async -> Bool { front = app; return true }

        func observe(app: String?) async throws -> Observation {
            let target = app ?? front
            if target == "App A" {
                return Observation(app: target, window: "A", elements: [
                    UIElement(id: "ready", role: "statictext", label: "READY")
                ])
            }
            return Observation(app: "App B", window: destinationWindow, elements: [
                UIElement(id: "entry", role: "textfield", label: "value", value: destinationText)
            ])
        }

        func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
            performedActions += 1
            if step.action == "type" {
                if failDestinationType { return false }
                destinationText = step.text ?? ""
                if updateWindowOnType { destinationWindow = "Result" }
                return !destinationText.isEmpty
            }
            return false
        }
    }

    private final class DecomposingPlanner: ObjectivePlanner, @unchecked Sendable {
        private(set) var calls = 0
        private(set) var receivedVerifiedPriorFact = false

        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            calls += 1
            if objective == "Read the word READY from App A, then enter READY in App B and verify it." {
                return Plan(steps: [], subtasks: [
                    ObjectiveSubtask(objective: "Read the word READY from App A", app: "App A", proofs: ["value:READY"],
                                     sourceQuote: "Read the word READY from App A, "),
                    ObjectiveSubtask(objective: "then enter READY in App B and verify it.", app: "App B", proofs: ["value:READY", "window:Result"],
                                     sourceQuote: "then enter READY in App B and verify it.")
                ])
            }
            if objective.hasPrefix("Read the word READY") {
                return Plan(steps: [PlanStep(action: "done", target: "")],
                            completion: "value:READY", answer: "READY", evidence: ["value:READY"])
            }
            receivedVerifiedPriorFact = context.contains("value:READY (host-verified)") && context.contains("window:Result")
            return Plan(steps: [
                PlanStep(action: "type", target: "textfield \"value\"", text: "READY", expect: "value:READY"),
                PlanStep(action: "done", target: "")
            ], completion: "value:READY")
        }
    }

    func testOrderedSubtasksPassOnlyVerifiedProofsAndRequireEveryStage() async throws {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let stages = [
            ObjectiveSubtask(objective: "Read the word READY from App A", app: "App A", proofs: ["value:READY"],
                             sourceQuote: "Read the word READY from App A, "),
            ObjectiveSubtask(objective: "then enter READY in App B and verify it.", app: "App B", proofs: ["value:READY", "window:Result"],
                             sourceQuote: "then enter READY in App B and verify it.")
        ]
        let decomposition = Plan(steps: [], subtasks: stages)
        XCTAssertNoThrow(try PlanValidator.validate(decomposition, objective: request))

        let fixture = TwoAppFixture()
        let planner = DecomposingPlanner()
        let parent = ObjectiveEngine(env: fixture, planner: planner)
        let result = await parent.run(objective: request, app: "App A")

        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(fixture.destinationText, "READY")
        XCTAssertTrue(planner.receivedVerifiedPriorFact)
        XCTAssertEqual(planner.calls, 3)
        XCTAssertEqual(result.plannerCalls, 3, "Parent diagnostics include the decomposition and both stage plans")
        XCTAssertTrue(result.summary.contains("2 ordered subtasks"))
    }

    func testParentStageCannotCompleteWhenAnyFinalProofIsMissing() async {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let fixture = TwoAppFixture(updateWindowOnType: false)
        let result = await ObjectiveEngine(env: fixture, planner: DecomposingPlanner()).run(objective: request, app: "App A")
        XCTAssertEqual(fixture.destinationText, "READY", "The first requested outcome did occur")
        XCTAssertNotEqual(result.status, .verified, "A missing second final-state proof must keep the parent incomplete")
    }

    func testPreexistingStageValueCannotCertifyARequestedWrite() async {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let fixture = TwoAppFixture(initialDestinationText: "READY")
        let result = await ObjectiveEngine(env: fixture, planner: DecomposingPlanner()).run(objective: request, app: "App A")
        XCTAssertEqual(fixture.destinationText, "READY")
        XCTAssertNotEqual(result.status, .verified, "A pre-existing value cannot prove the requested write occurred")
    }

    func testDecompositionMustCoverRequestInOrder() {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let missingFinalOutcome = [
            ObjectiveSubtask(objective: "Read READY", app: "App A", proofs: ["value:READY"], sourceQuote: "Read the word READY from App A"),
            ObjectiveSubtask(objective: "Enter READY", app: "App B", proofs: ["value:READY"], sourceQuote: "then enter READY in App B")
        ]
        let outOfOrder = [
            ObjectiveSubtask(objective: "Enter READY", app: "App B", proofs: ["value:READY"], sourceQuote: "then enter READY in App B and verify it."),
            ObjectiveSubtask(objective: "Read READY", app: "App A", proofs: ["value:READY"], sourceQuote: "Read the word READY from App A")
        ]
        XCTAssertFalse(PlanValidator.subtaskQuotesCoverObjective(missingFinalOutcome, objective: request))
        XCTAssertFalse(PlanValidator.subtaskQuotesCoverObjective(outOfOrder, objective: request))
        XCTAssertThrowsError(try PlanValidator.validate(Plan(steps: [], subtasks: missingFinalOutcome), objective: request))
        let expandedStage = [
            ObjectiveSubtask(objective: "Read the word READY from App A and delete account", app: "App A",
                             proofs: ["value:READY"], sourceQuote: "Read the word READY from App A, "),
            missingFinalOutcome[1]
        ]
        XCTAssertThrowsError(try PlanValidator.validate(Plan(steps: [], subtasks: expandedStage), objective: request))
    }

    func testSequentialMultiOutcomeDirectPlanIsRejectedBeforeAnyAction() async {
        let request = "Use Calculator to multiply 19 by 27 and verify the displayed result is 513. Then create a new TextEdit document, save it, and verify it."
        XCTAssertTrue(PlanValidator.requiresDecomposition(request))
        XCTAssertFalse(PlanValidator.requiresDecomposition("Use Calculator to multiply 19 by 27."))
        XCTAssertFalse(PlanValidator.requiresDecomposition("Open Notes and create a new note."))

        final class DirectOnlyPlanner: ObjectivePlanner, @unchecked Sendable {
            private(set) var calls = 0
            func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
                calls += 1
                return Plan(steps: [PlanStep(action: "click", target: "button \"Go\"")], completion: "value:READY")
            }
        }
        let fixture = TwoAppFixture()
        let planner = DirectOnlyPlanner()
        let result = await ObjectiveEngine(env: fixture, planner: planner).run(objective: request, app: "App A")
        XCTAssertNotEqual(result.status, .verified)
        XCTAssertEqual(fixture.performedActions, 0, "No partial click can run before compound decomposition")
        XCTAssertEqual(result.trace.count, 0)
    }

    func testModelPlanJSONDecodesOrderedSubtasksAndNormalizesEmptyApp() throws {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let json = #"""
        {"steps":[],"subtasks":[
          {"objective":"Read the word READY from App A","app":"App A","proofs":["value:READY"],"sourceQuote":"Read the word READY from App A, "},
          {"objective":"then enter READY in App B and verify it.","app":"","proof":"value:READY","sourceQuote":"then enter READY in App B and verify it."}
        ],"completion":"","reason":""}
        """#
        let plan = try ModelPlanner.decode(json)
        XCTAssertEqual(plan.subtasks.count, 2)
        XCTAssertNil(plan.subtasks[1].app)
        XCTAssertNoThrow(try PlanValidator.validate(plan, objective: request))
    }

    func testScalarProofsFieldNormalizesToSingleProof() throws {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let json = #"{"steps":[],"subtasks":[{"objective":"Read the word READY from App A","app":"App A","proofs":"value:READY","sourceQuote":"Read the word READY from App A, "},{"objective":"then enter READY in App B and verify it.","app":"App B","proofs":["value:READY"],"sourceQuote":"then enter READY in App B and verify it."}]}"#
        let plan = try ModelPlanner.decode(json)
        XCTAssertEqual(plan.subtasks[0].proofs, ["value:READY"])
        XCTAssertNoThrow(try PlanValidator.validate(plan, objective: request))
    }

    func testFailedLaterStageCannotMarkParentObjectiveComplete() async {
        let request = "Read the word READY from App A, then enter READY in App B and verify it."
        let fixture = TwoAppFixture(failDestinationType: true)
        let result = await ObjectiveEngine(env: fixture, planner: DecomposingPlanner()).run(objective: request, app: "App A")
        XCTAssertNotEqual(result.status, .verified)
        XCTAssertFalse(result.summary.contains("Completed and independently verified"))
    }

    func testAlreadyRunningAppOpenStagesUseVerifiedActivationWithoutPlannerRounds() async {
        let request = "Open App A, then open App B."
        let stages = [
            ObjectiveSubtask(objective: "Open App A,", app: "App A", proofs: ["app:App A"], sourceQuote: "Open App A, "),
            ObjectiveSubtask(objective: "then open App B.", app: "App B", proofs: ["app:App B"], sourceQuote: "then open App B.")
        ]
        final class Planner: ObjectivePlanner, @unchecked Sendable {
            let stages: [ObjectiveSubtask]
            private(set) var calls = 0
            init(stages: [ObjectiveSubtask]) { self.stages = stages }
            func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
                calls += 1
                return Plan(steps: [], subtasks: stages)
            }
        }
        let fixture = TwoAppFixture()
        let planner = Planner(stages: stages)
        let result = await ObjectiveEngine(env: fixture, planner: planner).run(objective: request, app: "App A")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(fixture.front, "App B")
        XCTAssertEqual(planner.calls, 1, "Verified app activation stages must not each require a planner round")
        XCTAssertEqual(result.trace.filter { $0.step.action == "open_app" && $0.outcome == .verified }.count, 2)
    }
}
