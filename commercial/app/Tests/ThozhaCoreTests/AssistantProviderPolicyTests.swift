import XCTest
@testable import ThozhaCore

private struct ProviderStub: ReasoningProvider {
    let name: String
    let modelIdentifier: String
    func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        ModelReply(text: name, tokensIn: 1, tokensOut: 1)
    }
}

final class AssistantProviderPolicyTests: XCTestCase {
    func testGeminiIsGeneralPrimaryAndCodexIsNotUsedWithoutExplicitFallback() {
        let general = AssistantProviderPolicy.general(
            gemini: ProviderStub(name: "Gemini", modelIdentifier: "gemini-test"),
            fallback: ProviderStub(name: "Codex CLI", modelIdentifier: "codex"),
            allowFallback: false
        )
        XCTAssertEqual(general.name, "Gemini")
        XCTAssertEqual(general.modelIdentifier, "gemini-test")
    }

    func testMissingGeminiDoesNotSilentlySubstituteSelectedProvider() {
        let general = AssistantProviderPolicy.general(
            gemini: nil,
            fallback: ProviderStub(name: "OpenAI", modelIdentifier: "openai-test"),
            allowFallback: true
        )
        XCTAssertEqual(general.name, "None")
        XCTAssertTrue(general is UnconfiguredProvider)
    }

    func testFallbackRequiresExplicitEnablementAndCodingKeepsSelectedProvider() {
        let gemini = ProviderStub(name: "Gemini", modelIdentifier: "gemini-test")
        let openAI = ProviderStub(name: "OpenAI", modelIdentifier: "openai-test")
        XCTAssertEqual(AssistantProviderPolicy.general(gemini: gemini, fallback: openAI, allowFallback: true).name, "Gemini")
        XCTAssertEqual(AssistantProviderPolicy.coding(selected: openAI).name, "OpenAI")
    }
}
