import XCTest
@testable import ThozhaCore

final class SetupOptionalExtrasTests: XCTestCase {
    private func c(_ id: SetupCheckID, _ cap: SetupCapability, _ s: SetupCheckState) -> SetupCheck {
        SetupCheck(id: id, capability: cap, state: s, detail: "")
    }

    func testVoiceVisualHelpBrowserAndCodingCanBeDeferred() {
        XCTAssertTrue(SetupCapability.voice.isOptional)
        XCTAssertTrue(SetupCapability.visualHelp.isOptional)
        XCTAssertTrue(SetupCapability.browserIntegration.isOptional)
        XCTAssertTrue(SetupCapability.codingAgent.isOptional)
        XCTAssertFalse(SetupCapability.conversation.isOptional)
        XCTAssertFalse(SetupCapability.computerControl.isOptional)
    }

    func testLegacyProfilesGainCoreConversationCapability() {
        var state = SetupState()
        state.enabledCapabilities = [.voice, .computerControl]
        XCTAssertTrue(state.selectedCapabilities.contains(.conversation))
        XCTAssertTrue(state.selectedCapabilities.contains(.voice))
    }

    func testExplicitGeminiDeferralRemovesConversationAndVoiceRequirements() {
        var state = SetupState()
        state.enabledCapabilities = SetupCapability.recommended
        state.conversationSkipped = true
        XCTAssertFalse(state.selectedCapabilities.contains(.conversation))
        XCTAssertFalse(state.selectedCapabilities.contains(.voice))
        XCTAssertTrue(state.selectedCapabilities.contains(.computerControl))
        state.enabledCapabilities = []
        XCTAssertTrue(SetupReadiness.canFinish(enabled: state.selectedCapabilities, checks: [],
                                               allowNoRequired: state.conversationSkipped))
    }

    func testTextConversationCanFinishWhenVoiceIsUnavailable() {
        let enabled: Set<SetupCapability> = [.conversation, .computerControl, .voice]
        let checks = [c(.geminiCredential, .conversation, .verified), c(.geminiInference, .conversation, .verified),
                      c(.accessibility, .computerControl, .verified), c(.automation, .computerControl, .verified),
                      c(.geminiLive, .voice, .actionRequired), c(.microphone, .voice, .actionRequired),
                      c(.speakerPlayback, .voice, .actionRequired)]
        XCTAssertTrue(SetupReadiness.canFinish(enabled: enabled, checks: checks))
        XCTAssertFalse(SetupReadiness.canFinish(enabled: enabled, checks: [
            c(.geminiCredential, .conversation, .verified), c(.geminiInference, .conversation, .actionRequired),
            c(.accessibility, .computerControl, .verified), c(.automation, .computerControl, .verified),
            c(.geminiLive, .voice, .actionRequired), c(.microphone, .voice, .actionRequired),
            c(.speakerPlayback, .voice, .actionRequired)
        ]))
    }

    func testFailedOrDisconnectedOptionalExtrasNeverBlockFinish() {
        let enabled: Set<SetupCapability> = [.conversation, .computerControl, .browserIntegration, .codingAgent]
        let checks = [c(.geminiCredential, .conversation, .verified), c(.geminiInference, .conversation, .verified),
                      c(.accessibility, .computerControl, .verified), c(.automation, .computerControl, .verified),
                      c(.browserCompanion, .browserIntegration, .failed), c(.codingAgent, .codingAgent, .actionRequired)]
        XCTAssertTrue(SetupReadiness.canFinish(enabled: enabled, checks: checks))
    }

    func testRequiredChecksStayEnforcedAlongsideOptional() {
        let enabled: Set<SetupCapability> = [.conversation, .computerControl, .browserIntegration]
        let checks = [c(.geminiCredential, .conversation, .verified), c(.geminiInference, .conversation, .verified),
                      c(.accessibility, .computerControl, .verified), c(.automation, .computerControl, .actionRequired),
                      c(.browserCompanion, .browserIntegration, .verified)]
        XCTAssertFalse(SetupReadiness.canFinish(enabled: enabled, checks: checks))
    }

    func testOnlyOptionalEnabledCannotFinish() {
        XCTAssertFalse(SetupReadiness.canFinish(enabled: [.browserIntegration],
                                                checks: [c(.browserCompanion, .browserIntegration, .verified)]))
    }
}
