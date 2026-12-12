import XCTest
@testable import ThozhaCore

/// Personal-parity step verification: a step's own effect, never pre-existing state.
final class StepEffectTests: XCTestCase {
    func obs(_ w: String, checked: Set<String> = [], menus: [String: Bool] = [:], els: [UIElement] = []) -> Observation {
        Observation(app: "A", window: w, elements: els, menus: menus, checkedMenus: checked)
    }

    func testMenuCheckmarkIsEffect() {
        let s = PlanStep(action: "menu", target: "View > as List")
        XCTAssertNotNil(ObjectiveEngine.stepEffect(before: obs("w", checked: ["View > as Icons"]), after: obs("w", checked: ["View > as List"]), step: s))
    }

    func testNoChangeIsNotEffect() {
        let s = PlanStep(action: "menu", target: "File > New")
        XCTAssertNil(ObjectiveEngine.stepEffect(before: obs("w"), after: obs("w"), step: s))
    }

    func testToggleTitleFlip() {
        let s = PlanStep(action: "menu", target: "Format > Make Plain Text")
        let e = ObjectiveEngine.stepEffect(before: obs("w", menus: ["Format > Make Plain Text": true]),
                                           after: obs("w", menus: ["Format > Make Rich Text": true]), step: s)
        XCTAssertTrue(e?.contains("flipped") == true)
    }

    func testEquivalentWindowProofRequiresNewWindow() {
        XCTAssertNotNil(ObjectiveEngine.equivalentProof("window:untitled 3", now: obs("Untitled 28"), before: obs("Untitled 27")))
        XCTAssertNil(ObjectiveEngine.equivalentProof("window:untitled 3", now: obs("Untitled 27"), before: obs("Untitled 27")))
    }

    func testEquivalentNewItemMustBeNew() {
        let old = UIElement(id: "1", role: "textfield", label: "untitled folder 7")
        let new = UIElement(id: "2", role: "textfield", label: "untitled folder 9")
        XCTAssertNotNil(ObjectiveEngine.equivalentProof("window:untitled folder 8", now: obs("f", els: [old, new]), before: obs("f", els: [old])))
        XCTAssertNil(ObjectiveEngine.equivalentProof("window:untitled folder 8", now: obs("f", els: [old]), before: obs("f", els: [old])))
    }
}
