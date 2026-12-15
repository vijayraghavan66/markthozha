import XCTest
@testable import ThozhaCore

/// Generic document-content postconditions and inference-efficiency guards.
final class ContentPostconditionTests: XCTestCase {
    private func fail(_ o: String, _ before: String?, _ after: String) -> String? {
        ObjectiveEngine.contentPostconditionFailure(objective: o, before: before, after: after)
    }

    // The uppercase_line false success: file changed, but not as requested.
    func testUppercaseLineRequiresTransformedLine() {
        let o = "Make the first line of notes.txt uppercase and save it."
        XCTAssertNotNil(fail(o, "alpha beta\nsecond\n", "alpha beta\nsecond\nextra\n"))
        XCTAssertNotNil(fail(o, "alpha beta\nsecond\n", "Alpha beta\nsecond\n"))
        XCTAssertNil(fail(o, "alpha beta\nsecond\n", "ALPHA BETA\nsecond\n"))
    }

    func testUppercaseLineMustNotChangeOtherLines() {
        let o = "uppercase the first line"
        XCTAssertNotNil(fail(o, "one\ntwo\n", "ONE\nTWO\n"))
        XCTAssertNotNil(fail(o, "one\ntwo\n", "ONE\n"))
    }

    func testNumberedAndLastLineCase() {
        XCTAssertNil(fail("convert line 2 to uppercase", "a\nb\nc", "a\nB\nc"))
        XCTAssertNotNil(fail("convert line 2 to uppercase", "a\nb\nc", "A\nb\nc"))
        XCTAssertNil(fail("make the last line lowercase", "A\nB", "A\nb"))
    }

    func testWholeDocumentCase() {
        XCTAssertNil(fail("convert all the text to uppercase", "hi there", "HI THERE"))
        XCTAssertNotNil(fail("convert all the text to uppercase", "hi there", "HI there"))
    }

    func testAppendRequiresTextAtEndAndPreservesOriginal() {
        let o = "Append \"done today\" at the end of the file"
        XCTAssertNil(fail(o, "list\n", "list\ndone today\n"))
        XCTAssertNotNil(fail(o, "list\n", "done today\nlist\n"))
        XCTAssertNotNil(fail(o, "list\n", "done today\n"))
        XCTAssertNotNil(fail(o, "list\n", "list\n"))
    }

    func testRemovalRequiresAbsence() {
        XCTAssertNotNil(fail("delete the word draft from the file", "a draft note", "a draft note."))
        XCTAssertNil(fail("delete the word draft from the file", "a draft note", "a note"))
    }

    func testNoCheckableIntentIsNotBlocked() {
        XCTAssertNil(fail("save the document", "x", "y"))
        XCTAssertNil(fail("delete it", "x", "x"))
    }

    func testObservationReuseOnlyWithoutInterveningAction() {
        let t = Date()
        XCTAssertTrue(ObjectiveEngine.canReuseObservation(takenAt: t, lastActionAt: t.addingTimeInterval(-1), now: t.addingTimeInterval(0.5)))
        XCTAssertFalse(ObjectiveEngine.canReuseObservation(takenAt: t, lastActionAt: t.addingTimeInterval(0.1), now: t.addingTimeInterval(0.5)))
        XCTAssertFalse(ObjectiveEngine.canReuseObservation(takenAt: t, lastActionAt: nil, now: t.addingTimeInterval(5)))
    }

    func testAdaptivePlannerBudgetIsBoundedAndProgressGated() {
        XCTAssertEqual(ObjectiveEngine.adaptivePlannerLimit(current: 6, base: 6, plannerCalls: 6, verifiedThisRound: 1, consecutiveFailures: 0), 7)
        XCTAssertEqual(ObjectiveEngine.adaptivePlannerLimit(current: 6, base: 6, plannerCalls: 6, verifiedThisRound: 0, consecutiveFailures: 0), 6)
        XCTAssertEqual(ObjectiveEngine.adaptivePlannerLimit(current: 6, base: 6, plannerCalls: 6, verifiedThisRound: 2, consecutiveFailures: 1), 6)
        XCTAssertEqual(ObjectiveEngine.adaptivePlannerLimit(current: 12, base: 6, plannerCalls: 12, verifiedThisRound: 3, consecutiveFailures: 0), 12)
        XCTAssertEqual(ObjectiveEngine.adaptivePlannerLimit(current: 6, base: 6, plannerCalls: 2, verifiedThisRound: 1, consecutiveFailures: 0), 6)
    }
}
