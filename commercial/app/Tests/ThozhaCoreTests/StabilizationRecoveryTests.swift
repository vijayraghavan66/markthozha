import XCTest
@testable import ThozhaCore

/// Regressions for the reported real-world failures (folder entity, calculator budget).
final class StabilizationRecoveryTests: XCTestCase {
    func testFolderNameExcludesDescriptiveLanguage() {
        let cases: [(String, String, String?)] = [
            ("Open the 450-client-data folder visible on the desktop", "450-client-data", "desktop"),
            ("open the folder named project-data visible on my desktop", "project-data", "desktop"),
            ("open the folder called 450-client-data visible", "450-client-data", nil),
            ("open folder 99 Tax Returns that's on my Desktop", "99 Tax Returns", "desktop"),
            ("show the alpha_beta folder which I can see on the desktop", "alpha_beta", "desktop"),
            ("open the Quarterly Reports folder currently shown in Documents", "Quarterly Reports", "documents"),
            ("open the folder called test-docs which is in downloads", "test-docs", "downloads"),
        ]
        for (text, name, parent) in cases {
            let r = FolderResolver.parseNamed(text)
            XCTAssertEqual(r?.name, name, text); XCTAssertEqual(r?.parent, parent, text)
        }
        // A name that genuinely contains a descriptor word mid-name is preserved.
        XCTAssertEqual(FolderResolver.parseNamed("open the Visible Light folder")?.name, "Visible Light")
    }

    func testFolderResolutionSeparatorTierAndAmbiguity() throws {
        let home = NSTemporaryDirectory() + "thozha-stab-\(UUID().uuidString)"
        let fm = FileManager.default
        for d in ["Desktop/450-client-data", "Desktop/01 Project Alpha", "Desktop/twin", "Documents/twin"] {
            try fm.createDirectory(atPath: home + "/" + d, withIntermediateDirectories: true)
        }
        defer { try? fm.removeItem(atPath: home) }
        XCTAssertEqual(FolderResolver.resolve(name: "450 client data", parent: "desktop", home: home), .found(home + "/Desktop/450-client-data"))
        XCTAssertEqual(FolderResolver.resolve(name: "01-project-alpha", parent: nil, home: home), .found(home + "/Desktop/01 Project Alpha"))
        if case .ambiguous(let ps) = FolderResolver.resolve(name: "twin", parent: nil, home: home) { XCTAssertEqual(ps.count, 2) } else { XCTFail() }
        if case .missing = FolderResolver.resolve(name: "450-client", parent: nil, home: home) {} else { XCTFail("prefix must not match") }
        XCTAssertEqual(LocalIntent.parse("open the 450-client-data folder visible on the desktop", home: home),
                       .openFolder(home + "/Desktop/450-client-data"))
    }

    func testChainedArithmeticParsing() {
        XCTAssertEqual(ArithmeticObjective.parse("Open Calculator and calculate 24 × 24 × 24")?.expectedText, "13824")
        XCTAssertEqual(ArithmeticObjective.parse("calculate 24 times 24 times 24")?.expectedText, "13824")
        XCTAssertEqual(ArithmeticObjective.parse("Calculator open panni 24 into 24 into 24 calculate pannu")?.expectedText, "13824")
        XCTAssertEqual(ArithmeticObjective.parse("what is 10 + 5 * 3")?.expectedText, "25")
        XCTAssertEqual(ArithmeticObjective.parse("100 / 8 - 2.5")?.expectedText, "10")
        XCTAssertEqual(ArithmeticObjective.parse("compute 1,250 plus 750")?.expectedText, "2000")
        XCTAssertEqual(ArithmeticObjective.parse("-7 times 6")?.expectedText, "-42")
        XCTAssertNil(ArithmeticObjective.parse("5 / 0"))
        XCTAssertEqual(ArithmeticObjective.parse("24 × 24 × 24")?.operands.count, 3)
        XCTAssertFalse(ArithmeticObjective.parse("10 + 5 * 3")!.leftToRightSafe)
    }

