import XCTest
@testable import ThozhaCore

final class PointerModeTests: XCTestCase {
    func testPointerSettingsPersistAndRendererCanRehydrateAfterHelperRestart() {
        let suite = "pointer-settings-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        let initial = PointerPreferences(defaults: defaults)
        XCTAssertEqual(initial.size, 1.0)
        XCTAssertEqual(initial.glow, 0.7)
        XCTAssertNil(initial.reduceMotion, "unset follows the helper's current system Reduce Motion setting")

        var changed = initial
        changed.apply(["size": 4.0, "glow": -1.0, "speed": 0.1, "trail": false,
                       "panel": false, "reduce_motion": true], defaults: defaults)
        let reopened = PointerPreferences(defaults: defaults)
        XCTAssertEqual(reopened.size, 2.0)
        XCTAssertEqual(reopened.glow, 0.0)
        XCTAssertEqual(reopened.speed, 0.3)
        XCTAssertFalse(reopened.trail)
        XCTAssertFalse(reopened.panel)
        XCTAssertTrue(reopened.reduceMotion ?? false)
        XCTAssertEqual(reopened.rendererPayload["size"] as? Double, 2.0)
        XCTAssertEqual(reopened.rendererPayload["reduce_motion"] as? Bool, true)
    }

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

    func testPanelPlacementUsesOffsetVisibleDisplayAndAvoidsTheTarget() throws {
        let visible = CGRect(x: -1200, y: -300, width: 1000, height: 700)
        let target = CGRect(x: -760, y: 5, width: 120, height: 36)
        let panel = try XCTUnwrap(PointerPanelLayout.frame(size: CGSize(width: 240, height: 120), avoiding: target,
                                                             anchor: CGPoint(x: target.midX, y: target.midY), visibleFrame: visible))
        XCTAssertTrue(visible.insetBy(dx: 12, dy: 12).contains(panel))
        XCTAssertFalse(panel.intersects(target.insetBy(dx: -6, dy: -6)))
    }

    func testPanelIsOmittedWhenNoNonOverlappingPlacementFits() {
        let visible = CGRect(x: 300, y: 200, width: 160, height: 100)
        let panel = PointerPanelLayout.frame(size: CGSize(width: 240, height: 120),
                                             avoiding: CGRect(x: 350, y: 230, width: 30, height: 20),
                                             anchor: CGPoint(x: 365, y: 240), visibleFrame: visible, inset: 4)
        XCTAssertNil(panel)
    }
}
