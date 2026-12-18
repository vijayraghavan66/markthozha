import XCTest
@testable import ThozhaCore

final class IslandNoticeTests: XCTestCase {
    let t0 = Date(timeIntervalSince1970: 1_000)

    func n(_ id: String, _ k: IslandNotice.Kind, at s: Double = 0) -> IslandNotice {
        IslandNotice(taskID: id, kind: k, title: id, detail: "", posted: t0.addingTimeInterval(s))
    }

    func testDedupeAndSupersede() {
        var q = IslandNoticeQueue()
        XCTAssertTrue(q.post(n("a", .approval)))
        XCTAssertFalse(q.post(n("a", .approval)), "same task outcome posts once")
        XCTAssertTrue(q.post(n("a", .completed, at: 1)))
        XCTAssertEqual(q.pending.map(\.kind), [.completed], "outcome supersedes the approval card")
    }

    func testPriorityApprovalOverFailureOverCompletion() {
        var q = IslandNoticeQueue()
        q.post(n("a", .completed)); q.post(n("b", .failed)); q.post(n("c", .approval))
        XCTAssertEqual(q.current(.init())?.taskID, "c")
        q.resolve(taskID: "c")
        XCTAssertEqual(q.current(.init())?.taskID, "b")
    }

    func testIdleRules() {
        var q = IslandNoticeQueue()
        q.post(n("a", .completed)); q.post(n("b", .approval))
        XCTAssertNil(q.current(.init(islandExpanded: true)))
        XCTAssertEqual(q.current(.init(userSpeaking: true))?.taskID, "b")
        q.resolve(taskID: "b")
        XCTAssertNil(q.current(.init(userSpeaking: true)), "outcomes wait while the user speaks")
        XCTAssertNil(q.current(.init(appFrontmost: true)), "completions are not repeated over the app")
        q.post(n("c", .failed))
        XCTAssertEqual(q.current(.init(appFrontmost: true))?.taskID, "c", "failures still surface")
    }

    func testExpiryApprovalsAreSticky() {
        var q = IslandNoticeQueue()
        q.post(n("a", .completed)); q.post(n("b", .approval))
        q.expire(now: t0.addingTimeInterval(60))
        XCTAssertEqual(q.pending.map(\.taskID), ["b"])
    }

    func testOnlyRealTopLevelTransitionsProduceCards() {
        XCTAssertNil(IslandNoticeQueue.notice(taskID: "x", parent: "p", objective: "o", state: .done, result: nil, now: t0))
        XCTAssertNil(IslandNoticeQueue.notice(taskID: "x", parent: nil, objective: "o", state: .running, result: nil, now: t0))
        XCTAssertEqual(IslandNoticeQueue.notice(taskID: "x", parent: nil, objective: "o", state: .unverified, result: nil, now: t0)?.kind, .failed,
                       "unverified is never presented as success")
    }
}
