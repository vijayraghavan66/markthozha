import XCTest
@testable import ThozhaCore

final class VerificationTests: XCTestCase {
    func doc(_ text: String) -> Observation {
        Observation(app: "TextEdit", window: "Untitled", elements: [
            UIElement(id: "e0", role: "textarea", label: "text area", frame: [0, 0, 10, 10], value: text)])
    }
    func testTypedTextIsAValueFact() {
        XCTAssertTrue(doc("Hello Thozha types this.").has("value:thozha types this"))
        XCTAssertFalse(doc("Hello").has("value:thozha"))
    }
    func testStaleContentIsNotNewProof() {
        // Text already present before the objective began must not verify it (history-style false positive).
        let before = doc("408"), after = doc("408")
        XCTAssertFalse(after.newlyHas("value:408", since: before))
        XCTAssertTrue(doc("x 408").newlyHas("value:408", since: doc("x")))
    }
    func testResolveNeverGuessesBetweenCandidates() {
        let o = Observation(app: "A", window: "", elements: [
            UIElement(id: "a", role: "button", label: "Save As"), UIElement(id: "b", role: "button", label: "Save Copy"),
            UIElement(id: "c", role: "textarea", label: "Body")])
        XCTAssertNil(ObjectiveEngine.resolve("Save", in: o))           // ambiguous prefix
        XCTAssertEqual(ObjectiveEngine.resolve("save as", in: o)?.id, "a")
        XCTAssertEqual(ObjectiveEngine.resolve("text area", in: o)?.id, "c")   // unique role
        XCTAssertNil(ObjectiveEngine.resolve("", in: o))
    }
}
