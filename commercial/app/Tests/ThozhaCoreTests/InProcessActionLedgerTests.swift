import XCTest
@testable import ThozhaCore

final class InProcessActionLedgerTests: XCTestCase {
    func testCancelBeforeCommitIsDefinitivelyNotExecuted() {
        let l = InProcessActionLedger()
        XCTAssertTrue(l.begin("a", sideEffecting: true))
        XCTAssertEqual(l.cancel("a"), .cancelledBeforeExecution)
        XCTAssertFalse(l.commit("a"), "a cancelled action must never pass the commit boundary")
        XCTAssertEqual(InProcessActionLedger.describe(.cancelledBeforeExecution).status, "cancelled")
    }

    func testCancelAfterCommitNeverClaimsPrevention() {
        let l = InProcessActionLedger()
        l.begin("b", sideEffecting: true); XCTAssertTrue(l.commit("b"))
        XCTAssertEqual(l.cancel("b"), .cancelRequested)
        XCTAssertEqual(l.finish("b", succeeded: true), .completedAfterCancelRequest)
        l.begin("c", sideEffecting: true); _ = l.commit("c"); l.cancel("c")
        XCTAssertEqual(l.finish("c", succeeded: false), .outcomeUncertain)
        XCTAssertNotEqual(InProcessActionLedger.describe(.outcomeUncertain).status, "cancelled")
    }

    func testInterruptedBeforeEffect() {
        let l = InProcessActionLedger()
        l.begin("d", sideEffecting: true); _ = l.commit("d"); l.cancel("d")
        XCTAssertEqual(l.finish("d", succeeded: false, interrupted: true), .interruptedDuringExecution)
    }

    func testBargeInCancelsEverythingStartedEarlierAndIsExactlyOnce() {
        let l = InProcessActionLedger()
        l.begin("e", sideEffecting: true); l.begin("f", sideEffecting: true); _ = l.commit("f")
        let out = l.cancelAll()
        XCTAssertEqual(Set(out.map(\.state)), [.cancelledBeforeExecution, .cancelRequested])
        XCTAssertFalse(l.commit("e"))
        XCTAssertFalse(l.begin("e", sideEffecting: true), "duplicate ids are refused")
        XCTAssertTrue(l.begin("g", sideEffecting: true)); XCTAssertTrue(l.commit("g"), "actions after barge-in run normally")
        XCTAssertEqual(l.finish("g", succeeded: true), .completed)
    }

    func testStatesMatchChromeBrokerSemantics() {
        // Both browser paths share one state enum, so reports are comparable.
        let s: InProcessActionLedger.State = .outcomeUncertain
        XCTAssertEqual(s, BrowserCommandBroker.CommandState.outcomeUncertain)
    }
}
