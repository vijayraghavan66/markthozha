import XCTest
@testable import ThozhaCore

final class ArithmeticObjectiveTests: XCTestCase {
    func testParsesNaturalArithmeticWithoutEvaluatingCode() {
        XCTAssertEqual(ArithmeticObjective.parse("multiply 24 by 17")?.expectedText, "408")
        XCTAssertEqual(ArithmeticObjective.parse("Can you calculate 36 times 19 in Calculator?")?.expectedText, "684")
        XCTAssertEqual(ArithmeticObjective.parse("calculate 25 into 16")?.expectedText, "400")
        XCTAssertEqual(ArithmeticObjective.parse("add 14 and 5")?.expectedText, "19")
        XCTAssertEqual(ArithmeticObjective.parse("subtract 5 from 14")?.expectedText, "9")
        XCTAssertEqual(ArithmeticObjective.parse("divide 84 by 2")?.expectedText, "42")
    }

    func testRejectsDivisionByZeroAndOutOfBudgetNumbers() {
        XCTAssertNil(ArithmeticObjective.parse("calculate 12 divided by 0"))
        XCTAssertNil(ArithmeticObjective.parse("calculate 999999999999999 times 2"))
    }

    func testKeypadFastPathDoesNotCompleteCompoundArithmeticObjectivesEarly() {
        XCTAssertTrue(ArithmeticObjective.isStandaloneRequest(
            "Open Calculator and calculate 21 times 14, verify the result, and leave the app open"))
        XCTAssertFalse(ArithmeticObjective.isStandaloneRequest(
            "Use Calculator to calculate 18 times 23 and verify 414. Then use TextEdit to create a new document, save it, and verify its contents."))
    }

