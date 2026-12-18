import XCTest
@testable import ThozhaCore

final class PlanningFailoverTests: XCTestCase {
    final class Fake: ReasoningProvider, @unchecked Sendable {
        let name: String; let error: Error?; var calls = 0
        init(_ name: String, error: Error? = nil) { self.name = name; self.error = error }
        func complete(system: String, user: String, effort: String) async throws -> ModelReply {
            calls += 1
            if let error { throw error }
            return ModelReply(text: #"{"steps":[],"completion":"done","reason":"\#(name)"}"#, tokensIn: 0, tokensOut: 0)
        }
    }

    func testGemini429FailsOverToCodexOnce() async throws {
        let g = Fake("Gemini", error: ProviderError.rateLimited), c = Fake("Codex CLI")
        let p = PlanningFailoverProvider(chain: [g, c])
        _ = try await p.complete(system: "", user: "", effort: "low")
        XCTAssertEqual(g.calls, 1); XCTAssertEqual(c.calls, 1); XCTAssertEqual(p.servedBy, "Codex CLI")
    }

    func testServerErrorAndTransportFailOver() {
        XCTAssertEqual(PlanningFailoverProvider.classify(ProviderError.http(503, "x")), .failover)
        XCTAssertEqual(PlanningFailoverProvider.classify(URLError(.notConnectedToInternet)), .failover)
        XCTAssertEqual(PlanningFailoverProvider.classify(ProviderError.http(404, "model")), .failover)
    }

    func testBudgetMalformedAndCancelDoNotSwitchEngines() async {
        for err: Error in [ProviderError.budgetExceeded, ProviderError.malformed, CancellationError(), ProviderError.http(400, "bad")] {
            let g = Fake("Gemini", error: err), c = Fake("Codex CLI")
            do { _ = try await PlanningFailoverProvider(chain: [g, c]).complete(system: "", user: "", effort: "low"); XCTFail() }
            catch {}
            XCTAssertEqual(c.calls, 0, "\(err)")
        }
    }

    func testAllFailThrowsLastErrorBounded() async {
        let a = Fake("A", error: ProviderError.rateLimited), b = Fake("B", error: ProviderError.http(502, ""))
        do { _ = try await PlanningFailoverProvider(chain: [a, b]).complete(system: "", user: "", effort: "low"); XCTFail() }
        catch { XCTAssertEqual(error as? ProviderError, .http(502, "")) }
        XCTAssertEqual(a.calls + b.calls, 2)
    }

    /// Production path: the ObjectiveEngine's ModelPlanner plans through the failover chain.
    func testModelPlannerUsesFailoverChain() async throws {
        let g = Fake("Gemini", error: ProviderError.rateLimited), c = Fake("Codex CLI")
        let planner = ModelPlanner(provider: PlanningFailoverProvider(chain: [g, c]))
        let obs = Observation(app: "TextEdit", window: "Untitled", elements: [], menus: [:], checkedMenus: [])
        _ = try await planner.plan(objective: "noop", observation: obs, trace: [], context: "")
        XCTAssertEqual(c.calls, 1)
    }

    /// A Gemini cooldown must not pre-emptively block a task that Codex can still plan.
    func testGeminiCooldownStillAvailableViaCodex() {
        let health = ProviderHealth()
        let now = Date()
        health.recordRateLimit("Gemini", kind: .daily, retryAfter: nil, detail: "quota", latencyMs: 1, retry: false, now: now)
        let gemini = Fake("Gemini")
        let blocked = ObjectiveEngine.providerAvailability(for: ModelPlanner(provider: gemini), health: health, now: now)
        XCTAssertEqual(blocked?.available, false)
        let routed = ObjectiveEngine.providerAvailability(
            for: ModelPlanner(provider: PlanningFailoverProvider(chain: [gemini, Fake("Codex CLI")])), health: health, now: now)
        XCTAssertEqual(routed?.available, true)
    }

    func testChainOrder() {
        let chain = PlanningRoute.chain(gemini: Fake("G"), codex: Fake("C"), apiFallback: Fake("A"))
        XCTAssertEqual(chain.map(\.name), ["G", "A", "C"])
        XCTAssertEqual(PlanningRoute.chain(gemini: nil, codex: Fake("C"), apiFallback: nil).map(\.name), ["C"])
    }
}
