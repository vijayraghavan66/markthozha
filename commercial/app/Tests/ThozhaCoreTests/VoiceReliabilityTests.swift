import XCTest
@testable import ThozhaCore

final class VoiceReliabilityTests: XCTestCase {
    func testQuietSpeechDuringPlaybackIsNotHardGated() {
        var filter = AmbientSpeechFilter()
        for _ in 0..<45 { _ = filter.gain(rms: 0.002, seconds: 0.04, sensitivity: 0.5, playing: false) }
        XCTAssertGreaterThan(filter.floor, 0.001)
        let baseline = filter.floor
        for _ in 0..<50 { _ = filter.gain(rms: 0.07, seconds: 0.04, sensitivity: 0.5, playing: true) }
        XCTAssertEqual(filter.floor, baseline)
        XCTAssertEqual(filter.gain(rms: 0.006, seconds: 0.04, sensitivity: 0.5, playing: true), 1)
        for _ in 0..<10 { _ = filter.gain(rms: 0.002, seconds: 0.04, sensitivity: 0.5, playing: true) }
        let gain = filter.gain(rms: 0.001, seconds: 0.04, sensitivity: 0.5, playing: true)
        XCTAssertGreaterThan(gain, 0)
        XCTAssertLessThan(gain, 1)
    }

    func testCaptureWhileDisconnectedIsNotCountedAsAWrite() {
        let live = LiveSession(key: "unused", config: .init(), resume: "opaque")
        live.sendAudio(Data(count: 320))
        live.sendAudio(Data(count: 3))
        XCTAssertEqual(live.transportStats.droppedChunks, 1)
        XCTAssertEqual(live.transportStats.writtenBytes, 0)
        live.close()
        XCTAssertEqual(live.resumptionHandle, "opaque")
    }
}
