import XCTest
@testable import ThozhaCore

final class VoicePerformanceTests: XCTestCase {
    func testLatencyStatsPercentilesAndBounds() {
        var s = LatencyStats(capacity: 3)
        XCTAssertNil(s.percentile(0.5)); XCTAssertEqual(s.summary, "no samples")
        for v in [400, -5, 900, 200, 500, 999_999] { s.record(v) }
        XCTAssertEqual(s.samples, [900, 200, 500], "negative/absurd discarded, capacity bounded")
        XCTAssertEqual(s.percentile(0.5), 500)
    }

    func testFramePacingSummaryAt120And60Hz() {
        let b120 = 1.0 / 120
        var iv = Array(repeating: b120, count: 100); iv[3] = b120 * 3
        let s = FramePacingSummary.compute(intervals: iv, budget: b120)!
        XCTAssertEqual(s.refreshHz, 120, accuracy: 0.5)
        XCTAssertEqual(s.hitches, 1)
        XCTAssertEqual(s.onTime, 0.99, accuracy: 0.001)
        let s60 = FramePacingSummary.compute(intervals: Array(repeating: 1.0 / 60, count: 50), budget: 1.0 / 60)!
        XCTAssertEqual(s60.refreshHz, 60, accuracy: 0.5); XCTAssertEqual(s60.hitches, 0)
        XCTAssertNil(FramePacingSummary.compute(intervals: [b120], budget: b120), "too few samples is no measurement")
    }

    private func task(_ id: String, _ state: TaskRecord.State) -> TaskRecord {
        TaskRecord(id: id, parentID: nil, conversationID: "c", role: "general", objective: "Draft report", state: state,
                   dependsOn: [], created: Date(), updated: Date(), events: [], result: nil, artifacts: [],
                   checkpoint: nil, resumable: true, tokensIn: 0, tokensOut: 0)
    }

    func testProgressAnnouncerOnlyRealTransitionsOnceWithBaseline() {
        var a = ProgressAnnouncer()
        XCTAssertTrue(a.announcements(for: [task("1", .awaitingApproval)]).isEmpty, "first snapshot is a baseline")
        XCTAssertTrue(a.announcements(for: [task("1", .awaitingApproval)]).isEmpty, "no repeat")
        let r = a.announcements(for: [task("1", .running)])
        XCTAssertEqual(r.count, 1); XCTAssertTrue(r[0].text.contains("running again"))
        XCTAssertTrue(a.announcements(for: [task("1", .running)]).isEmpty)
        XCTAssertEqual(a.announcements(for: [task("1", .paused)]).first?.text.contains("paused"), true)
        XCTAssertTrue(a.announcements(for: [task("1", .done)]).isEmpty, "final results are announced only after verification elsewhere")
    }
}
