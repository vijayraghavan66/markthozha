import XCTest
@testable import ThozhaCore

final class MeetingTests: XCTestCase {
    private func paths() -> AppPaths {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("meet-\(UUID().uuidString)")
        return AppPaths(root: dir)
    }

    func testConsentIsRequired() {
        let s = MeetingStore(paths: paths())
        XCTAssertThrowsError(try s.start(title: "Sync", consentAffirmed: false)) { XCTAssertEqual($0 as? MeetingError, .consentRequired) }
        XCTAssertTrue(s.all.isEmpty)
    }

    func testOnlyOneRecordingAndAppendRequiresRecording() throws {
        let s = MeetingStore(paths: paths())
        let m = try s.start(title: "Sync", consentAffirmed: true)
        XCTAssertThrowsError(try s.start(title: "Other", consentAffirmed: true))
        try s.setState(m.id, .paused)
        XCTAssertThrowsError(try s.append(m.id, text: "We decided to ship Friday."))
    }

    func testExtractsDecisionsAndOwnedActionsAndRedacts() throws {
        let s = MeetingStore(paths: paths())
        let m = try s.start(title: "Launch", consentAffirmed: true)
        try s.append(m.id, text: "We decided to ship the beta on Friday. Priya will send the release notes.")
        let r = try s.append(m.id, text: "I'll update the landing page. The weather is nice. Key is sk-abcdefghijklmnopqrstuvwxyz123456.")
        XCTAssertEqual(r.decisions.count, 1)
        XCTAssertEqual(r.actionItems.map(\.owner), ["Priya", "Me"])
        XCTAssertFalse(r.segments.map(\.text).joined().contains("sk-abcdefghijklmnop"))
    }

    func testDelegationRequiresApprovalAndUserChoicesSurviveReextraction() throws {
        let s = MeetingStore(paths: paths())
        let m = try s.start(title: "x", consentAffirmed: true)
        let item = try s.append(m.id, text: "Arun will book the venue.").actionItems[0]
        try s.setItem(m.id, item: item.id, status: .delegated, taskID: "t1")
        XCTAssertEqual(s.get(m.id)?.actionItems[0].status, .proposed)
        try s.setItem(m.id, item: item.id, status: .dismissed)
        try s.append(m.id, text: "Arun will book the venue.")
        XCTAssertEqual(s.get(m.id)?.actionItems.count, 1)
        XCTAssertEqual(s.get(m.id)?.actionItems[0].status, .dismissed)
    }

    func testCrashDuringRecordingReloadsPausedAndMemoryIsLocalOnly() throws {
        let p = paths()
        let m = try MeetingStore(paths: p).start(title: "x", consentAffirmed: true)
        let reloaded = MeetingStore(paths: p)
        XCTAssertEqual(reloaded.get(m.id)?.state, .paused)
        let mem = MemoryStore(paths: p)
        XCTAssertEqual(reloaded.saveToMemory(m.id, memory: mem)?.sensitive, true)
        XCTAssertEqual(reloaded.get(m.id)?.savedToMemory, true)
    }
}
