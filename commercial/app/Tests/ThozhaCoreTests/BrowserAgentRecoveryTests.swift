import XCTest
@testable import ThozhaCore

final class BrowserAgentRecoveryTests: XCTestCase {
    func testDecisionMadeWhilePausedIsDiscarded() {
        XCTAssertEqual(BrowserAgentRecovery.decide(paused: true, cancelled: false, consequential: true, done: [], host: "a.com", label: "Buy"), .discardPaused)
    }

    func testCancelWinsOverPause() {
        XCTAssertEqual(BrowserAgentRecovery.decide(paused: true, cancelled: true, consequential: false, done: [], host: "", label: ""), .stopCancelled)
    }

    func testConsequentialActionNotRepeatedAfterResumeCaseInsensitive() {
        let done = [BrowserAgentRecovery.key(host: "Shop.com", label: "Place Order")]
        XCTAssertEqual(BrowserAgentRecovery.decide(paused: false, cancelled: false, consequential: true, done: done, host: "shop.com", label: "place order"), .skipAlreadyDone)
        XCTAssertEqual(BrowserAgentRecovery.decide(paused: false, cancelled: false, consequential: true, done: done, host: "other.com", label: "place order"), .execute)
        XCTAssertEqual(BrowserAgentRecovery.decide(paused: false, cancelled: false, consequential: false, done: done, host: "shop.com", label: "place order"), .execute, "non-consequential reads may repeat")
    }

    func testStallStopsAfterLimitAndResumeResets() {
        var t = BrowserAgentRecovery.StallTracker(limit: 3)
        XCTAssertEqual(t.record("u|10|4"), .execute)
        XCTAssertEqual(t.record("u|10|4"), .execute)
        XCTAssertEqual(t.record("u|10|4"), .execute)
        t.resetAfterResume()
        XCTAssertEqual(t.record("u|10|4"), .execute, "an unchanged page across a pause is not a stall")
        XCTAssertEqual(t.record("u|10|4"), .execute)
        XCTAssertEqual(t.record("u|10|4"), .execute)
        XCTAssertEqual(t.record("u|10|4"), .stopStalled)
    }

    func testChangingPageNeverStalls() {
        var t = BrowserAgentRecovery.StallTracker()
        for i in 0..<20 { XCTAssertEqual(t.record("u|\(i)|4"), .execute) }
    }

    /// Simulated interrupted run: checkpoint persisted before dispatch survives a restart and blocks the repeat.
    func testCheckpointRoundTripBlocksRepeatAcrossRestart() throws {
        struct CP: Codable { var done: [String] }
        let cp = CP(done: [BrowserAgentRecovery.key(host: "bank.example", label: "Transfer")])
        let restored = try JSONDecoder().decode(CP.self, from: JSONEncoder().encode(cp))
        XCTAssertEqual(BrowserAgentRecovery.decide(paused: false, cancelled: false, consequential: true, done: restored.done, host: "bank.example", label: "Transfer"), .skipAlreadyDone)
    }
}