    func testExpressionIsNotAcceptedAsDisplayedResult() {
        let objective = ArithmeticObjective.parse("multiply 24 by 17")!
        let expression = Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "display", role: "textfield", label: "24 × 17", value: "24 × 17")
        ])
        let result = Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "result", role: "statictext", label: "408")
        ])
        XCTAssertFalse(objective.resultVisible(in: expression))
        XCTAssertTrue(objective.expressionVisible(in: expression))
        XCTAssertTrue(objective.resultVisible(in: result))
    }

    func testCompoundArithmeticCannotUseKeypadFastPathOrValueOnlyCompletion() {
        let request = "Use Calculator to calculate 18 times 23 and verify 414. Then use TextEdit to create a document, save it, and verify its contents."
        XCTAssertFalse(ArithmeticObjective.isStandaloneRequest(request))
        let observation = Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "display", role: "statictext", label: "414", value: "414")
        ])
        XCTAssertNotNil(ObjectiveEngine.incompleteObjectiveReason(
            objective: request, proof: "value:414", obs: observation, trace: []))
    }

    func testArithmeticPlannerEvaluatesAndVerifiesDisplayedResult() async {
        final class CalculatorFixture: DesktopEnvironment, @unchecked Sendable {
            private var lhs: Double = 0
            private var input = ""
            private var expression = ""
            private var display = "0"
            private var operationPending = false
            private(set) var pressed: [String] = []

            func observe(app: String?) async throws -> Observation {
                let labels = ["All Clear", "2", "4", "1", "7", "Multiply", "Equals"]
                return Observation(app: "Calculator", window: "Calculator",
                    elements: [UIElement(id: "display", role: "textfield", label: display, value: display)]
                        + labels.map { UIElement(id: "button-\($0)", role: "button", label: $0) })
            }

            func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
                let key = element?.label ?? step.target
                pressed.append(key)
                switch key {
                case "All Clear": lhs = 0; input = ""; expression = ""; display = "0"; operationPending = false
                case "Multiply": lhs = Double(input) ?? 0; input = ""; operationPending = true; expression = "\(Int(lhs)) ×"
                case "Equals":
                    guard operationPending else { return false }
                    let result = lhs * (Double(input) ?? 0); input = String(Int(result)); display = input; operationPending = false
                case "2", "4", "1", "7": input += key; display = operationPending ? "\(expression) \(input)" : input
                default: return false
                }
                if operationPending { display = "\(expression) \(input)" }
                else if !input.isEmpty { display = input }
                return true
            }
        }

        let arithmetic = ArithmeticObjective.parse("multiply 24 by 17")!
        let calculator = CalculatorFixture()
        let engine = ObjectiveEngine(env: calculator, planner: ArithmeticAppPlanner(arithmetic: arithmetic))
        let result = await engine.run(objective: "Open Calculator and multiply 24 by 17", app: "Calculator")

        XCTAssertEqual(result.status, .verified)
        XCTAssertEqual(result.plannerCalls, 0)   // deterministic keypad plan, no model round
        XCTAssertTrue(calculator.pressed.contains("Equals"))
        XCTAssertTrue(result.summary.contains("408"), result.summary)
    }

    func testObjectiveEngineDoesNotAcceptExpressionAsArithmeticCompletion() async {
        struct Planner: ObjectivePlanner {
            func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
                Plan(steps: [PlanStep(action: "press", target: "2"), PlanStep(action: "done", target: "")],
                     completion: "value:24 × 17")
            }
        }
        final class ExpressionFixture: DesktopEnvironment, @unchecked Sendable {
            func observe(app: String?) async throws -> Observation {
                Observation(app: "Calculator", window: "Calculator", elements: [
                    UIElement(id: "display", role: "textfield", label: "24 × 17", value: "24 × 17"),
                    UIElement(id: "two", role: "button", label: "2")
                ])
            }
            func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool { true }
        }
        let engine = ObjectiveEngine(env: ExpressionFixture(), planner: Planner())
        engine.maxPlannerCalls = 2
        let result = await engine.run(objective: "multiply 24 by 17", app: "Calculator")
        XCTAssertNotEqual(result.status, .verified)
        XCTAssertFalse(result.summary.hasPrefix("Completed"), result.summary)
    }

    func testObjectiveEngineEvaluatesAnObservedExpressionBeforeAcceptingDone() async {
        struct Planner: ObjectivePlanner {
            func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
                Plan(steps: [PlanStep(action: "done", target: "")], completion: "value:24 × 17")
            }
        }
        final class ExpressionFixture: DesktopEnvironment, @unchecked Sendable {
            private(set) var pressed: [String] = []
            private var display = "24 × 17"
            func observe(app: String?) async throws -> Observation {
                Observation(app: "Calculator", window: "Calculator", elements: [
                    UIElement(id: "display", role: "textfield", label: display, value: display),
                    UIElement(id: "equals", role: "button", label: "Equals")
                ])
            }
            func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
                pressed.append(step.target); display = "408"; return true
            }
        }
        let app = ExpressionFixture()
        let engine = ObjectiveEngine(env: app, planner: Planner())
        let result = await engine.run(objective: "multiply 24 by 17", app: "Calculator")
        XCTAssertEqual(result.status, .verified)
        XCTAssertEqual(app.pressed, ["Equals"])
        XCTAssertTrue(result.summary.contains("408"))
    }

    func testCompoundArithmeticCompletesKeypadSubtaskThenPlansTheRemainingAppAction() async {
        final class CalculatorAndNotes: DesktopEnvironment, @unchecked Sendable {
            private(set) var front = "Calculator"
            private(set) var display = "0"
            private var input = ""
            private var lhs = 0.0

            func observe(app: String?) async throws -> Observation {
                let target = app ?? front
                guard target.localizedCaseInsensitiveContains("Calculator") else {
                    return Observation(app: "Notes", window: "Notes", elements: [])
                }
                let buttons = ["All Clear", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "Multiply", "Equals"]
                    .map { UIElement(id: "button-\($0)", role: "button", label: $0) }
                return Observation(app: "Calculator", window: "Calculator",
                                   elements: [UIElement(id: "display", role: "statictext", label: display, value: display)] + buttons)
            }

            func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
                if step.action == "open_app" { front = step.target; return true }
                guard step.action == "press" else { return false }
                let label = element?.label ?? step.target
                switch label {
                case "All Clear": input = ""; lhs = 0; display = "0"
                case "0", "1", "2", "3", "4", "5", "6", "7", "8", "9":
                    input += label; display = input
                case "Multiply": lhs = Double(input) ?? 0; input = ""
                case "Equals":
                    display = String(Int(lhs * (Double(input) ?? 0))); input = display
                default: return false
                }
                return true
            }
        }

        final class ContinuationPlanner: ObjectivePlanner, @unchecked Sendable {
            private(set) var calls = 0
            private(set) var sawVerifiedCalculation = false

            func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
                calls += 1
                sawVerifiedCalculation = sawVerifiedCalculation || trace.contains {
                    $0.step.action == "press" && $0.step.target.contains("Equals") && $0.outcome == .verified
                }
                if observation.app == "Calculator" {
                    return Plan(steps: [PlanStep(action: "open_app", target: "Notes")], completion: nil, reason: nil)
                }
                return Plan(steps: [PlanStep(action: "done", target: "")], completion: "window:Notes", reason: nil)
            }
        }

        let environment = CalculatorAndNotes()
        let planner = ContinuationPlanner()
        let result = await ObjectiveEngine(env: environment, planner: planner).run(
            objective: "Use Calculator to calculate 18 times 23 and verify 414, then open Notes.",
            app: "Calculator")

        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(environment.display, "414")
        XCTAssertEqual(environment.front, "Notes")
        XCTAssertEqual(planner.calls, 2)
        XCTAssertTrue(planner.sawVerifiedCalculation)
    }
}
