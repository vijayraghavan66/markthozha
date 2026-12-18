import XCTest
@testable import ThozhaCore

final class BrowserReliabilityTests: XCTestCase {
    let now = Date(timeIntervalSince1970: 1_000_000)

    func testTakeoverOnlyForRecentUserGestureOnSameTab() {
        let agent = now.addingTimeInterval(-10)
        XCTAssertTrue(BrowserInteraction.userHasControl(lastUser: now.addingTimeInterval(-0.5), userTab: "t1", tab: "t1", agentAt: agent, now: now))
        XCTAssertFalse(BrowserInteraction.userHasControl(lastUser: now.addingTimeInterval(-3), userTab: "t1", tab: "t1", agentAt: agent, now: now), "old gesture")
        XCTAssertFalse(BrowserInteraction.userHasControl(lastUser: now.addingTimeInterval(-0.5), userTab: "t2", tab: "t1", agentAt: agent, now: now), "other tab")
        XCTAssertFalse(BrowserInteraction.userHasControl(lastUser: nil, userTab: nil, tab: "t1", agentAt: agent, now: now))
    }

    func testAssistantsOwnNativeEventsAreNotTakeover() {
        // A trusted gesture right after the assistant dispatched is its own native event echo.
        let agent = now.addingTimeInterval(-0.4)
        XCTAssertFalse(BrowserInteraction.userHasControl(lastUser: now.addingTimeInterval(-0.3), userTab: "t1", tab: "t1", agentAt: agent, now: now))
    }

    func testUnverifiedSubmitIsNeverRetriedByAnotherMethod() async {
        var calls = 0
        let o = await BrowserInteraction.run(kind: .submit, strategies: [.dom, .native], consequential: true,
                                             execute: { _ in calls += 1; return .done(readback: nil) }, verify: { _ in false })
        XCTAssertEqual(o.status, "unverified"); XCTAssertEqual(calls, 1)
    }

    func testStaleTargetBlocksWithoutFallingThrough() async {
        var calls = 0
        let o = await BrowserInteraction.run(kind: .click, strategies: [.dom, .native, .visual], consequential: false,
                                             execute: { _ in calls += 1; return .blocked("gone") }, verify: { _ in true })
        XCTAssertEqual(o.status, "blocked"); XCTAssertEqual(calls, 1)
    }

    func testHarmlessClickFallsBackThenVerifies() async {
        var seen: [BrowserInteraction.Strategy] = []
        let o = await BrowserInteraction.run(kind: .click, strategies: [.dom, .native], consequential: false,
                                             execute: { s in seen.append(s); return .done(readback: nil) }, verify: { s in s == .native })
        XCTAssertEqual(o.status, "verified"); XCTAssertEqual(seen, [.dom, .native])
    }

    func testCustomSliderAndComboboxParse() {
        guard case .success(let s) = BrowserInteraction.parse(["kind": "slider", "element": "e4", "number": 30]) else { return XCTFail() }
        XCTAssertEqual(s.kind, .slider)
        guard case .success(let c) = BrowserInteraction.parse(["kind": "select_option", "element": "e5", "value": "Blue"]) else { return XCTFail() }
        XCTAssertEqual(c.value, "Blue")
    }
}
