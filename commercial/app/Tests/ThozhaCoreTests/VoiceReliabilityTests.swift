import XCTest
@testable import ThozhaCore

private final class FakeLiveSocket: LiveSocket, @unchecked Sendable {
    var messages: [[String: Any]] = []
    var receiveHandler: (@Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void)?
    var audioCompletions: [@Sendable (Error?) -> Void] = []
    var endCompletions: [@Sendable (Error?) -> Void] = []
    var canceled = false
    var failSetup = false
    func resume() {}
    func cancel() { canceled = true }
    func send(_ message: URLSessionWebSocketTask.Message, completion: @escaping @Sendable (Error?) -> Void) {
        guard case .string(let json) = message,
              let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else {
            completion(NSError(domain: "FakeLiveSocket", code: 1)); return
        }
        messages.append(object)
        if failSetup && object["setup"] != nil { completion(NSError(domain: "test", code: 9)); return }
        if let input = object["realtimeInput"] as? [String: Any], input["audio"] != nil {
            audioCompletions.append(completion)
        } else if let input = object["realtimeInput"] as? [String: Any], input["audioStreamEnd"] != nil {
            endCompletions.append(completion)
        } else { completion(nil) }
    }
    func receive(completion: @escaping @Sendable (Result<URLSessionWebSocketTask.Message, Error>) -> Void) {
        receiveHandler = completion
    }
    func deliver(_ json: String) {
        let handler = receiveHandler; receiveHandler = nil
        handler?(.success(.string(json)))
    }
    func completeAudio(_ error: Error? = nil) { audioCompletions.removeFirst()(error) }
    func completeEnd(_ error: Error? = nil) { endCompletions.removeFirst()(error) }
}

final class VoiceReliabilityTests: XCTestCase {
    func testToolCallDeduplicationCacheEvictsOldestWithoutClearingRecentIDs() {
        var cache = BoundedIdentifierCache(capacity: 2)
        XCTAssertTrue(cache.insert("one"))
        XCTAssertTrue(cache.insert("two"))
        XCTAssertFalse(cache.insert("two"))
        XCTAssertTrue(cache.insert("three"))
        XCTAssertFalse(cache.contains("one"))
        XCTAssertTrue(cache.contains("two"))
        XCTAssertTrue(cache.contains("three"))
        XCTAssertEqual(cache.count, 2)
    }

