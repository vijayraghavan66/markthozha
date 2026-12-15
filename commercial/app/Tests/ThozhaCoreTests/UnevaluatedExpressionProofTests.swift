import XCTest
@testable import ThozhaCore

/// Regression: the planner claimed completion with `statictext:17 × 23` (an
/// unevaluated expression) and the engine reported Verified.
final class UnevaluatedExpressionProofTests: XCTestCase {
    let obs = Observation(app: "Calculator", window: "Calculator", elements: [])

    func testExpressionProofIsIncomplete() {
        for p in ["statictext:17 × 23", "value:17 × 23", "value:12+4", "value:9 ÷ 3", "value:8 - 2"] {
            XCTAssertNotNil(ObjectiveEngine.incompleteObjectiveReason(objective: "work out the area", proof: p, obs: obs, trace: []), p)
        }
    }

    func testResultsAndOrdinaryTextAreNotFlagged() {
        for p in ["value:391", "statictext \"391\"", "value:-5", "window:untitled 32", "value:2026-12-15", "file:/tmp/a-b.txt"] {
            XCTAssertNil(ObjectiveEngine.incompleteObjectiveReason(objective: "work out the area", proof: p, obs: obs, trace: []), p)
        }
    }

    /// Regression (held-out run): "rename the file" was reported Verified after merely
    /// navigating to the folder (`window:box-…`) without typing a new name.
    func testRenameWithoutTypedNameIsIncomplete() {
        let nav = TraceEntry(step: PlanStep(action: "menu", target: "Go > Recent Folders > box"), outcome: .verified, ms: 1, note: "")
        XCTAssertNotNil(ObjectiveEngine.incompleteObjectiveReason(objective: "Rename the file a.txt to b.txt", proof: "window:box", obs: obs, trace: [nav]))
        let typed = TraceEntry(step: PlanStep(action: "type", target: "textfield", text: "b.txt"), outcome: .executed, ms: 1, note: "")
        XCTAssertNil(ObjectiveEngine.incompleteObjectiveReason(objective: "Rename the file a.txt to b.txt", proof: "window:box", obs: obs, trace: [nav, typed]))
    }
}

/// Regression (held-out run): "new folder called Receipts-X" was Verified by `window:untitled folder`,
/// and a word swap was Verified by a file save whose text still contained the old word.
final class RequestedOutcomeProofTests: XCTestCase {
    let obs = Observation(app: "Finder", window: "box", elements: [])

    func testGenericFolderNameIsNotRequestedName() {
        XCTAssertEqual(ObjectiveEngine.requestedName("make a new folder called Receipts-AB12."), "Receipts-AB12")
        XCTAssertEqual(ObjectiveEngine.requestedName("create a folder named \"Tax 2026\""), "Tax 2026")
        XCTAssertNil(ObjectiveEngine.requestedName("open the downloads folder"))
        XCTAssertNotNil(ObjectiveEngine.incompleteObjectiveReason(objective: "make a new folder called Receipts-AB12", proof: "window:untitled folder", obs: obs, trace: []))
        XCTAssertNil(ObjectiveEngine.incompleteObjectiveReason(objective: "make a new folder called Receipts-AB12", proof: "row:receipts-ab12", obs: obs, trace: []))
    }

    func testSubstitutionParsing() {
        XCTAssertTrue(ObjectiveEngine.requestedSubstitution("Swap every occurrence of the word Juniper for Cedar in the doc")! == ("Juniper", "Cedar"))
        XCTAssertTrue(ObjectiveEngine.requestedSubstitution("replace Monday with Tuesday")! == ("Monday", "Tuesday"))
        XCTAssertNil(ObjectiveEngine.requestedSubstitution("replace all the text with exactly HELLO"))
    }
}
