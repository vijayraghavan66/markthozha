import XCTest
@testable import ThozhaCore
@testable import ThozhaAX

/// Regression tests for the three human-acceptance failures at dc6d92a.
final class AcceptanceFailureTests: XCTestCase {
    // 1. Screen description: Gemini 3.x rejects thinkingBudget 0 (HTTP 400 in the installed app).
    func testGemini3NeverSendsZeroThinkingBudget() {
        for e in ["minimal", "low", "medium", "high"] {
            let c = GeminiProvider.thinkingConfig(model: "gemini-3.5-flash-lite", effort: e)
            XCTAssertGreaterThanOrEqual(c["thinkingBudget"] as? Int ?? 0, 512, e)
        }
        XCTAssertEqual(GeminiProvider.thinkingConfig(model: "gemini-2.5-flash", effort: "minimal")["thinkingBudget"] as? Int, 0)
    }

    func testVisionBoxParsing() {
        XCTAssertEqual(GeminiProvider.parseBox(#"{"found":true,"label":"Accept","box_2d":[100,200,150,300]}"#)?.box, [100, 200, 150, 300])
        XCTAssertNil(GeminiProvider.parseBox(#"{"found":false,"reason":"ambiguous"}"#))
        XCTAssertNil(GeminiProvider.parseBox(#"{"found":true,"box_2d":[150,200,100,300]}"#))
        XCTAssertNil(GeminiProvider.parseBox(#"{"found":true,"box_2d":[0,0,2000,10]}"#))
        let p = DesktopClick.point(box: [0, 0, 1000, 1000], in: CGRect(x: 100, y: 50, width: 800, height: 600))
        XCTAssertEqual(p, CGPoint(x: 500, y: 350))
    }

    // 2. Tab switching: model-written references must still find the tab.
    let fixture = [
        BrowserTab(index: 1, title: "Example Domain", url: "https://example.com/", active: true),
        BrowserTab(index: 2, title: "ChatGPT", url: "https://chatgpt.com/c/abc", active: false),
        BrowserTab(index: 3, title: "Wikipedia, the free encyclopedia", url: "https://www.wikipedia.org/", active: false),
    ]
    func testFocusTabMatchesNaturalReferences() {
        for q in ["chatgpt", "ChatGPT", "the ChatGPT tab", "ChatGPT in Dia", "chat.openai.com", "chatgpt.com", "open ChatGPT tab", "Chat GPT"] {
            XCTAssertEqual(BrowserController.match(q, in: fixture)?.index, 2, q)
        }
        XCTAssertEqual(BrowserController.match("wikipedia", in: fixture)?.index, 3)
        XCTAssertNil(BrowserController.match("github", in: fixture))
        XCTAssertNil(BrowserController.match("the tab", in: fixture))
    }

    func testLocalSwitchWithoutTabWord() {
        XCTAssertEqual(LocalIntent.parse("switch to chatgpt in dia"), .focusTab(query: "chatgpt", browser: "Dia"))
        XCTAssertEqual(LocalIntent.parse("switch to the ChatGPT tab"), .focusTab(query: "chatgpt", browser: nil))
        XCTAssertNil(LocalIntent.parse("switch to dark mode"))
    }

    // 3. Clicking: unique semantic match, ambiguity is refused.
    func testClickMatching() {
        let f: [Double] = [10, 10, 80, 20]
        let obs = Observation(app: "X", window: "W", elements: [
            UIElement(id: "1", role: "button", label: "Accept Changes", frame: f),
            UIElement(id: "2", role: "statictext", label: "Accept Changes to file", frame: [10, 40, 80, 20]),
            UIElement(id: "3", role: "button", label: "Save", frame: [10, 70, 80, 20]),
            UIElement(id: "4", role: "button", label: "Save", frame: [10, 100, 80, 20]),
            UIElement(id: "5", role: "button", label: "Hidden", enabled: false, frame: f),
        ], menus: [:], checkedMenus: [], ownedByAssistant: false)
        XCTAssertEqual(DesktopClick.match("accept changes button", in: obs), .unique(obs.elements[0]))
        if case .ambiguous(let c) = DesktopClick.match("Save", in: obs) { XCTAssertEqual(c.count, 2) } else { XCTFail() }
        XCTAssertEqual(DesktopClick.match("Hidden", in: obs), .none)
        XCTAssertEqual(DesktopClick.match("Delete", in: obs), .none)
    }
}
