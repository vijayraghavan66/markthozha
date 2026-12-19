import XCTest
@testable import ThozhaCore

final class FinalStabilizationTests: XCTestCase {
    // MARK: local speech-end detection (telemetry only)

    func testSpeechEndRequiresSustainedSpeechThenHangover() {
        var d = SpeechEndDetector()
        // A single loud click is not speech.
        XCTAssertEqual(d.feed(rms: 0.2, gate: 0.01, seconds: 0.02, assistantSpeaking: false), .none)
        XCTAssertEqual(d.feed(rms: 0.0, gate: 0.01, seconds: 0.02, assistantSpeaking: false), .none)
        XCTAssertFalse(d.inSpeech)
        var events: [SpeechEndDetector.Event] = []
        for _ in 0..<10 { events.append(d.feed(rms: 0.2, gate: 0.01, seconds: 0.02, assistantSpeaking: false)) }
        XCTAssertEqual(events.filter { $0 == .speechStart }.count, 1)
        // A short pause between words must not end speech.
        for _ in 0..<10 { XCTAssertEqual(d.feed(rms: 0, gate: 0.01, seconds: 0.02, assistantSpeaking: false), .none) }
        XCTAssertTrue(d.inSpeech)
        var ended = false
        for _ in 0..<20 { if d.feed(rms: 0, gate: 0.01, seconds: 0.02, assistantSpeaking: false) == .speechEnd { ended = true } }
        XCTAssertTrue(ended)
        XCTAssertFalse(d.inSpeech)
    }

    func testSpeechEndIgnoresAssistantPlayback() {
        var d = SpeechEndDetector()
        for _ in 0..<30 { XCTAssertEqual(d.feed(rms: 0.3, gate: 0.01, seconds: 0.02, assistantSpeaking: true), .none) }
        XCTAssertFalse(d.inSpeech)
    }

    // MARK: filesystem boundary

    func testDanglingSymlinkCannotBeUsedToEscapeRoot() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-fs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outside = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-outside-\(UUID().uuidString).txt")
        try FileManager.default.createSymbolicLink(at: root.appendingPathComponent("escape.txt"), withDestinationURL: outside)
        let policy = FileToolPolicy(roots: [root])
        XCTAssertThrowsError(try policy.authorize(root.appendingPathComponent("escape.txt").path, forWriting: true))
        XCTAssertFalse(FileManager.default.fileExists(atPath: outside.path))
    }
}
