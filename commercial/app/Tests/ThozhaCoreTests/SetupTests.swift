import XCTest
@testable import ThozhaCore

final class SetupTests: XCTestCase {
    func tmp() -> AppPaths { AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("setup-\(UUID().uuidString)")) }

    func testProgressPersistsAndResumes() {
        let p = tmp()
        let a = SetupStore(paths: p)
        a.update { $0.stage = .reasoning; $0.voice = "Kore"; $0.userName = "V"; $0.primary = .init(vendor: .claude, method: .api) }
        let b = SetupStore(paths: p)   // simulated relaunch mid-setup
        XCTAssertEqual(b.state.stage, .reasoning)
        XCTAssertEqual(b.state.voice, "Kore")
        XCTAssertEqual(b.state.primary, .init(vendor: .claude, method: .api))
        XCTAssertFalse(b.state.completed)
    }

    func testGoingBackKeepsConfiguration() {
        let s = SetupStore(paths: tmp())
        s.update { $0.stage = .authentication; $0.assistantName = "Friday"; $0.language = .tanglish }
        s.update { $0.stage = .personalize }
        XCTAssertEqual(s.state.assistantName, "Friday"); XCTAssertEqual(s.state.language, .tanglish)
    }

    func testCustomerSetupChoicesPersistAcrossReopen() {
        let paths = tmp()
        let first = SetupStore(paths: paths)
        first.update {
            $0.stage = .permissions; $0.userName = "Beta Tester"; $0.assistantName = "Thozha"
            $0.voice = "Kore"; $0.style = .professional; $0.language = .tanglish
            $0.liveModel = "models/gemini-3.1-flash-live-preview"; $0.primary = .init(vendor: .openai, method: .api)
            $0.secondary = .init(vendor: .claude, method: .api); $0.allowFallback = true
            $0.allowGeminiModelFallback = false; $0.micSensitivity = 0.7; $0.listeningMode = .wakeWord
            $0.autoListen = false; $0.executionTraceLevel = .basic; $0.captureDiagnosticContent = false
        }
        let reopened = SetupStore(paths: paths).state
        XCTAssertEqual(reopened.stage, .permissions); XCTAssertEqual(reopened.userName, "Beta Tester")
        XCTAssertEqual(reopened.assistantName, "Thozha"); XCTAssertEqual(reopened.voice, "Kore")
        XCTAssertEqual(reopened.style, .professional); XCTAssertEqual(reopened.language, .tanglish)
        XCTAssertEqual(reopened.liveModel, "models/gemini-3.1-flash-live-preview")
        XCTAssertEqual(reopened.primary, .init(vendor: .openai, method: .api))
        XCTAssertEqual(reopened.secondary, .init(vendor: .claude, method: .api))
        XCTAssertTrue(reopened.allowFallback); XCTAssertEqual(reopened.allowGeminiModelFallback, false)
        XCTAssertEqual(reopened.micSensitivity, 0.7); XCTAssertEqual(reopened.listeningMode, .wakeWord)
        XCTAssertEqual(reopened.autoListen, false); XCTAssertEqual(reopened.executionTraceLevel, .basic)
        XCTAssertEqual(reopened.captureDiagnosticContent, false)
    }

    func testFreshOnboardingCanSkipProviderSetupAndReachPermissions() {
        let conversationSkip = SetupNavigation.skipLabel(stage: .conversation, hasGeminiKey: false,
                                                          hasPrimary: false, reasoningReady: false)
        XCTAssertEqual(conversationSkip, "Set up Gemini later")
        XCTAssertEqual(SetupNavigation.next(after: .conversation, skipping: true), .reasoning)

        let reasoningSkip = SetupNavigation.skipLabel(stage: .reasoning, hasGeminiKey: false,
                                                       hasPrimary: false, reasoningReady: false)
        XCTAssertEqual(reasoningSkip, "Set up reasoning later")
        XCTAssertEqual(SetupNavigation.next(after: .reasoning, skipping: true), .permissions)
        XCTAssertEqual(SetupNavigation.skipLabel(stage: .authentication, hasGeminiKey: false,
                                                  hasPrimary: false, reasoningReady: false), "Skip coding setup")
    }

    func testReopenKeepsChoices() {
        let s = SetupStore(paths: tmp())
        s.update { $0.completed = true; $0.stage = .done; $0.voice = "Leda" }
        s.reopen()
        XCTAssertFalse(s.state.completed); XCTAssertEqual(s.state.stage, .welcome); XCTAssertEqual(s.state.voice, "Leda")
    }

    func testSetupFinishRequiresFunctionalResultsForEveryEnabledCapability() {
        let enabled: Set<SetupCapability> = [.conversation, .voice, .computerControl]
        let conversation = [
            SetupCheck(id: .geminiCredential, capability: .conversation, state: .verified, detail: "Credential endpoint verified."),
            SetupCheck(id: .geminiInference, capability: .conversation, state: .actionRequired, detail: "Quota not confirmed; inference not run.")
        ]
        let voice = [
            SetupCheck(id: .geminiLive, capability: .voice, state: .actionRequired, detail: "Live model not tested."),
            SetupCheck(id: .microphone, capability: .voice, state: .verified, detail: "Local capture tested."),
            SetupCheck(id: .speakerPlayback, capability: .voice, state: .verified, detail: "Local output tested.")
        ]
        let ax = SetupCheck(id: .accessibility, capability: .computerControl, state: .actionRequired, detail: "Allow Accessibility.")
        XCTAssertFalse(SetupReadiness.canFinish(enabled: enabled, checks: conversation + voice + [ax]))
        let verifiedConversation = conversation.map { check in
            check.id == .geminiInference
                ? SetupCheck(id: check.id, capability: check.capability, state: .verified, detail: "Tested")
                : check
        }
        XCTAssertTrue(SetupReadiness.canFinish(enabled: enabled, checks: verifiedConversation + voice + [
            SetupCheck(id: .accessibility, capability: .computerControl, state: .verified, detail: "A control was observed."),
            SetupCheck(id: .automation, capability: .computerControl, state: .verified, detail: "Finder responded.")
        ]))
        XCTAssertFalse(SetupReadiness.canFinish(enabled: enabled, checks: conversation + [
            SetupCheck(id: .accessibility, capability: .computerControl, state: .skipped, detail: "Disabled by user."),
            SetupCheck(id: .automation, capability: .computerControl, state: .skipped, detail: "Disabled by user.")
        ]))
        XCTAssertFalse(SetupReadiness.canFinish(enabled: [.conversation], checks: conversation))
    }

    func testTextOnlySetupCanFinishWhenVoiceIsDisabled() {
        let enabled: Set<SetupCapability> = [.conversation]
        let checks = [SetupCheck(id: .geminiCredential, capability: .conversation, state: .verified, detail: "Credential verified."),
                      SetupCheck(id: .geminiInference, capability: .conversation, state: .verified, detail: "Text response verified.")]
        XCTAssertTrue(SetupReadiness.canFinish(enabled: enabled, checks: checks))
    }

    func testVoiceAutostartRequiresVoicePermissionAndBothAudioChecks() {
        XCTAssertFalse(SetupReadiness.canAutoStartVoice(voiceEnabled: false, microphoneGranted: true,
                                                        microphoneTestVerified: true, speakerHeard: true))
        XCTAssertFalse(SetupReadiness.canAutoStartVoice(voiceEnabled: true, microphoneGranted: false,
                                                        microphoneTestVerified: true, speakerHeard: true))
        XCTAssertFalse(SetupReadiness.canAutoStartVoice(voiceEnabled: true, microphoneGranted: true,
                                                        microphoneTestVerified: false, speakerHeard: true))
        XCTAssertFalse(SetupReadiness.canAutoStartVoice(voiceEnabled: true, microphoneGranted: true,
                                                        microphoneTestVerified: true, speakerHeard: false))
        XCTAssertTrue(SetupReadiness.canAutoStartVoice(voiceEnabled: true, microphoneGranted: true,
                                                       microphoneTestVerified: true, speakerHeard: true))
    }

    func testDeniedPermissionRoutesToSettingsInsteadOfRepeatingRequest() {
        XCTAssertEqual(SetupPermissionRecovery.action(granted: true, denied: false), .none)
        XCTAssertEqual(SetupPermissionRecovery.action(granted: false, denied: false), .request)
        XCTAssertEqual(SetupPermissionRecovery.action(granted: false, denied: true), .openSettings)
    }

    func testCapabilitySelectionDefaultsForFreshAndOlderProfiles() throws {
        XCTAssertEqual(SetupState().selectedCapabilities, SetupCapability.recommended)

        let encoded = try JSONEncoder().encode(SetupState())
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        object.removeValue(forKey: "enabledCapabilities")
        let older = try JSONDecoder().decode(SetupState.self, from: JSONSerialization.data(withJSONObject: object))
        XCTAssertNil(older.enabledCapabilities)
        XCTAssertEqual(older.selectedCapabilities, SetupCapability.recommended)
    }

    func testUnconfiguredNeverReady() async {
        let secrets = MemorySecretStore()
        var st = SetupState()
        XCTAssertTrue(ReasoningFactory.make(st, secrets: secrets, cliAllowed: true) is UnconfiguredProvider)
        st.primary = .init(vendor: .claude, method: .api)
        let p = ReasoningFactory.make(st, secrets: secrets, cliAllowed: true)
        XCTAssertTrue(p is UnconfiguredProvider, "no key → not ready")
        do { _ = try await p.complete(system: "", user: "", effort: "low"); XCTFail() } catch {}
        try? secrets.set("k", for: "anthropic")
        XCTAssertTrue(ReasoningFactory.make(st, secrets: secrets, cliAllowed: true) is AnthropicProvider)
    }

    func testCLIExcludedFromCommercial() {
        var st = SetupState(); st.primary = .init(vendor: .openai, method: .cli)
        XCTAssertTrue(ReasoningFactory.make(st, secrets: MemorySecretStore(), cliAllowed: false) is UnconfiguredProvider)
        XCTAssertTrue(ReasoningFactory.make(st, secrets: MemorySecretStore(), cliAllowed: true) is CLIReasoningProvider)
    }

    func testNoSilentFallback() {
        let secrets = MemorySecretStore(); try? secrets.set("a", for: "openai"); try? secrets.set("b", for: "anthropic")
        var st = SetupState(); st.primary = .init(vendor: .openai, method: .api); st.secondary = .init(vendor: .claude, method: .api)
        XCTAssertTrue(ReasoningFactory.make(st, secrets: secrets, cliAllowed: true) is OpenAIProvider, "fallback off by default")
        st.allowFallback = true
        XCTAssertTrue(ReasoningFactory.make(st, secrets: secrets, cliAllowed: true) is FallbackProvider)
    }

    struct Fail: ReasoningProvider { let name = "f"; let e: Error
        func complete(system: String, user: String, effort: String) async throws -> ModelReply { throw e } }
    struct OK: ReasoningProvider { let name = "ok"
        func complete(system: String, user: String, effort: String) async throws -> ModelReply { .init(text: "hi", tokensIn: 0, tokensOut: 0) } }

    func testFallbackNeverBypassesBudget() async {
        let f = FallbackProvider(primary: Fail(e: ProviderError.budgetExceeded), secondary: OK())
        do { _ = try await f.complete(system: "", user: "", effort: ""); XCTFail() } catch { XCTAssertEqual(error as? ProviderError, .budgetExceeded) }
        let g = FallbackProvider(primary: Fail(e: ProviderError.rateLimited), secondary: OK())
        let r = try? await g.complete(system: "", user: "", effort: ""); XCTAssertEqual(r?.text, "hi")
    }

    func testAnthropicParse() throws {
        let d = #"{"content":[{"type":"thinking","thinking":"x"},{"type":"text","text":"READY"}],"usage":{"input_tokens":5,"output_tokens":2}}"#
        let r = try AnthropicProvider.parse(Data(d.utf8))
        XCTAssertEqual(r.text, "READY"); XCTAssertEqual(r.tokensIn, 5)
    }

    func testVoiceCatalogAndPersona() {
        XCTAssertTrue(VoiceCatalog.isValid("Kore")); XCTAssertFalse(VoiceCatalog.isValid("Jarvis2"))
        XCTAssertTrue(VoiceCatalog.all.contains { $0.feminine }); XCTAssertTrue(VoiceCatalog.all.contains { !$0.feminine })
        XCTAssertEqual(Set(VoiceCatalog.all.map(\.id)).count, VoiceCatalog.all.count)
        var s = SetupState(); s.language = .tamil; s.style = .calm
        let t = VoicePersona.instruction(s)
        XCTAssertTrue(t.contains("Tamil")); XCTAssertTrue(t.contains("calmly"))
    }

    func testProviderErrorsExplainedWithoutSecrets() {
        XCTAssertTrue(explainProviderError(ProviderError.rateLimited).contains("429"))
        let e = explainProviderError(ProviderError.http(500, "bad key sk-abcdefghijklmnopqrstuvwxyz123456"))
        XCTAssertFalse(e.contains("abcdefghijklmnop"))
    }

    func testGeminiKeyValidationUsesMockedProviderResponses() async {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GeminiQuotaURLProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { GeminiQuotaURLProtocol.remove(); session.invalidateAndCancel() }

        GeminiQuotaURLProtocol.install { _ in
            .init(status: 200, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        let valid = await validateGeminiKey("fixture-only-key", session: session)
        XCTAssertNil(valid)

        GeminiQuotaURLProtocol.install { _ in
            .init(status: 403, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        let rejected = await validateGeminiKey("fixture-only-key", session: session)
        XCTAssertEqual(rejected, "Key rejected by Google")

        GeminiQuotaURLProtocol.install { _ in
            .init(status: 429, headers: ["Content-Type": "application/json"], body: Data("{}".utf8))
        }
        let limited = await validateGeminiKey("fixture-only-key", session: session)
        XCTAssertEqual(limited, "Gemini returned HTTP 429")
    }

}
