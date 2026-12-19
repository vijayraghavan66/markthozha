import XCTest
@testable import ThozhaCore

final class PartialExecutionTests: XCTestCase {
    func testCleanCancelStaysCancelled() {
        XCTAssertNil(PartialExecution.cancelled([]))
        XCTAssertEqual(PartialExecution.annotate("No planner", executed: []), "No planner")
    }

    func testCancelAfterStepsIsReportedAsPartial() {
        let m = PartialExecution.cancelled(["New Document", "Type text"])
        XCTAssertNotNil(m)
        XCTAssertTrue(m!.contains("2 steps had already run"))
        XCTAssertTrue(m!.contains("not undone"))
    }

    func testBlockedAfterStepsMentionsRemainingChanges() {
        let m = PartialExecution.annotate("Save dialog did not appear.", executed: ["Type text"])
        XCTAssertTrue(m.hasPrefix("Save dialog did not appear."))
        XCTAssertTrue(m.contains("1 step had already run"))
    }
}
