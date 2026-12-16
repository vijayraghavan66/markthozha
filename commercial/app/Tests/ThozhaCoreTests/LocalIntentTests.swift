import XCTest
@testable import ThozhaCore

/// Calculator-like fake: display starts at a prior result; "AC" clears; digits/ops append; "=" evaluates.
final class FakeCalc: DesktopEnvironment, @unchecked Sendable {
    var display: String
    var expr = ""
    init(display: String) { self.display = display }
    func observe(app: String?) async throws -> Observation {
        Observation(app: "Calculator", window: "Calculator", elements: [
            UIElement(id: "d", role: "statictext", label: display, value: display),
            UIElement(id: "ac", role: "button", label: "AC"), UIElement(id: "eq", role: "button", label: "="),
            UIElement(id: "x", role: "button", label: "×")] + (0...9).map { UIElement(id: "n\($0)", role: "button", label: "\($0)") })
    }
    func perform(_ s: PlanStep, on el: UIElement?, in o: Observation) async throws -> Bool {
        switch s.target {
        case "AC": expr = ""; display = "0"
        case "=": let p = expr.split(separator: "×").compactMap { Int($0) }; display = p.count == 2 ? "\(p[0] * p[1])" : display; expr = ""
        default: expr += s.target; display = String(expr.split(separator: "×").last ?? "")
        }
        return true
    }
}

final class RepeatVerificationTests: XCTestCase {
    let calc = Plan(steps: ["AC", "2", "4", "×", "1", "7", "="].map { PlanStep(action: "press", target: $0) } + [PlanStep(action: "done", target: "")],
                    completion: "value:408")

    func testRepeatedObjectiveThatRanIsVerified() async {
        // 408 already shown from a previous run; we clear and recompute → genuinely done again.
        let e = ObjectiveEngine(env: FakeCalc(display: "408"), planner: ScriptPlanner(plans: [calc]))
        let r = await e.run(objective: "24 × 17", app: "Calculator")
        XCTAssertEqual(r.status, .verified, r.summary)
    }

    func testUnchangedPreexistingResultWithoutActionIsNotProofOfAction() async {
        // Planner acts but never clears: 408 never disappears → stays unverified (stale guard).
        let noop = Plan(steps: [PlanStep(action: "press", target: "="), PlanStep(action: "done", target: "")], completion: "value:408")
        let e = ObjectiveEngine(env: FakeCalc(display: "408"), planner: ScriptPlanner(plans: [noop]))
        let r = await e.run(objective: "24 × 17", app: "Calculator")
        XCTAssertNotEqual(r.status, .verified, r.summary)
    }
}

final class LocalIntentTests: XCTestCase {
    func known(_ s: String) -> String? { ["calculator": "Calculator", "finder": "Finder", "textedit": "TextEdit", "notes": "Notes"][s] }
    func p(_ s: String) -> LocalAction? { LocalIntent.parse(s, home: "/Users/u", knownApp: known) }

