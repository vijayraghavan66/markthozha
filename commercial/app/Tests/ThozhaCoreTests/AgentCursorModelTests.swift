import XCTest
@testable import ThozhaCore

final class AgentCursorModelTests: XCTestCase {
    func testPulseOnlyAfterRealExecution() {
        let m = AgentCursorModel(); let t = 1000.0
        m.target(agent: "a", tab: "t1", x: 10, y: 20, now: t)
        XCTAssertEqual(m.visible(tab: "t1", now: t).first?.pulseSeq, 0, "targeting alone is never a click")
        m.executed(agent: "a", .click, now: t + 0.1)
        XCTAssertEqual(m.visible(tab: "t1", now: t + 0.1).first?.pulseSeq, 1)
        m.executed(agent: "ghost", .click, now: t)   // no cursor for an agent that never targeted anything
        XCTAssertTrue(m.visible(tab: "t1", now: t).count == 1)
    }
    func testIdleHidesAndTabsAreSeparate() {
        let m = AgentCursorModel()
        m.target(agent: "a", tab: "t1", x: 1, y: 1, now: 0)
        XCTAssertEqual(m.visible(tab: "t1", now: 1).count, 1)
        XCTAssertTrue(m.visible(tab: "t2", now: 1).isEmpty)
        XCTAssertTrue(m.visible(tab: "t1", now: AgentCursorModel.idleHide + 1).isEmpty)
        XCTAssertFalse(m.hasActive(now: AgentCursorModel.idleHide + 1))
    }
    func testMultipleAgentsDistinguishable() {
        let m = AgentCursorModel()
        for a in ["a", "b", "c"] { m.target(agent: a, tab: "t", x: 1, y: 1, now: 0) }
        XCTAssertEqual(Set(m.visible(tab: "t", now: 0).map(\.colorIndex)).count, 3)
        for i in 0..<10 { m.target(agent: "x\(i)", tab: "t", x: 1, y: 1, now: 0) }
        XCTAssertLessThanOrEqual(m.visible(tab: "t", now: 0).count, AgentCursorModel.maxAgents)
    }
    func testDisableClearsAndBlocks() {
        let m = AgentCursorModel(); m.target(agent: "a", tab: "t", x: 1, y: 1, now: 0)
        m.enabled = false
        XCTAssertTrue(m.visible(tab: "t", now: 0).isEmpty)
        m.target(agent: "a", tab: "t", x: 1, y: 1, now: 0); XCTAssertTrue(m.visible(tab: "t", now: 0).isEmpty)
    }
    func testGeometryFollowsZoomAndSplitOffset() {
        let p = AgentCursorModel.viewPoint(x: 100, y: 50, zoom: 1.5, originX: 400, originY: 0)
        XCTAssertEqual(p.0, 550); XCTAssertEqual(p.1, 75)
        XCTAssertEqual(AgentCursorModel.viewPoint(x: 5, y: 5, zoom: 0, originX: 0, originY: 0).0, 5)
    }
    func testNonFiniteIgnoredAndTabClose() {
        let m = AgentCursorModel(); m.target(agent: "a", tab: "t", x: .nan, y: 1, now: 0)
        XCTAssertTrue(m.visible(tab: "t", now: 0).isEmpty)
        m.target(agent: "a", tab: "t", x: 1, y: 1, now: 0); m.clear(tab: "t"); XCTAssertTrue(m.visible(tab: "t", now: 0).isEmpty)
    }
    func testPulseMapping() {
        XCTAssertEqual(AgentCursorModel.pulse(forKind: "double_click"), .doubleClick)
        XCTAssertEqual(AgentCursorModel.pulse(forKind: "fill"), .type)
        XCTAssertEqual(AgentCursorModel.pulse(forKind: "drag"), .drag)
    }
}
