import XCTest
@testable import ThozhaCore

final class VoicePhaseTests: XCTestCase {
    private func d(_ on: Bool = true, _ s: String, err: String? = nil, speaking: Bool = false,
                   exec: Bool = false, intr: Bool = false) -> VoicePhase {
        VoicePhase.derive(voiceOn: on, status: s, error: err, speaking: speaking, executing: exec, interruptedRecently: intr)
    }

    func testPhases() {
        XCTAssertEqual(d(false, "Off"), .idle)
        XCTAssertEqual(d(false, "Off", err: "x"), .error)
        XCTAssertEqual(d(true, "Connecting…"), .connecting)
        XCTAssertEqual(d(true, "Reconnecting: net"), .reconnecting)
        XCTAssertEqual(d(true, "Listening"), .listening)
        XCTAssertEqual(d(true, "Thinking"), .thinking)
        XCTAssertEqual(d(true, "Thinking", exec: true), .executing)
        XCTAssertEqual(d(true, "Listening", exec: true), .executing)
        XCTAssertEqual(d(true, "Listening", speaking: true), .speaking)
        XCTAssertEqual(d(true, "Listening", intr: true), .interrupted)
    }

    func testRetryAndDrivers() {
        XCTAssertTrue(VoicePhase.error.offersRetry)
        XCTAssertTrue(VoicePhase.reconnecting.offersRetry)
        XCTAssertFalse(VoicePhase.listening.offersRetry)
        XCTAssertTrue(VoicePhase.listening.levelDriven)
        XCTAssertTrue(VoicePhase.thinking.ambient)
        XCTAssertFalse(VoicePhase.idle.ambient)
    }
}
