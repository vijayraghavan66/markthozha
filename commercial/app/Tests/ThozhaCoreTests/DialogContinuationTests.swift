import XCTest
@testable import ThozhaCore

/// App whose "Format > Make Plain Text" raises a confirmation sheet with a default button.
final class DialogApp: DesktopEnvironment, @unchecked Sendable {
    var plain = false, sheet: ModalDialog? = nil, presses: [String] = []
    let sheetTitle: String, sheetButton: String
    init(title: String = "Convert this document to plain text? Formatting will be lost.", button: String = "OK") {
        sheetTitle = title; sheetButton = button
    }
    func observe(app: String?) async throws -> Observation {
        var els = [UIElement(id: "t", role: "textarea", label: "text area", value: "hello")]
        if let s = sheet { els.append(UIElement(id: "b", role: "button", label: s.defaultButton!)) }
        var menus = ["File > Save…": true]
        menus[plain ? "Format > Make Rich Text" : "Format > Make Plain Text"] = true
        return Observation(app: "Doc", window: "Untitled", elements: els, menus: menus, dialog: sheet)
    }
    func perform(_ s: PlanStep, on el: UIElement?, in o: Observation) async throws -> Bool {
        presses.append(s.target)
        if s.target == "Format > Make Plain Text" { sheet = ModalDialog(title: sheetTitle, buttons: ["Cancel", sheetButton], defaultButton: sheetButton) }
        if s.target == sheetButton, sheet != nil { sheet = nil; plain = true }
        return true
    }
}

final class DialogContinuationTests: XCTestCase {
    func testBenignConfirmationResolvedWithoutReplanning() async {
        let app = DialogApp()
        let plan = Plan(steps: [PlanStep(action: "menu", target: "Format > Make Plain Text")],
                        completion: "menu:Format > Make Rich Text")
        let r = await ObjectiveEngine(env: app, planner: ScriptPlanner(plans: [plan])).run(objective: "make plain", app: "Doc")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(r.plannerCalls, 1)
        XCTAssertEqual(app.presses, ["Format > Make Plain Text", "OK"])
    }

    func testRiskyConfirmationNeedsApproval() async {
        let app = DialogApp(title: "“a.txt” already exists. Do you want to replace it?", button: "Replace")
        let plan = Plan(steps: [PlanStep(action: "menu", target: "Format > Make Plain Text")],
                        completion: "menu:Format > Make Rich Text")
        let r = await ObjectiveEngine(env: app, planner: ScriptPlanner(plans: [plan])).run(objective: "x", app: "Doc")
        XCTAssertEqual(r.status, .awaitingApproval)
        XCTAssertFalse(app.presses.contains("Replace"))
    }

    func testPreexistingDialogIsNotAnswered() async {
        let app = DialogApp(); app.sheet = ModalDialog(title: "Old", buttons: ["OK"], defaultButton: "OK")
        let plan = Plan(steps: [PlanStep(action: "fail", target: "")], reason: "stop")
        _ = await ObjectiveEngine(env: app, planner: ScriptPlanner(plans: [plan])).run(objective: "x", app: "Doc")
        XCTAssertFalse(app.presses.contains("OK"))
    }
}