    func testCompoundBrowserNavigation() {
        XCTAssertEqual(p("Open Safari and go to YouTube"), .openURL(URL(string: "https://www.youtube.com")!, browser: "Safari", newTab: false))
        XCTAssertEqual(p("open google in chrome"), .openURL(URL(string: "https://www.google.com")!, browser: "Google Chrome", newTab: false))
        XCTAssertEqual(p("go to github.com"), .openURL(URL(string: "https://github.com")!, browser: nil, newTab: false))
    }
    func testNewTabURLUsesTheVerifiedLocalBrowserFastPath() {
        XCTAssertEqual(p("open https://example.com/docs in a new tab"),
                       .openURL(URL(string: "https://example.com/docs")!, browser: nil, newTab: true))
        XCTAssertEqual(p("open ChatGPT in Google Chrome in a new tab"),
                       .openURL(URL(string: "https://chatgpt.com")!, browser: "Google Chrome", newTab: true))
        XCTAssertNil(p("open unsafe file:///etc/passwd in a new tab"))
    }
    func testExplicitExtensionNewTabDoesNotNeedCurrentPageObservation() {
        let request = "In Dia, use the Thozha companion to open http://127.0.0.1:18766/ in a new tab. Do not inspect existing tabs."
        XCTAssertEqual(LocalIntent.explicitNewTabURL(in: request)?.absoluteString, "http://127.0.0.1:18766/")
        XCTAssertNil(LocalIntent.explicitNewTabURL(in: "Open https://example.com in a new tab, then click Submit"))
        XCTAssertNil(LocalIntent.explicitNewTabURL(in: "Open https://example.com in a new tab and click Submit"))
        XCTAssertNil(LocalIntent.explicitNewTabURL(in: "Open https://user:secret@example.com in a new tab"))
    }
    func testSearchAndTabs() {
        XCTAssertEqual(p("search for lofi music on youtube"), .search(query: "lofi music", site: "youtube", browser: nil))
        XCTAssertEqual(p("search youtube for tamil songs"), .search(query: "tamil songs", site: "youtube", browser: nil))
        XCTAssertEqual(p("open a new tab"), .newTab(browser: nil))
        XCTAssertEqual(p("go back"), .back(browser: nil))
        XCTAssertEqual(p("switch to the previous tab"), .switchTab(offset: -1, browser: nil))
        XCTAssertEqual(p("close this tab"), .closeTab(browser: nil))
    }
    func testAppsAndFolders() {
        XCTAssertEqual(p("Open Downloads in Finder"), .openFolder("/Users/u/Downloads"))
        XCTAssertEqual(p("open calculator"), .openApp("Calculator"))
        XCTAssertEqual(p("Open Calculator and calculate 24 times 17"), .openAppThen("Calculator", rest: "calculate 24 times 17"))
        XCTAssertEqual(p("open safari"), .openApp("Safari"))
    }
    func testCompoundOpenTaskHistoryNamesOnlyTheCompletedLaunchSubstep() throws {
        let objective = "Open Calculator and calculate 26 times 17"
        let action = try XCTUnwrap(p(objective))
        XCTAssertEqual(LocalIntent.completedLocalStepTitle(for: action, originalObjective: objective), "Open Calculator")
        XCTAssertEqual(LocalIntent.completedLocalStepTitle(for: p("open Notes")!, originalObjective: "open Notes"), "open Notes")
    }
    func testUnclearRequestsGoToTheModel() {
        XCTAssertNil(p("hello"))
        XCTAssertNil(p("make the text bold"))
        XCTAssertNil(p("open the other one"))
        XCTAssertNil(p("what's the weather like"))
    }
    func testSearchURLEncoding() {
        XCTAssertEqual(LocalIntent.searchURL(query: "a&b c", site: "youtube")?.absoluteString,
                       "https://www.youtube.com/results?search_query=a%26b%20c")
    }
    func testPreservesCaseSensitiveNavigationAndSearch() {
        XCTAssertEqual(p("Open https://example.com/CaseSensitive?token=AbC in Safari"),
                       .openURL(URL(string: "https://example.com/CaseSensitive?token=AbC")!, browser: "Safari", newTab: false))
        XCTAssertEqual(p("Search YouTube for SwiftUI on macOS"), .search(query: "SwiftUI on macOS", site: "youtube", browser: nil))
    }
    func testDoesNotDiscardAdditionalCommandsOrInventSites() {
        XCTAssertNil(p("close this tab and open Safari"))
        XCTAssertNil(p("open a new tab in Chrome and go to GitHub"))
        XCTAssertNil(p("search for cats and then close the tab"))
        XCTAssertNil(p("open unknownexample in Safari"))
        XCTAssertNil(LocalIntent.url(from: "https://user:secret@example.com"))
        XCTAssertEqual(p("open a new tab in Google Chrome"), .newTab(browser: "Google Chrome"))
    }

    func testDiaAndExistingTabFocus() {
        XCTAssertEqual(p("switch to the ChatGPT tab in Dia"), .focusTab(query: "chatgpt", browser: "Dia"))
        XCTAssertEqual(p("go to my existing youtube tab"), .focusTab(query: "youtube", browser: nil))
        XCTAssertEqual(p("switch to the previous tab"), .switchTab(offset: -1, browser: nil))
        XCTAssertEqual(p("open a new tab in dia"), .newTab(browser: "Dia"))
    }
}
