import XCTest
@testable import ThozhaCore

final class OnboardingFlowTests: XCTestCase {
    func testGreetingUsesGeminiOnlyWhenLiveVerified() {
        let unverified = ActivationGreeting.plan(mode: .cloud, voiceEnabled: true, geminiAllowed: true, geminiLiveVerified: false,
                                                 hasOutputDevice: true, assistantName: "Thozha", userName: "")
        XCTAssertEqual(unverified.channel, .onDevice)
        let live = ActivationGreeting.plan(mode: .cloud, voiceEnabled: true, geminiAllowed: true, geminiLiveVerified: true,
                                           hasOutputDevice: true, assistantName: "Thozha", userName: "Vijay")
        XCTAssertEqual(live.channel, .geminiLive)
        XCTAssertTrue(live.text.contains("Vijay"))
        let quota = ActivationGreeting.plan(mode: .cloud, voiceEnabled: true, geminiAllowed: false, geminiLiveVerified: true,
                                            hasOutputDevice: true, assistantName: "Thozha", userName: "")
        XCTAssertEqual(quota.channel, .onDevice)
    }
    func testOfflineGreetingNeverUsesCloudAndSilentWithoutVoiceOrSpeaker() {
        let off = ActivationGreeting.plan(mode: .offline, voiceEnabled: true, geminiAllowed: true, geminiLiveVerified: true,
                                          hasOutputDevice: true, assistantName: "", userName: "")
        XCTAssertEqual(off.channel, .onDevice)
        XCTAssertTrue(off.text.contains("Thozha"))
        XCTAssertEqual(ActivationGreeting.plan(mode: .cloud, voiceEnabled: false, geminiAllowed: true, geminiLiveVerified: true,
                                               hasOutputDevice: true, assistantName: "T", userName: "").channel, .silent)
        XCTAssertEqual(ActivationGreeting.plan(mode: .cloud, voiceEnabled: true, geminiAllowed: true, geminiLiveVerified: true,
                                               hasOutputDevice: false, assistantName: "T", userName: "").channel, .silent)
    }
    func testPermissionPlanFollowsCapabilities() {
        let p = PermissionPlan.make(capabilities: [.computerControl, .voice], granted: [.accessibility])
        XCTAssertEqual(p.required, [.accessibility, .automation, .microphone])
        XCTAssertEqual(p.grantedRequired, 1)
        XCTAssertFalse(p.allRequiredGranted)
        XCTAssertTrue(p.optional.contains(.screenRecording))
        let chat = PermissionPlan.make(capabilities: [.conversation], granted: [])
        XCTAssertTrue(chat.required.isEmpty)
        XCTAssertTrue(chat.allRequiredGranted)
    }
    func testGeminiKeyShapeIsConservative() {
        XCTAssertTrue(ProviderKeyShape.looksLikeGeminiKey("AIza" + String(repeating: "x", count: 35)))
        XCTAssertFalse(ProviderKeyShape.looksLikeGeminiKey("sk-" + String(repeating: "x", count: 40)))
        XCTAssertFalse(ProviderKeyShape.looksLikeGeminiKey("AIza short"))
        XCTAssertFalse(ProviderKeyShape.looksLikeGeminiKey("AIza" + String(repeating: "x", count: 30) + " hello"))
    }
    func testAudioProgressNeedsBothRealChecks() {
        XCTAssertFalse(AudioCheckProgress(micVerified: true, speakerConfirmed: false, micRequired: true).complete)
        XCTAssertTrue(AudioCheckProgress(micVerified: true, speakerConfirmed: true, micRequired: true).complete)
        XCTAssertTrue(AudioCheckProgress(micVerified: false, speakerConfirmed: false, micRequired: false).complete)
    }
}
