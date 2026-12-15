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
    func testOpenDocumentPathIsAnIndependentFileFact() {
        let o = Observation(app: "TextEdit", window: "Draft", elements: [], documentPath: "/tmp/Gemini-acceptance.txt")
        XCTAssertTrue(o.has("file:/tmp/gemini-acceptance.txt"))
    }
    func testVisiblePostconditionMatchesALineInsideMultilinePageText() {
        let page = Observation(app: "Dia", window: "Fixture", elements: [
            UIElement(id: "page", role: "statictext", label: "Thozha Disposable Browser Fixture\nState: advanced\nToggle fixture")
        ])
        XCTAssertTrue(page.has("value:State: advanced"))
        XCTAssertFalse(page.has("value:State: missing"))
    }
    func testVisibleValueMatchingToleratesPlannerPunctuationAndSpacing() {
        let page = Observation(app: "Dia", window: "Fixture", elements: [
            UIElement(id: "status", role: "status", label: "State: advanced")
        ])
        XCTAssertTrue(page.has("value: State advanced."))
        XCTAssertFalse(page.has("value: State: ready"))
    }
    func testShortNumericValueRequiresAnExactDisplayedNumber() {
        let calc = Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "display", role: "statictext", label: "", value: "1702")
        ])
        XCTAssertFalse(calc.has("value:1"))
        XCTAssertFalse(calc.has("value:17"))
        XCTAssertTrue(calc.has("value:1702"))
        let decimal = Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "display", role: "statictext", label: "", value: "1.234")
        ])
        XCTAssertFalse(decimal.has("value:1.23"))
        XCTAssertTrue(decimal.has("value:1.234"))
    }
    func testObservationFactsCacheAcrossChecksAndInvalidatesOnlyChangedCopy() {
        let elements = (0..<700).map { UIElement(id: "e\($0)", role: "button", label: "Button \($0)") }
        let original = Observation(app: "Browser", window: "Fixture", elements: elements)
        XCTAssertTrue(original.has("app:browser"))
        XCTAssertEqual(original.factsBuildCount, 1)
        XCTAssertTrue(original.has("window:fixture"))
        XCTAssertEqual(original.factsBuildCount, 1, "repeated checks should reuse the same fact index")

        var changed = original
        changed.elements[0].label = "Changed target"
        XCTAssertTrue(changed.has("button:changed target"))
        XCTAssertEqual(changed.factsBuildCount, 1)
        XCTAssertFalse(original.has("button:changed target"), "a mutated value copy must not poison the original cache")
        XCTAssertEqual(original.factsBuildCount, 1)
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

    func testResolveAcceptsRoleQualifiedSemanticLabelFromPlanner() {
        let observation = Observation(app: "Dia", window: "Fixture", elements: [
            UIElement(id: "toggle", role: "button", label: "Toggle fixture"),
            UIElement(id: "note", role: "textbox", label: "Disposable note"),
            UIElement(id: "search", role: "searchbox", label: "Search Amazon.in")
        ])
        XCTAssertEqual(ObjectiveEngine.resolve("button \"Toggle fixture\"", in: observation)?.id, "toggle")
        XCTAssertEqual(ObjectiveEngine.resolve("textbox: Disposable note", in: observation)?.id, "note")
        XCTAssertEqual(ObjectiveEngine.resolve("searchbox \"Search Amazon.in\"", in: observation)?.id, "search")
        XCTAssertNil(ObjectiveEngine.resolve("button \"Disposable note\"", in: observation))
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

final class ObjectiveProofSafetyTests: XCTestCase {
    final class ExistingResult: DesktopEnvironment, @unchecked Sendable {
        var observations = 0
        var failAfterAction = false
        func observe(app: String?) async throws -> Observation {
            observations += 1
            if failAfterAction && observations > 1 { throw ObservationError.notReady("fixture") }
            return Observation(app: "Calculator", window: "Calculator", elements: [UIElement(id: "d", role: "statictext", label: "408")])
        }
        func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool { true }
    }
    func testPlannerDoneCannotVerifyPreexistingResultWithoutAction() async {
        let plan = Plan(steps: [PlanStep(action: "done", target: "")], completion: "value:408")
        let result = await ObjectiveEngine(env: ExistingResult(), planner: ScriptPlanner(plans: [plan])).run(objective: "calculate 24 × 17", app: "Calculator")
        XCTAssertEqual(result.status, .unverified)
    }
    func testObservationFailureAfterActionCannotReuseStaleProof() async {
        let env = ExistingResult(); env.failAfterAction = true
        let plan = Plan(steps: [PlanStep(action: "key", target: "", text: "1"), PlanStep(action: "done", target: "")], completion: "value:408")
        let result = await ObjectiveEngine(env: env, planner: ScriptPlanner(plans: [plan])).run(objective: "calculate", app: "Calculator")
        XCTAssertEqual(result.status, .unverified)
    }
}

final class ContextualRepeatTests: XCTestCase {
    final class SameDoc: DesktopEnvironment, @unchecked Sendable {
        var performed = 0
        func observe(app: String?) async throws -> Observation {
            Observation(app: "TextEdit", window: "fixture.txt", elements: [
                UIElement(id: "t", role: "textarea", label: "text area", value: "Thozha repeat sentence.")])
        }
        func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool { performed += 1; return true }
    }
    func testAcceptedTypeAndSaveCannotVerifyUnchangedPreexistingText() async {
        let plan = Plan(steps: [PlanStep(action: "key", target: "", text: "cmd+a"),
                                PlanStep(action: "type", target: "text area", text: "Thozha repeat sentence."),
                                PlanStep(action: "key", target: "", text: "cmd+s")],
                        completion: "value:thozha repeat sentence.")
        let env = SameDoc()
        let r = await ObjectiveEngine(env: env, planner: ScriptPlanner(plans: [plan, plan, plan])).run(objective: "do that again", app: "TextEdit")
        // This fixture accepts input but never changes the document. Dispatch
        // acceptance alone must not turn the old value into evidence of success.
        XCTAssertEqual(r.status, .unverified)
        XCTAssertEqual(r.plannerCalls, 1)
        XCTAssertEqual(env.performed, 3)
    }

    final class ChangingDoc: DesktopEnvironment, @unchecked Sendable {
        var text = "old"
        func observe(app: String?) async throws -> Observation {
            Observation(app: "TextEdit", window: "fixture.txt", elements: [
                UIElement(id: "t", role: "textarea", label: "text area", value: text)])
        }
        func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
            if step.action == "type" { text = step.text ?? "" }
            return true
        }
    }
    func testObservedNewTextStillVerifies() async {
        let plan = Plan(steps: [PlanStep(action: "type", target: "text area", text: "new sentence")],
                        completion: "value:new sentence")
        let r = await ObjectiveEngine(env: ChangingDoc(), planner: ScriptPlanner(plans: [plan])).run(objective: "type", app: "TextEdit")
        XCTAssertEqual(r.status, .verified)
    }
    func testUnrelatedActionsOnUnchangedResultStopWithoutBudgetBurn() async {
        let plan = Plan(steps: [PlanStep(action: "key", target: "", text: "cmd+s")], completion: "value:thozha repeat sentence.")
        let r = await ObjectiveEngine(env: SameDoc(), planner: ScriptPlanner(plans: [plan, plan, plan])).run(objective: "save", app: "TextEdit")
        XCTAssertEqual(r.status, .unverified)
        XCTAssertEqual(r.plannerCalls, 1)
    }
}
