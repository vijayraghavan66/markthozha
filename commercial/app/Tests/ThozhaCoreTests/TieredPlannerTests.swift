import XCTest
@testable import ThozhaCore

final class TieredPlannerTests: XCTestCase {
    final class Fake: ObjectivePlanner, @unchecked Sendable {
        var calls = 0; let fail: Bool
        init(fail: Bool = false) { self.fail = fail }
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            calls += 1; if fail { throw ProviderError.malformed }
            return Plan(steps: [], completion: "value:1")
        }
    }
    let obs = Observation(app: "X", window: "W", elements: [])
    func cfg(_ mode: FastPlannerConfig.Mode, cap: Int, escalate: Bool = true) -> FastPlannerConfig {
        var c = FastPlannerConfig(); c.mode = mode; c.dailyCallCap = cap; c.escalateToPrimary = escalate; return c
    }

    func testDefaultIsOffAndZeroCap() {
        let c = FastPlannerConfig(); XCTAssertEqual(c.mode, .off); XCTAssertEqual(c.dailyCallCap, 0)
        XCTAssertNil(SetupState().fastPlanner)
    }

    func testOffNeverCallsFast() async throws {
        let f = Fake(), p = Fake()
        let t = TieredPlanner(fast: f, primary: p, config: cfg(.off, cap: 100), budget: FastPlannerBudget(url: nil))
        _ = try await t.plan(objective: "o", observation: obs, trace: [], context: "")
        XCTAssertEqual(f.calls, 0); XCTAssertEqual(p.calls, 1); XCTAssertEqual(t.tiersUsed, [.primary])
    }

    func testCapEnforcedThenEscalates() async throws {
        let f = Fake(), p = Fake(), b = FastPlannerBudget(url: nil)
        let t = TieredPlanner(fast: f, primary: p, config: cfg(.gemini, cap: 2), budget: b)
        for _ in 0..<3 { _ = try await t.plan(objective: "o", observation: obs, trace: [], context: "") }
        XCTAssertEqual(f.calls, 2); XCTAssertEqual(p.calls, 1); XCTAssertEqual(t.tiersUsed, [.fast, .fast, .primary])
        XCTAssertEqual(b.usedToday, 2)
    }

    func testNoSilentSwitchWhenEscalationDisabled() async {
        let f = Fake(fail: true), p = Fake()
        let t = TieredPlanner(fast: f, primary: p, config: cfg(.gemini, cap: 5, escalate: false), budget: FastPlannerBudget(url: nil))
        do { _ = try await t.plan(objective: "o", observation: obs, trace: [], context: ""); XCTFail("must throw") } catch {}
        XCTAssertEqual(p.calls, 0)
        let t2 = TieredPlanner(fast: Fake(), primary: p, config: cfg(.gemini, cap: 0, escalate: false), budget: FastPlannerBudget(url: nil))
        do { _ = try await t2.plan(objective: "o", observation: obs, trace: [], context: ""); XCTFail("must throw") } catch {
            XCTAssertEqual(error as? ProviderError, .budgetExceeded)
        }
        XCTAssertEqual(p.calls, 0)
    }

    func testBudgetPersistsAndRollsDaily() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("fpb-\(UUID()).json")
        let b = FastPlannerBudget(url: url, today: { "2026-01-01" })
        XCTAssertTrue(b.reserve(cap: 1)); XCTAssertFalse(b.reserve(cap: 1))
        XCTAssertEqual(FastPlannerBudget(url: url, today: { "2026-01-01" }).usedToday, 1)
        XCTAssertEqual(FastPlannerBudget(url: url, today: { "2026-01-02" }).usedToday, 0)
    }
}
