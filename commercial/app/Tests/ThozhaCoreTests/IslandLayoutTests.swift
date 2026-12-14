import XCTest
@testable import ThozhaCore

final class IslandLayoutTests: XCTestCase {
    func testNotchUsesSafeAreaGeometryOnOffsetDisplay() {
        let screen = CGRect(x: -1440, y: 0, width: 1440, height: 900)
        let left = CGRect(x: 0, y: 0, width: 620, height: 40)
        let right = CGRect(x: 820, y: 0, width: 620, height: 40)
        XCTAssertEqual(IslandLayout.notch(screen: screen, leftSafeArea: left, rightSafeArea: right, topInset: 40),
                       CGRect(x: -820, y: 860, width: 200, height: 40))
    }

    func testNotchFallsBackForMissingOrInvalidSafeAreas() {
        let screen = CGRect(x: 100, y: 20, width: 1200, height: 800)
        XCTAssertEqual(IslandLayout.notch(screen: screen, leftSafeArea: nil, rightSafeArea: nil, topInset: 0),
                       CGRect(x: 608, y: 788, width: 184, height: 32))
        XCTAssertEqual(IslandLayout.notch(screen: screen,
                                          leftSafeArea: CGRect(x: 0, y: 0, width: 700, height: 0),
                                          rightSafeArea: CGRect(x: 600, y: 0, width: 600, height: 0), topInset: 28),
                       CGRect(x: 608, y: 788, width: 184, height: 32))
    }

    func testPanelAndHotRectStayTopCenteredAndInsidePanel() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notch = CGRect(x: 664, y: 950, width: 184, height: 32)
        let panelSize = CGSize(width: 560, height: 410)
        let panel = IslandLayout.panel(screen: screen, notch: notch, size: panelSize)
        XCTAssertEqual(panel.midX, notch.midX)
        XCTAssertEqual(panel.maxY, screen.maxY)
        let hit = IslandLayout.visibleRect(panel: panel, visibleSize: notch.size, padding: 2)
        XCTAssertLessThanOrEqual(hit.minX, panel.minX + (panel.width - notch.width) / 2)
        XCTAssertEqual(hit.maxY, panel.maxY)
        XCTAssertEqual(hit.width, notch.width + 4)
    }

    func testIslandPanelReservesTransparentGlowOverscanWithoutMovingNotchContent() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notch = CGRect(x: 650, y: 942, width: 212, height: 40)
        let content = CGSize(width: 212, height: 40)
        let bleed: CGFloat = 32
        let panel = IslandLayout.panel(screen: screen, notch: notch, size: content, overscan: bleed)

        XCTAssertEqual(panel.width, content.width + bleed * 2)
        XCTAssertEqual(panel.height, content.height + bleed * 2)
        XCTAssertEqual(panel.midX, notch.midX)
        XCTAssertEqual(panel.maxY - bleed, screen.maxY)
        let hit = IslandLayout.visibleRect(panel: panel, visibleSize: content, padding: 2, overscan: bleed)
        XCTAssertEqual(hit.minY, screen.maxY - content.height - 2)
    }

    func testExpandedHitRegionExcludesTransparentOverscan() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let notch = CGRect(x: 664, y: 950, width: 184, height: 32)
        let content = IslandLayout.expanded
        let panel = IslandLayout.panel(screen: screen, notch: notch, size: content, overscan: 32)
        let hit = IslandLayout.visibleRect(panel: CGRect(origin: .zero, size: panel.size),
                                           visibleSize: content, padding: 8, overscan: 32)
        XCTAssertTrue(hit.contains(CGPoint(x: panel.width / 2, y: panel.height / 2)))
        XCTAssertFalse(hit.contains(CGPoint(x: 2, y: panel.height / 2)), "side overscan should pass menu-bar clicks through")
        XCTAssertFalse(hit.contains(CGPoint(x: panel.width / 2, y: panel.height - 2)), "top glow overscan should be click-through")
    }

    func testWingRectsAreSymmetricAndNeverOverlapNotch() {
        let notchWidth: CGFloat = 184
        let wings = IslandLayout.wings(totalWidth: notchWidth + 2 * IslandLayout.wing,
                                       notchWidth: notchWidth, height: 32)
        XCTAssertEqual(wings.left.width, 34)
        XCTAssertEqual(wings.right.width, 34)
        XCTAssertEqual(wings.left.maxX, 34)
        XCTAssertEqual(wings.right.minX, 34 + notchWidth)
        XCTAssertLessThan(wings.left.maxX, wings.right.minX)
    }

    func testIndicatorStatesUseOneSymmetricExtension() {
        XCTAssertEqual(IslandLayout.indicatorExtension(thinking: false, working: false), 0)
        XCTAssertEqual(IslandLayout.indicatorExtension(thinking: true, working: false), 68)
        XCTAssertEqual(IslandLayout.indicatorExtension(thinking: false, working: true), 68)
        XCTAssertEqual(IslandLayout.indicatorExtension(thinking: true, working: true), 68)
        XCTAssertEqual(IslandLayout.indicatorExtension(thinking: false, working: false, approvalRequired: true), 68)
        XCTAssertEqual(IslandLayout.indicatorExtension(thinking: false, working: false, terminalOutcome: true), 68)
    }

    func testThinkingAndWorkingGlowDoesNotDependOnAudio() {
        XCTAssertEqual(IslandLayout.glowLevel(audioPeak: 0, activity: 0, pulse: 0.5, intensity: 0.7), 0)
        XCTAssertGreaterThan(IslandLayout.glowLevel(audioPeak: 0, activity: 0.4, pulse: 0.5, intensity: 1), 0.3)
        XCTAssertGreaterThan(IslandLayout.glowLevel(audioPeak: 0.25, activity: 0, pulse: 0.5, intensity: 1), 0.9)
        XCTAssertEqual(IslandLayout.glowLevel(audioPeak: 1, activity: 1, pulse: 1, intensity: 0), 0)
    }
}
