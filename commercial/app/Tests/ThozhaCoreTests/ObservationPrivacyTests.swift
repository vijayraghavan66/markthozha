import XCTest
@testable import ThozhaAX

/// P0 privacy: provider-bound observation contains only request-relevant, non-sensitive context.
/// Fixtures are synthetic; no real tabs are read.
final class ObservationPrivacyTests: XCTestCase {
    func fixture() -> DesktopSnapshot {
        var s = DesktopSnapshot()
        s.activeApp = "Dia"; s.runningApps = ["Dia", "Slack", "Notes"]
        s.windows = [.init(title: "ChatGPT", focused: true), .init(title: "Quarterly roadmap", focused: false)]
        s.selectedText = "sk-abcdefghijklmnopqrstuvwxyz123456"
        s.browsers = [.init(app: "Dia", tabs: [
            .init(index: 1, title: "ChatGPT", url: "https://chatgpt.com/", active: false),
            .init(index: 2, title: "Acme internal wiki", url: "https://wiki.acme.corp/page", active: true),
            .init(index: 3, title: "PR #42 secret project", url: "https://github.com/orgs/acme/x", active: false),
            .init(index: 4, title: "Wikipedia", url: "https://en.wikipedia.org/", active: false),
        ], error: nil)]
        return s
    }

    func testRelevantTabOnly() {
        let s = fixture().scoped(to: "is ChatGPT open in Dia?")
        let tabs = s.browsers.flatMap(\.tabs).map(\.title)
        XCTAssertEqual(tabs, ["ChatGPT"])
        XCTAssertEqual(s.browsers.first?.omittedCount, 3)
        XCTAssertFalse(s.promptSummary.contains("acme"))
        XCTAssertFalse(s.promptSummary.contains("Wikipedia"))
        XCTAssertTrue(s.promptSummary.contains("relevant only"))
    }

    func testSensitiveActiveTabNeverSentEvenWhenAskedForActive() {
        let s = fixture().scoped(to: "what is the active tab in Dia")
        XCTAssertFalse(s.promptSummary.contains("wiki.acme.corp"))
    }

    func testBroadStillExcludesSensitive() {
        let s = fixture().scoped(to: "list all my tabs", broad: true)
        let urls = s.browsers.flatMap(\.tabs).map(\.url)
        XCTAssertTrue(urls.contains("https://en.wikipedia.org/"))
        XCTAssertFalse(urls.contains { $0.contains("acme") })
    }

    func testSecretSelectionAndSensitiveAppsDropped() {
        let s = fixture().scoped(to: "explain this selected text")
        XCTAssertNil(s.selectedText)
        XCTAssertFalse(s.runningApps.contains("Slack"))
    }

    func testUnrelatedRequestSendsNoBrowsersOrBackgroundWindows() {
        let s = fixture().scoped(to: "what's 2 plus 2")
        XCTAssertTrue(s.browsers.isEmpty)
        XCTAssertEqual(s.windows.map(\.title), ["ChatGPT"])
    }
}
