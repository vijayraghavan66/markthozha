import XCTest
@testable import ThozhaCore

final class VoiceReliabilityTests: XCTestCase {
    func testAudioConfigurationRecoveryIsOneShotAndRejectsOldNotifications() {
        var gate = AudioRecoveryGate()
        let old = gate.arm()
        XCTAssertTrue(gate.consume(old))
        XCTAssertFalse(gate.consume(old))
        let current = gate.arm()
        XCTAssertFalse(gate.consume(old))
        XCTAssertTrue(gate.consume(current))
        let stopped = gate.arm()
        gate.disarm()
        XCTAssertFalse(gate.consume(stopped))
        let restarted = gate.arm()
        XCTAssertTrue(gate.consume(restarted))
    }

    func testExplainRouteIsAvailableToLiveVoice() throws {
        let params = try XCTUnwrap(LiveSession.delegateTool["parameters"] as? [String: Any])
        let properties = try XCTUnwrap(params["properties"] as? [String: Any])
        let route = try XCTUnwrap(properties["route"] as? [String: Any])
        let choices = try XCTUnwrap(route["enum"] as? [String])
        XCTAssertTrue(choices.contains("explain"))
    }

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
        // No socket: audio is neither queued, written nor counted as dropped speech.
        XCTAssertEqual(live.transportStats.droppedChunks, 0)
        XCTAssertEqual(live.transportStats.writtenBytes, 0)
        XCTAssertEqual(live.queuedAudioBytes, 0)
        live.close()
        XCTAssertEqual(live.resumptionHandle, "opaque")
    }

    func testAudioBeforeSetupIsHeldInOrderAndBounded() {
        let live = LiveSession(key: "unused", config: .init())
        live.connect()   // socket exists but setupComplete never arrives in a test
        for _ in 0..<10 { live.sendAudio(Data(count: 1_066)) }   // ~0.33 s, not yet ready
        XCTAssertEqual(live.transportStats.droppedChunks, 0)
        XCTAssertEqual(live.queuedAudioBytes, 10_660)
        for _ in 0..<200 { live.sendAudio(Data(count: 3_200)) }   // 20 s: overflow drops oldest only
        XCTAssertLessThanOrEqual(live.queuedAudioBytes, LiveSession.maxQueuedBytes + LiveSession.frameBytes)
        XCTAssertGreaterThan(live.transportStats.droppedChunks, 0)
        XCTAssertEqual(live.transportStats.writtenBytes, 0)
        let queued = live.queuedAudioBytes
        let droppedBeforeClose = live.transportStats.droppedBytes
        live.close()
        XCTAssertEqual(live.queuedAudioBytes, 0)
        XCTAssertEqual(live.transportStats.droppedBytes, droppedBeforeClose + queued)
    }
}
