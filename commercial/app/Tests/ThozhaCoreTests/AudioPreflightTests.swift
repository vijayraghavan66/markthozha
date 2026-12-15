import XCTest
@testable import ThozhaCore

final class AudioPreflightTests: XCTestCase {
    func testVoiceProcessingIsConfiguredBeforeAnyPrepareOrStart() throws {
        var steps: [String] = []
        try AudioStartupPipeline.run(
            enableVoiceProcessing: { steps.append("voice-processing") },
            selectInputDevice: { steps.append("input-device-and-format") },
            prepareEngine: { steps.append("prepare-output-unit") },
            selectOutputDevice: { steps.append("output-device") },
            installInputTap: { steps.append("install-tap") },
            prepareCaptureGraph: { steps.append("prepare-capture-graph") },
            startEngine: { steps.append("start") },
            cleanup: { steps.append("cleanup") }
        )

        XCTAssertEqual(steps, ["voice-processing", "input-device-and-format", "prepare-output-unit",
                               "output-device", "install-tap", "prepare-capture-graph", "start"])
        XCTAssertLessThan(try XCTUnwrap(steps.firstIndex(of: "voice-processing")),
                          try XCTUnwrap(steps.firstIndex(of: "prepare-output-unit")))
    }

    func testStartupFailureCleansUpAndNeverStartsEngine() {
        var steps: [String] = []
        let failure = NSError(domain: NSOSStatusErrorDomain, code: -10849)
        XCTAssertThrowsError(try AudioStartupPipeline.run(
            enableVoiceProcessing: { steps.append("voice-processing"); throw failure },
            selectInputDevice: { steps.append("input-device") },
            prepareEngine: { steps.append("prepare") },
            selectOutputDevice: { steps.append("output-device") },
            installInputTap: { steps.append("install-tap") },
            prepareCaptureGraph: { steps.append("prepare-capture") },
            startEngine: { steps.append("start") },
            cleanup: { steps.append("cleanup") }
        )) { error in
            XCTAssertEqual((error as NSError).code, -10849)
        }
        XCTAssertEqual(steps, ["voice-processing", "cleanup"])
    }

    func testPermissionDeniedIsSeparateFromInitializedAudioUnitFailure() {
        XCTAssertEqual(AudioPreflightResult.fromFailure(stage: "Audio engine start", code: -10847,
                                                        message: "unauthorized"), .permissionRequired)
        XCTAssertEqual(AudioPreflightResult.fromError(stage: "Audio engine start",
                                                      error: NSError(domain: "com.apple.coreaudio.avfaudio", code: -10847,
                                                                     userInfo: [NSLocalizedDescriptionKey: "unauthorized"])),
                       .permissionRequired)
        XCTAssertEqual(AudioPreflightResult.fromError(stage: "Voice processing",
                                                      error: NSError(domain: "com.apple.coreaudio.avfaudio", code: -10849,
                                                                     userInfo: [NSLocalizedDescriptionKey: "initialized"])),
                       .failed(stage: "Voice processing", code: -10849, message: "initialized"))
        XCTAssertEqual(AudioPreflightResult.fromFailure(stage: "Voice processing", code: -10849,
                                                        message: "initialized"),
                       .failed(stage: "Voice processing", code: -10849, message: "initialized"))
    }
}
