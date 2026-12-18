import XCTest
@testable import ThozhaCore

final class MeetingSourcesTests: XCTestCase {
    private func store() -> MeetingStore {
        MeetingStore(paths: AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("ms-\(UUID().uuidString)")))
    }

    func testRemoteFirstPersonIsNotAttributedToUser() throws {
        let s = store()
        let m = try s.start(title: "Sync", consentAffirmed: true, attendees: ["Priya", "Arun"], sources: [.microphone, .system])
        try s.append(m.id, text: "I'll draft the proposal.", speaker: "Me")
        let r = try s.append(m.id, text: "I'll review the budget.", speaker: "Others")
        XCTAssertEqual(r.actionItems.map(\.owner), ["Me", "Others"])
        XCTAssertEqual(r.sources, [.microphone, .system])
        let sum = MeetingExtractor.summary(r)
        XCTAssertTrue(sum.contains("Attendees: Priya, Arun"))
        XCTAssertTrue(sum.contains("Talk share:"))
    }

    func testLegacySegmentsDecodeWithoutSpeaker() throws {
        let json = #"{"at":0,"text":"hello there"}"#.data(using: .utf8)!
        let seg = try JSONDecoder().decode(MeetingSegment.self, from: json)
        XCTAssertNil(seg.speaker)
    }

    func testCalendarMatchPrefersLiveEventWithCallLink() {
        let now = Date()
        let plain = MeetingCalendarEvent(title: "Focus", start: now.addingTimeInterval(-600), end: now.addingTimeInterval(600))
        let call = MeetingCalendarEvent(title: "Standup", start: now.addingTimeInterval(-300), end: now.addingTimeInterval(900),
                                        notes: "Join https://meet.google.com/abc-defg-hij")
        let past = MeetingCalendarEvent(title: "Old", start: now.addingTimeInterval(-7200), end: now.addingTimeInterval(-3600),
                                        location: "https://zoom.us/j/1")
        XCTAssertEqual(MeetingCalendarMatcher.current([plain, call, past], now: now)?.title, "Standup")
        XCTAssertEqual(MeetingCalendarMatcher.joinLink(call)?.host, "meet.google.com")
    }

    func testJoinLinkRejectsLookalikeAndNonHTTPS() {
        let now = Date()
        let evil = MeetingCalendarEvent(title: "x", start: now, end: now, notes: "https://zoom.us.evil.example/j/1 http://meet.google.com/a")
        XCTAssertNil(MeetingCalendarMatcher.joinLink(evil))
    }
}