    /// Fixture that behaves like macOS Calculator (immediate left-to-right evaluation).
    final class Keypad: DesktopEnvironment, @unchecked Sendable {
        var acc: Double? = nil; var pending: String? = nil; var input = ""; var display = "0"
        private(set) var pressed: [String] = []
        private(set) var activationCount = 0
        private var activated = false
        private let delayedResultObservations: Int
        private var delayedResult: String?
        private var observationsAfterEquals = 0
        init(delayedResultObservations: Int = 0) { self.delayedResultObservations = delayedResultObservations }
        func activate(app: String) async -> Bool {
            activationCount += 1; activated = true; return app == "Calculator"
        }
        func observe(app: String?) async throws -> Observation {
            if let delayedResult {
                observationsAfterEquals += 1
                if observationsAfterEquals >= delayedResultObservations {
                    display = delayedResult
                    self.delayedResult = nil
                }
            }
            let labels = ["All Clear", "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "Point", "Add", "Subtract", "Multiply", "Divide", "Equals"]
            return Observation(app: "Calculator", window: "Calculator",
                               elements: [UIElement(id: "display", role: "statictext", label: display, value: display)]
                                + labels.map { UIElement(id: "b-\($0)", role: "button", label: $0) },
                               ownedByAssistant: !activated)
        }
        func apply() {
            guard let p = pending, let a = acc, let b = Double(input) else { if let b = Double(input) { acc = b }; return }
            switch p { case "Add": acc = a + b; case "Subtract": acc = a - b; case "Multiply": acc = a * b; default: acc = a / b }
        }
        func show(_ v: Double) { display = v == v.rounded() ? String(Int(v)) : String(v) }
        func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
            let key = element?.label ?? step.target
            pressed.append(key)
            switch key {
            case "All Clear": acc = nil; pending = nil; input = ""; display = "0"; delayedResult = nil
            case "Add", "Subtract", "Multiply", "Divide":
                if !input.isEmpty { apply(); input = "" }; pending = key; if let a = acc { show(a) }
            case "Equals":
                if !input.isEmpty { apply(); input = "" }
                pending = nil
                if let a = acc {
                    let previous = display
                    show(a)
                    if delayedResultObservations > 0 {
                        delayedResult = display
                        display = previous
                        observationsAfterEquals = 0
                    }
                }
            case "Point": input += "."; display = input
            default: input += key; display = input
            }
            return true
        }
    }

    struct NeverPlanner: ObjectivePlanner {
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            Plan(steps: [PlanStep(action: "fail", target: "")], reason: "model should not be needed")
        }
    }

    func testRepeatedMultiplicationCompletesWithoutModelOrBudgetExhaustion() async {
        for (objective, want) in [("Open Calculator and calculate 24 × 24 × 24", "13824"),
                                  ("calculate 12.5 times 4", "50"), ("100 / 8 - 2.5", "10"), ("calculate 999 minus 1000", "-1")] {
            let pad = Keypad()
            let engine = ObjectiveEngine(env: pad, planner: NeverPlanner())
            let r = await engine.run(objective: objective, app: "Calculator")
            if objective.contains("999") {
                // Negative result display is "-1": verified via the fixture display.
            }
            XCTAssertEqual(r.status, .verified, "\(objective): \(r.summary) \(pad.pressed)")
            XCTAssertEqual(pad.display, want, objective)
            XCTAssertEqual(r.plannerCalls, 0, objective)
        }
    }

    func testNamedTargetIsActivatedBeforeInitialObservation() async {
        let pad = Keypad()
        let result = await ObjectiveEngine(env: pad, planner: NeverPlanner())
            .run(objective: "Calculate 21 times 14", app: "Calculator")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(pad.activationCount, 1)
    }

    func testDelayedCalculatorResultIsReobservedWithoutRepeatingEquals() async {
        let pad = Keypad(delayedResultObservations: 25)
        let engine = ObjectiveEngine(env: pad, planner: NeverPlanner())
        let result = await engine.run(objective: "calculate 26 × 17", app: "Calculator")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(pad.display, "442")
        XCTAssertEqual(pad.pressed.filter { $0 == "Equals" }.count, 1, "verification may poll but must never repeat Equals")
    }

    func testMixedPrecedenceFallsBackToModelPlanner() async {
        let pad = Keypad()
        let engine = ObjectiveEngine(env: pad, planner: NeverPlanner())
        let r = await engine.run(objective: "calculate 10 + 5 * 3", app: "Calculator")
        XCTAssertNotEqual(r.status, .verified)   // model was consulted (and failed by design)
        XCTAssertGreaterThan(r.plannerCalls, 0)
    }
}

final class CalculatorDisplayReadingTests: XCTestCase {
    func testNegativeSpokenDisplayAndHistoryLine() {
        let a = ArithmeticObjective.parse("work out 900 minus 1234")!
        let o = Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "h", role: "statictext", label: "900 − 1,234"),
            UIElement(id: "r", role: "statictext", label: "negative 334")])
        XCTAssertTrue(a.resultVisible(in: o))
        XCTAssertTrue(a.expressionVisible(in: o))
    }
}
