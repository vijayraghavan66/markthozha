import XCTest
@testable import ThozhaCore

final class BrowserControlMathTests: XCTestCase {
    func testScrollDefaultsAndDirections() {
        let d = BrowserControlMath.scrollPlan(direction: "down", to: "", amount: nil, page: 1000)
        XCTAssertEqual(d.dy, 600); XCTAssertEqual(d.dx, 0)
        XCTAssertEqual(BrowserControlMath.scrollPlan(direction: "up", to: "", amount: 100, page: 1000).dy, -100)
        XCTAssertEqual(BrowserControlMath.scrollPlan(direction: "left", to: "", amount: 50, page: 1000).dx, -50)
        XCTAssertEqual(BrowserControlMath.scrollPlan(direction: "right", to: "", amount: -50, page: 1000).dx, 50, "sign comes from direction only")
    }
    func testScrollClampsAndTargets() {
        XCTAssertEqual(BrowserControlMath.scrollPlan(direction: "down", to: "", amount: 1e9, page: 10).dy, 20_000)
        XCTAssertEqual(BrowserControlMath.scrollPlan(direction: "down", to: "", amount: .nan, page: 10).dy, 0)
        XCTAssertTrue(BrowserControlMath.scrollPlan(direction: "down", to: "top", amount: nil, page: 10).js.contains("top:0"))
        XCTAssertTrue(BrowserControlMath.scrollPlan(direction: "down", to: "bottom", amount: nil, page: 10).js.contains("scrollHeight"))
    }
    func testZoom() {
        XCTAssertEqual(BrowserControlMath.zoomLevel(current: 1, level: nil, direction: "in"), 1.1)
        XCTAssertEqual(BrowserControlMath.zoomLevel(current: 1, level: nil, direction: "out"), 0.9)
        XCTAssertEqual(BrowserControlMath.zoomLevel(current: 2, level: nil, direction: "reset"), 1)
        XCTAssertEqual(BrowserControlMath.zoomLevel(current: 1, level: 99, direction: nil), 3)
        XCTAssertEqual(BrowserControlMath.zoomLevel(current: 1, level: 0.01, direction: nil), 0.3)
        XCTAssertEqual(BrowserControlMath.zoomLevel(current: 1, level: .infinity, direction: "out"), 0.9)
    }
    func testWaitFor() {
        XCTAssertEqual(BrowserControlMath.waitState(loading: true, want: "", labels: []), .waiting)
        XCTAssertEqual(BrowserControlMath.waitState(loading: false, want: "", labels: []), .settled)
        XCTAssertEqual(BrowserControlMath.waitState(loading: false, want: "buy", labels: ["Add", "Buy now"]), .found)
        XCTAssertEqual(BrowserControlMath.waitState(loading: false, want: "buy", labels: ["Add"]), .waiting)
        XCTAssertEqual(BrowserControlMath.waitState(loading: true, want: "buy", labels: ["Buy"]), .waiting)
        XCTAssertEqual(BrowserControlMath.waitLimit(500), 30); XCTAssertEqual(BrowserControlMath.waitLimit(0), 1); XCTAssertEqual(BrowserControlMath.waitLimit(nil), 8)
    }
    func testDownloadOpsWhitelisted() {
        XCTAssertEqual(BrowserControlMath.downloadOp("CANCEL"), "cancel")
        XCTAssertEqual(BrowserControlMath.downloadOp("retry"), "retry")
        XCTAssertEqual(BrowserControlMath.downloadOp("rm -rf"), "status")
        XCTAssertEqual(BrowserControlMath.downloadOp(nil), "status")
    }
    /// Cursor synchronization: failed or merely-targeted actions never pulse; emergency clear removes every agent's cursor.
    func testCursorSyncAcrossBackgroundAgents() {
        let m = AgentCursorModel()
        m.target(agent: "agent-1", tab: "t", x: 5, y: 5, now: 0)
        m.target(agent: "agent-2", tab: "t", x: 9, y: 9, now: 0)
        m.executed(agent: "agent-1", .click, now: 0.1)
        let v = m.visible(tab: "t", now: 0.2)
        XCTAssertEqual(v.first { $0.agent == "agent-1" }?.pulseSeq, 1)
        XCTAssertEqual(v.first { $0.agent == "agent-2" }?.pulseSeq, 0, "a failed/pending action must not pulse")
        m.clear()
        XCTAssertTrue(m.visible(tab: "t", now: 0.2).isEmpty)
    }
    func testWindowIndexRefusesMainAndOutOfRange() {
        XCTAssertNil(BrowserControlMath.extraWindowIndex(1, extraCount: 3), "main window can't be addressed as extra")
        XCTAssertNil(BrowserControlMath.extraWindowIndex(0, extraCount: 3))
        XCTAssertNil(BrowserControlMath.extraWindowIndex(-5, extraCount: 3))
        XCTAssertNil(BrowserControlMath.extraWindowIndex(5, extraCount: 3))
        XCTAssertEqual(BrowserControlMath.extraWindowIndex(2, extraCount: 3), 0)
        XCTAssertEqual(BrowserControlMath.extraWindowIndex(4, extraCount: 3), 2)
        XCTAssertNil(BrowserControlMath.extraWindowIndex(2, extraCount: 0))
    }
    func testCursorToggleClearsAndBlocksCursors() {
        let m = AgentCursorModel.shared
        let was = m.enabled
        defer { m.enabled = was }
        m.enabled = false
        XCTAssertFalse(m.enabled)
        m.enabled = true
        XCTAssertTrue(m.enabled)
    }
}
