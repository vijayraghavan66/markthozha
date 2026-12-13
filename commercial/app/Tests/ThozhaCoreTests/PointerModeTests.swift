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

    func testPanelPlacementUsesOffsetVisibleDisplayAndAvoidsTheTarget() {
        let visible = CGRect(x: -1200, y: -300, width: 1000, height: 700)
        let target = CGRect(x: -760, y: 5, width: 120, height: 36)
        let panel = PointerPanelLayout.frame(size: CGSize(width: 240, height: 120), avoiding: target,
                                             anchor: CGPoint(x: target.midX, y: target.midY), visibleFrame: visible)
        XCTAssertTrue(visible.insetBy(dx: 12, dy: 12).contains(panel))
        XCTAssertFalse(panel.intersects(target.insetBy(dx: -6, dy: -6)))
    }

    func testPanelClampsToSmallVisibleFrameWithoutNegativeExtent() {
        let visible = CGRect(x: 300, y: 200, width: 160, height: 100)
        let panel = PointerPanelLayout.frame(size: CGSize(width: 240, height: 120),
                                             avoiding: CGRect(x: 350, y: 230, width: 30, height: 20),
                                             anchor: CGPoint(x: 365, y: 240), visibleFrame: visible, inset: 4)
        XCTAssertEqual(panel.size.width, 152)
        XCTAssertEqual(panel.size.height, 92)
        XCTAssertTrue(visible.insetBy(dx: 4, dy: 4).contains(panel))
    }
}