    func testEndAudioFlushesPartialFrameBeforeEndMarker() throws {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect()
        let partial = Data(repeating: 7, count: 1200)
        live.sendAudio(partial)
        XCTAssertTrue(live.endAudioStream())
        XCTAssertFalse(live.endAudioStream())
        socket.deliver(#"{"setupComplete":{}}"#)
        XCTAssertEqual(socket.messages.count, 2) // setup, then audio
        let input = try XCTUnwrap(socket.messages[1]["realtimeInput"] as? [String: Any])
        let blob = try XCTUnwrap(input["audio"] as? [String: Any])
        XCTAssertEqual(Data(base64Encoded: try XCTUnwrap(blob["data"] as? String)), partial)
        socket.completeAudio()
        let end = try XCTUnwrap(socket.messages.last?["realtimeInput"] as? [String: Any])
        XCTAssertEqual(end["audioStreamEnd"] as? Bool, true)
        live.sendAudio(Data(count: LiveSession.frameBytes))
        XCTAssertEqual(live.transportStats.droppedBytes, LiveSession.frameBytes)
        XCTAssertEqual(socket.audioCompletions.count, 0)
        socket.completeEnd()
        live.sendAudio(Data(count: LiveSession.frameBytes))
        XCTAssertEqual(socket.audioCompletions.count, 1)
        live.close()
    }

    func testEndMarkerWriteFailureClosesSession() {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect(); socket.deliver(#"{"setupComplete":{}}"#)
        XCTAssertTrue(live.endAudioStream())
        socket.completeEnd(NSError(domain: "test", code: 77))
        XCTAssertFalse(live.isOpen)
        XCTAssertTrue(socket.canceled)
        XCTAssertEqual(live.transportStats.sendFailures, 1)
    }

    func testCallbacksFromClosedSocketAreIgnored() {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect()
        let staleReceive = socket.receiveHandler
        live.close()
        staleReceive?(.success(.string(#"{"setupComplete":{}}"#)))
        XCTAssertFalse(live.isOpen)
        XCTAssertTrue(socket.canceled)
    }

    func testResumptionHandleSurvivesPlannedDisconnect() {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect(); socket.deliver(#"{"setupComplete":{}}"#)
        socket.deliver(#"{"sessionResumptionUpdate":{"resumable":true,"newHandle":"opaque-handle"}}"#)
        socket.deliver(#"{"goAway":{"timeLeft":"1s"}}"#)
        XCTAssertFalse(live.isOpen)
        XCTAssertEqual(live.resumptionHandle, "opaque-handle")
        XCTAssertTrue(socket.canceled)
    }

    func testSetupWriteFailureDoesNotBeginReceiving() {
        let socket = FakeLiveSocket(); socket.failSetup = true
        let live = LiveSession(config: .init(), socket: socket)
        live.connect()
        XCTAssertTrue(socket.canceled)
        XCTAssertNil(socket.receiveHandler)
        XCTAssertEqual(live.transportStats.sendFailures, 1)
        XCTAssertFalse(live.isOpen)
    }

    func testSocketSetupGatesControlsAndWritesAudioInOrder() throws {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect()
        XCTAssertNotNil(socket.messages.first?["setup"])
        let first = Data(repeating: 1, count: LiveSession.frameBytes)
        let second = Data(repeating: 2, count: LiveSession.frameBytes)
        live.sendAudio(first); live.sendAudio(second)
        XCTAssertTrue(live.sendText("task result"))
        XCTAssertEqual(socket.messages.count, 1)
        socket.deliver(#"{"setupComplete":{}}"#)
        XCTAssertTrue(live.isOpen)
        XCTAssertEqual(live.queuedControlMessages, 0)
        XCTAssertEqual(socket.audioCompletions.count, 1)
        func audio(_ message: [String: Any]) throws -> Data {
            let input = try XCTUnwrap(message["realtimeInput"] as? [String: Any])
            let blob = try XCTUnwrap(input["audio"] as? [String: Any])
            XCTAssertEqual(blob["mimeType"] as? String, "audio/pcm;rate=16000")
            return try XCTUnwrap(Data(base64Encoded: XCTUnwrap(blob["data"] as? String)))
        }
        XCTAssertEqual(try audio(socket.messages[2]), first)
        socket.completeAudio()
        XCTAssertEqual(try audio(socket.messages[3]), second)
        socket.completeAudio()
        XCTAssertEqual(live.transportStats.writtenBytes, first.count + second.count)
        live.close()
        XCTAssertTrue(socket.canceled)
    }

    func testAudioWriteFailureClosesAndCountsUnconfirmedBytes() {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect(); socket.deliver(#"{"setupComplete":{}}"#)
        live.sendAudio(Data(count: LiveSession.frameBytes * 2))
        socket.completeAudio(NSError(domain: "test", code: 42))
        XCTAssertFalse(live.isOpen)
        XCTAssertTrue(socket.canceled)
        XCTAssertEqual(live.transportStats.sendFailures, 1)
        XCTAssertEqual(live.transportStats.droppedBytes, LiveSession.frameBytes * 2)
    }

    func testControlsWaitForSetupAndAreBounded() {
        let live = LiveSession(config: .init(), socket: FakeLiveSocket())
        XCTAssertFalse(live.sendText("before connection"))
        live.connect()
        for index in 0..<32 { XCTAssertTrue(live.sendText("result \(index)")) }
        XCTAssertEqual(live.queuedControlMessages, 32)
        XCTAssertFalse(live.sendText("overflow"))
        live.close()
        XCTAssertEqual(live.queuedControlMessages, 0)
    }

    func testToolCancellationIsReportedWithoutClaimingAnActionWasStopped() {
        let raw = Data(#"{"toolCallCancellation":{"ids":["call-1","call-2"]}}"#.utf8)
        var resume: String?
        let events = LiveSession.parse(raw, resume: &resume)
        guard case .toolCallCancellation(let ids) = events.first else { return XCTFail("missing cancellation") }
        XCTAssertEqual(ids, ["call-1", "call-2"])
    }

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

    func testCaptureWhileDisconnectedIsCountedAsDroppedNotWritten() {
        let live = LiveSession(key: "unused", config: .init(), resume: "opaque")
        live.sendAudio(Data(count: 320))
        live.sendAudio(Data(count: 3))
        // Valid audio received without a socket was captured but could not be sent.
        XCTAssertEqual(live.transportStats.droppedChunks, 1)
        XCTAssertEqual(live.transportStats.droppedBytes, 320)
        XCTAssertEqual(live.transportStats.writtenBytes, 0)
        XCTAssertEqual(live.queuedAudioBytes, 0)
        live.close()
        XCTAssertEqual(live.resumptionHandle, "opaque")
    }

    func testCaptureRacingSocketFailureIsCounted() {
        let socket = FakeLiveSocket()
        let live = LiveSession(config: .init(), socket: socket)
        live.connect(); socket.deliver(#"{"setupComplete":{}}"#)
        live.sendAudio(Data(count: LiveSession.frameBytes))
        socket.completeAudio(NSError(domain: "test", code: 42))
        live.sendAudio(Data(count: 640))
        XCTAssertEqual(live.transportStats.droppedBytes, LiveSession.frameBytes + 640)
        XCTAssertEqual(live.transportStats.writtenBytes, 0)
    }

    func testAudioBeforeSetupIsHeldInOrderAndBounded() {
        let live = LiveSession(config: .init(), socket: FakeLiveSocket())
        live.connect()   // setupComplete is deliberately withheld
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
