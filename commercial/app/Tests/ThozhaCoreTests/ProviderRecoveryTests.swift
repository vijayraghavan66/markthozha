import XCTest
@testable import ThozhaCore

final class ProviderRecoveryTests: XCTestCase {
    private func info(_ id: String, _ methods: [String] = ["generateContent"]) -> GeminiModelInfo {
        GeminiModelInfo(id: id, displayName: id, methods: methods)
    }

    func testFailureClassification() {
        XCTAssertEqual(ProviderFailureKind.classify(ProviderError.http(404, "models/gemini-2.5-flash is not found")), .modelUnavailable)
        XCTAssertEqual(ProviderFailureKind.classify(ProviderError.http(429, "Quota exceeded for quota metric per day")), .quotaExhausted)
        XCTAssertEqual(ProviderFailureKind.classify(ProviderError.rateLimited), .rateLimited)
        XCTAssertEqual(ProviderFailureKind.classify(ProviderError.missingKey("OpenAI")), .missingCredentials)
        XCTAssertEqual(ProviderFailureKind.classify(ProviderError.http(401, "")), .credentialRejected)
        XCTAssertEqual(ProviderFailureKind.classify(text: "Planner unavailable: gemini-2.5-flash: HTTP 404 model_unavailable, openai: missing_credentials, local: not_configured"), .modelUnavailable)
        XCTAssertEqual(ProviderFailureKind.classify(text: "local: not_configured (no local model installed/selected)"), .notConfigured)
    }

    func testDiscoveryParsingAndPlanningRankingExcludesNonTextModels() {
        let json = """
        {"models":[
          {"name":"models/gemini-2.5-flash-native-audio-preview-09-2025","supportedGenerationMethods":["bidiGenerateContent"]},
          {"name":"models/gemini-3.1-flash-lite","supportedGenerationMethods":["generateContent","countTokens"]},
          {"name":"models/gemini-2.5-pro","supportedGenerationMethods":["generateContent"]},
          {"name":"models/text-embedding-004","supportedGenerationMethods":["embedContent"]},
          {"name":"models/gemini-2.5-flash-preview-tts","supportedGenerationMethods":["generateContent"]}
        ],"nextPageToken":"abc"}
        """
        let page = GeminiModelCatalog.parse(Data(json.utf8))
        XCTAssertEqual(page.nextPage, "abc")
        XCTAssertEqual(page.models.count, 5)
        let ranked = GeminiModelCatalog.rankPlanning(page.models)
        XCTAssertEqual(ranked.first, "gemini-3.1-flash-lite")
        XCTAssertFalse(ranked.contains { $0.contains("tts") || $0.contains("audio") || $0.contains("embedding") })
        XCTAssertTrue(ranked.contains("gemini-2.5-pro"))
    }

    func testCandidatesDropConfiguredModelTheKeyCannotUse() {
        let catalog = GeminiModelCatalog()
        catalog.set([info("gemini-3.1-flash-lite"), info("gemini-flash-lite-latest")])
        let c = GeminiProvider.modelCandidates(primary: "gemini-2.5-flash", allowFallback: true, catalog: catalog)
        XCTAssertFalse(c.contains("gemini-2.5-flash"), "an undiscovered model must not be requested (it 404s)")
        XCTAssertEqual(Set(c), ["gemini-3.1-flash-lite", "gemini-flash-lite-latest"])
        // A 404 at runtime removes a discovered model too.
        catalog.markUnavailable("gemini-3.1-flash-lite")
        XCTAssertFalse(GeminiProvider.modelCandidates(primary: "x", allowFallback: true, catalog: catalog).contains("gemini-3.1-flash-lite"))
        // Without discovery, behaviour is unchanged (configured model first).
        XCTAssertEqual(GeminiProvider.modelCandidates(primary: "m", allowFallback: true, catalog: GeminiModelCatalog()).first, "m")
        XCTAssertEqual(GeminiProvider.modelCandidates(primary: "m", allowFallback: false, catalog: catalog), ["m"])
    }

    func testCapabilityHealthIsIndependentAndCoolsDown() {
        let h = CapabilityHealth()
        let t0 = Date()
        h.success(.voice, provider: "Gemini Live", model: "live", now: t0)
        h.failure(.planning, kind: .rateLimited, provider: "Gemini", now: t0)
        XCTAssertEqual(h.status(.voice, now: t0).state, .available, "a planner failure must not mark voice broken")
        XCTAssertEqual(h.status(.planning, now: t0).state, .unavailable)
        XCTAssertFalse(h.isUsable(.planning, now: t0))
        XCTAssertEqual(h.status(.planning, now: t0.addingTimeInterval(31)).state, .unknown, "rate limits cool down and are retried")
        h.failure(.planning, kind: .missingCredentials, provider: "OpenAI", now: t0)
        XCTAssertEqual(h.status(.planning, now: t0.addingTimeInterval(1e6)).state, .unavailable, "missing credentials never auto-clear")
    }

    func testLocalDeterministicAnswers() {
        XCTAssertEqual(LocalDeterministicAnswer.answer("what is 24 * 17"), "408")
        XCTAssertEqual(LocalDeterministicAnswer.answer("calculate 10 + 5 * 3"), "25")
        XCTAssertEqual(LocalDeterministicAnswer.answer("15% of 80"), "12")
        XCTAssertNil(LocalDeterministicAnswer.answer("calculate 2+2 in Calculator"), "explicit app operation stays an objective")
        XCTAssertNil(LocalDeterministicAnswer.answer("calculate 2+2 and save it to a note"), "compound tasks need the planner")
        XCTAssertNil(LocalDeterministicAnswer.answer("open Safari"))
    }

    func testLocalModelSelection() {
        let s = LocalRuntimeProbe.Status(reachable: true, models: ["llama3.1:8b", "nomic-embed-text:latest"],
                                         reasoningModel: "llama3.1:8b", groundingModel: nil, detail: "")
        XCTAssertEqual(LocalRuntimeProbe.chatModels(s.models), ["llama3.1:8b"])
        XCTAssertEqual(LocalRuntimeProbe.effectiveModel(selected: "gone:1b", status: s), "llama3.1:8b", "an uninstalled selection falls back")
        XCTAssertEqual(LocalRuntimeProbe.effectiveModel(selected: "llama3.1:8b", status: s), "llama3.1:8b")
        XCTAssertNil(LocalRuntimeProbe.effectiveModel(selected: "llama3.1:8b",
                                                      status: .init(reachable: false, models: [], reasoningModel: nil, groundingModel: nil, detail: "")))
    }

    func testFailoverTreats404AsRecoverable() {
        XCTAssertEqual(PlanningFailoverProvider.classify(ProviderError.http(404, "not found")), .failover)
        XCTAssertEqual(PlanningFailoverProvider.classify(ProviderError.missingKey("OpenAI")), .failover)
    }
}
