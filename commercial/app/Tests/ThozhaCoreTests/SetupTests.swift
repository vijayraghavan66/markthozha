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

    func testReopenKeepsChoices() {
        let s = SetupStore(paths: tmp())
        s.update { $0.completed = true; $0.stage = .done; $0.voice = "Leda" }
        s.reopen()
        XCTAssertFalse(s.state.completed); XCTAssertEqual(s.state.stage, .welcome); XCTAssertEqual(s.state.voice, "Leda")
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
}
