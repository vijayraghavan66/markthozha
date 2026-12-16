import XCTest
@testable import ThozhaCore

final class BackgroundObjectivePolicyTests: XCTestCase {
    func testShortConversationalRequestsStayInTheCurrentTurn() {
        XCTAssertFalse(BackgroundObjectivePolicy.requiresBackgroundWork("Tell a joke in Tanglish"))
        XCTAssertFalse(BackgroundObjectivePolicy.requiresBackgroundWork("Tell a short joke about Prasad in Tanglish"))
        XCTAssertFalse(BackgroundObjectivePolicy.requiresBackgroundWork("What does research mean?"))
        XCTAssertFalse(BackgroundObjectivePolicy.requiresBackgroundWork("Tell me a comprehensive joke"))
        XCTAssertFalse(BackgroundObjectivePolicy.requiresBackgroundWork("What is two plus two?"))
        XCTAssertFalse(BackgroundObjectivePolicy.requiresBackgroundWork("Translate good morning into Tamil"))
    }

    func testSustainedResearchAndExplicitDeliverablesCanRunInBackground() {
        XCTAssertTrue(BackgroundObjectivePolicy.requiresBackgroundWork("Research the best way to back up my Mac"))
        XCTAssertTrue(BackgroundObjectivePolicy.requiresBackgroundWork("Compare three providers and prepare a report with citations"))
        XCTAssertTrue(BackgroundObjectivePolicy.requiresBackgroundWork("Write a comprehensive setup document"))
    }

    func testOriginatingRequestPreventsModelParaphraseFromDroppingBackgroundScope() {
        XCTAssertTrue(BackgroundObjectivePolicy.requiresBackgroundWork(
            "Summarize the evidence", originatingRequest: "Research three products and write a comparison report"))
    }
}
