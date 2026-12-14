import XCTest
@testable import ThozhaCore

final class IntelligenceRecoveryTests: XCTestCase {
    final class CountingEnv: DesktopEnvironment, @unchecked Sendable {
        var observes = 0, performed: [String] = []
        var value = "0"
        func observe(app: String?) async throws -> Observation {
            observes += 1
            return Observation(app: "Calculator", window: "Calculator",
                               elements: [UIElement(id: "d", role: "statictext", label: value)])
        }
        func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
            performed.append(step.text ?? step.target)
            if step.text == "=" { value = "1702" }
            return true
        }
    }
    struct BatchPlanner: ObjectivePlanner {
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            Plan(steps: [PlanStep(action: "key", target: "", text: "escape"), PlanStep(action: "key", target: "", text: "37*46"),
                         PlanStep(action: "key", target: "", text: "=")], completion: "value:1702")
        }
    }

    struct RateLimitedPlanner: ObjectivePlanner {
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            throw ProviderError.rateLimited
        }
    }
    final class RateLimitAfterActionPlanner: ObjectivePlanner, @unchecked Sendable {
        private let lock = NSLock(); private var calls = 0
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
            let call = lock.withLock { calls += 1; return calls }
            if call == 1 { return Plan(steps: [PlanStep(action: "key", target: "", text: "a")]) }
            throw ProviderError.rateLimited
        }
    }

    /// One plan, predictable keystrokes executed back to back without a rescan per step.
    func testBatchedKeyStepsSkipPerStepObservation() async {
        let env = CountingEnv()
        let r = await ObjectiveEngine(env: env, planner: BatchPlanner()).run(objective: "37 × 46", app: "Calculator")
        XCTAssertEqual(r.status, .verified)
        XCTAssertEqual(r.plannerCalls, 1)
        XCTAssertEqual(env.performed.count, 3)
        XCTAssertEqual(env.observes, 2, "initial observation + final verification only")
        XCTAssertNotNil(r.firstActionMs)
        XCTAssertEqual(r.interActionMs.count, 2)
    }

    func testBindingStepsStillRevalidate() {
        XCTAssertTrue(ObjectiveEngine.needsFreshObservation(PlanStep(action: "press", target: "OK")))
        XCTAssertTrue(ObjectiveEngine.needsFreshObservation(PlanStep(action: "menu", target: "File > Save…")))
        XCTAssertTrue(ObjectiveEngine.needsFreshObservation(PlanStep(action: "type", target: "Name", text: "x")))
        XCTAssertFalse(ObjectiveEngine.needsFreshObservation(PlanStep(action: "type", target: "", text: "x")))
        XCTAssertFalse(ObjectiveEngine.needsFreshObservation(PlanStep(action: "key", target: "", text: "cmd+s")))
    }

    func testExecutionHistoryIsPerConversation() {
        let h = ExecutionHistory()
        let r = ObjectiveResult(status: .verified, summary: "ok",
                                trace: [TraceEntry(step: PlanStep(action: "key", target: "", text: "37*46="), outcome: .executed, ms: 3, note: "")],
                                plannerCalls: 1, observations: 2)
        h.record("A", objective: "calculate 37 × 46", app: "Calculator", result: r)
        XCTAssertTrue(h.contextBlock("A").contains("calculate 37 × 46"))
        XCTAssertTrue(h.contextBlock("A").contains("37*46="))
        XCTAssertEqual(h.contextBlock("B"), "", "another conversation must not inherit this objective")
        XCTAssertEqual(h.lastApp("A"), "Calculator")
    }

    func testRateLimitBeforeFirstActionSuspendsWithZeroStepTrace() async {
        let env = CountingEnv()
        let result = await ObjectiveEngine(env: env, planner: RateLimitedPlanner()).run(objective: "Open Calculator", app: "Calculator")
        XCTAssertTrue(result.suspendedByRateLimit)
        XCTAssertTrue(result.trace.isEmpty)
        XCTAssertTrue(env.performed.isEmpty)
    }

    func testRateLimitAfterActionPreservesPartialTraceForReviewOnly() async {
        let env = CountingEnv()
        let result = await ObjectiveEngine(env: env, planner: RateLimitAfterActionPlanner()).run(objective: "Type A then save", app: "TextEdit")
        XCTAssertTrue(result.suspendedByRateLimit)
        XCTAssertEqual(result.trace.count, 1)
        XCTAssertEqual(result.trace.first?.outcome, .executed)
        XCTAssertEqual(env.performed, ["a"])
    }

    func testScreenQuestionClassification() {
        XCTAssertEqual(ScreenQuestion.classify("Can you see my screen?"), .capability)
        XCTAssertEqual(ScreenQuestion.classify("Do you have access to my screen"), .capability)
        XCTAssertEqual(ScreenQuestion.classify("What is on my screen?"), .describe)
        XCTAssertEqual(ScreenQuestion.classify("what's on the screen"), .describe)
        XCTAssertEqual(ScreenQuestion.classify("Look at my screen"), .describe)
        XCTAssertNil(ScreenQuestion.classify("Open Safari and go to YouTube"))
        XCTAssertNil(ScreenQuestion.classify("can you see why my screen saver fails"))
    }

    func testCapabilitySummaryIsHonest() {
        XCTAssertTrue(ScreenCapabilities(accessibility: true, screenRecording: false, frontmostApp: nil, visionAvailable: true).summary.contains("Screen Recording permission is off"))
        XCTAssertTrue(ScreenCapabilities(accessibility: false, screenRecording: false, frontmostApp: nil, visionAvailable: true).summary.hasPrefix("No."))
        let full = ScreenCapabilities(accessibility: true, screenRecording: true, frontmostApp: "Safari", visionAvailable: true)
        XCTAssertEqual(full.toolResult["can_capture_and_understand_pixels"] as? Bool, true)
        XCTAssertEqual(full.toolResult["continuous_watching"] as? Bool, false)
    }
}
