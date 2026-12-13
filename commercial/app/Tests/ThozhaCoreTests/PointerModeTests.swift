import XCTest
@testable import ThozhaCore

final class PointerModeTests: XCTestCase {
    func testPresentationModesMatchThePointerProtocol() {
        XCTAssertEqual(PointerMode.show.helperKind, "show")
        XCTAssertEqual(PointerMode.guide.helperKind, "guide")
        XCTAssertEqual(PointerMode.explain.helperKind, "explain")
        XCTAssertEqual(PointerMode.execute.helperKind, "do")
        XCTAssertEqual(PointerMode.show.motionMode, "guide")
        XCTAssertEqual(PointerMode.execute.motionMode, "execute")
    }

    func testDisabledPreferenceBlocksEveryVisualPresentationCommand() {
        for command in ["move", "highlight", "guide", "click", "clear"] {
            XCTAssertTrue(PointerMode.requiresEnabledOverlay(for: command), command)
        }
        for command in ["hide", "config", "stats", "quit"] {
            XCTAssertFalse(PointerMode.requiresEnabledOverlay(for: command), command)
        }
    }
}
