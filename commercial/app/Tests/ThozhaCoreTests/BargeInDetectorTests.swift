import XCTest
@testable import ThozhaCore

final class BargeInDetectorTests: XCTestCase {
    private let frame = 0.03

    func testSustainedSpeechDuringPlaybackDucks() {
        var d = BargeInDetector()
        var decisions: [BargeInDetector.Decision] = []
        for _ in 0..<6 { decisions.append(d.feed(micRMS: 0.08, playRMS: 0.1, gate: 0.004, seconds: frame, playing: true)) }
        XCTAssertTrue(decisions.contains(.duck))
        XCTAssertTrue(d.ducked)
    }

    func testShortClickDoesNotDuck() {
        var d = BargeInDetector()
        XCTAssertEqual(d.feed(micRMS: 0.2, playRMS: 0.1, gate: 0.004, seconds: frame, playing: true), .none)
        for _ in 0..<10 { XCTAssertEqual(d.feed(micRMS: 0.001, playRMS: 0.1, gate: 0.004, seconds: frame, playing: true), .none) }
        XCTAssertFalse(d.ducked)
    }

    func testEchoResidueBelowLearnedFloorIgnored() {
        var d = BargeInDetector()
        // Loud playback leaking ~10% into the mic must not count as the user.
        for _ in 0..<40 { XCTAssertEqual(d.feed(micRMS: 0.03, playRMS: 0.3, gate: 0.004, seconds: frame, playing: true), .none) }
    }

    func testNoServerConfirmationRestoresPlayback() {
        var d = BargeInDetector()
        for _ in 0..<6 { _ = d.feed(micRMS: 0.08, playRMS: 0.1, gate: 0.004, seconds: frame, playing: true) }
        var restored = false
        for _ in 0..<50 where !restored { restored = d.feed(micRMS: 0.08, playRMS: 0.1, gate: 0.004, seconds: frame, playing: true) == .restore }
        XCTAssertTrue(restored, "ducking must be bounded; the server decides interruption")
    }

    func testSilentWhenNotPlaying() {
        var d = BargeInDetector()
        for _ in 0..<20 { XCTAssertEqual(d.feed(micRMS: 0.3, playRMS: 0, gate: 0.004, seconds: frame, playing: false), .none) }
    }
}
