import XCTest
@testable import ThozhaCore

final class ScreenStateLoopDetectorTests: XCTestCase {
    private func obs(_ window: String, value: String = "") -> Observation {
        Observation(app: "TextEdit", window: window,
                    elements: [UIElement(id: UUID().uuidString, role: "AXTextArea", label: "Body", enabled: true,
                                         selected: false, frame: [0, 0, 1, 1], value: value)],
                    menus: [:], ownedByAssistant: false)
    }

    func testCycleWithoutProgressIsDetected() {
        var d = ScreenStateLoopDetector(maxRepeats: 3)
        XCTAssertFalse(d.isStuck(obs("A"), verifiedSteps: 0))
        XCTAssertFalse(d.isStuck(obs("B"), verifiedSteps: 0))
        XCTAssertFalse(d.isStuck(obs("A"), verifiedSteps: 0))
        XCTAssertFalse(d.isStuck(obs("B"), verifiedSteps: 0))
        XCTAssertTrue(d.isStuck(obs("A"), verifiedSteps: 0))
    }

    func testVerifiedProgressResetsSameState() {
        var d = ScreenStateLoopDetector(maxRepeats: 2)
        XCTAssertFalse(d.isStuck(obs("A"), verifiedSteps: 0))
        XCTAssertFalse(d.isStuck(obs("A"), verifiedSteps: 1))
        XCTAssertTrue(d.isStuck(obs("A"), verifiedSteps: 1))
    }

    func testElementIdsDoNotAffectFingerprintButValuesDo() {
        XCTAssertEqual(ScreenStateLoopDetector.fingerprint(obs("A")), ScreenStateLoopDetector.fingerprint(obs("A")))
        XCTAssertNotEqual(ScreenStateLoopDetector.fingerprint(obs("A")), ScreenStateLoopDetector.fingerprint(obs("A", value: "x")))
    }
}
