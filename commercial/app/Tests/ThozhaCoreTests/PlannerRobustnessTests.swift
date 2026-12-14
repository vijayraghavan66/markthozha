import XCTest
@testable import ThozhaCore

private final class VisualRecoveryCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    private var cancelled = false
    func increment() { lock.lock(); value += 1; lock.unlock() }
    var count: Int { lock.lock(); defer { lock.unlock() }; return value }
    func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
}

/// Replays raw model replies (text) through the real decode + validate + repair path.
struct RawPlanner: ObjectivePlanner {
    let replies: [String]
    final class Box: @unchecked Sendable { var i = 0; var contexts: [String] = [] }
    let box = Box()
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        box.contexts.append(context)
        defer { box.i += 1 }
        return try ModelPlanner.decode(replies[min(box.i, replies.count - 1)])
    }
}

struct FlakyPlanner: ObjectivePlanner {
    final class Box: @unchecked Sendable { var i = 0 }
    let box = Box()
    let good: Plan
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        box.i += 1
        if box.i == 1 { throw URLError(.timedOut) }
        return good
    }
}

final class PlannerRobustnessTests: XCTestCase {
    func testBrowserNavigateAcceptsHTTPAndRejectsCredentialURLs() throws {
        try PlanValidator.validate(Plan(steps: [PlanStep(action: "navigate", target: "https://example.com/docs?q=guide")]))
        XCTAssertThrowsError(try PlanValidator.validate(Plan(steps: [PlanStep(action: "navigate", target: "file:///etc/passwd")])) )
        XCTAssertThrowsError(try PlanValidator.validate(Plan(steps: [PlanStep(action: "navigate", target: "https://user:secret@example.com/")])) )
    }
    func testBrowserOpenTabRequiresCredentialFreeHTTPURL() throws {
        try PlanValidator.validate(Plan(steps: [PlanStep(action: "open_tab", target: "https://example.com/new")]))
        XCTAssertThrowsError(try PlanValidator.validate(Plan(steps: [PlanStep(action: "open_tab", target: "file:///etc/passwd")])) )
        XCTAssertThrowsError(try PlanValidator.validate(Plan(steps: [PlanStep(action: "open_tab", target: "https://user:secret@example.com/")])) )
    }
    func testNullTargetDecodesForDone() throws {
        // The exact reply shape that crashed the Calculator objective.
        let p = try ModelPlanner.decode(#"{"steps":[{"action":"done","target":null,"text":null,"expect":null}],"completion":"value:408"}"#)
        XCTAssertEqual(p.steps[0].target, ""); XCTAssertNoThrow(try PlanValidator.validate(p))
    }
    func testNullTargetRejectedForPress() throws {
        let p = try ModelPlanner.decode(#"{"steps":[{"action":"press","target":null}]}"#)
        XCTAssertThrowsError(try PlanValidator.validate(p)) { XCTAssertEqual($0 as? PlanProblem, .missingField(0, "press", "target")) }
    }
    func testMissingTargetAndWrongTypes() throws {
        let p = try ModelPlanner.decode(#"{"steps":[{"action":"key","text":24},{"action":"fail"}],"completion":5}"#)
        XCTAssertEqual(p.steps[0].text, "24"); XCTAssertNil(p.completion)
        XCTAssertNoThrow(try PlanValidator.validate(p))
    }
    func testEmptyStepsAndUnsupported() throws {
        XCTAssertThrowsError(try PlanValidator.validate(try ModelPlanner.decode(#"{"steps":[]}"#)))
        XCTAssertThrowsError(try PlanValidator.validate(try ModelPlanner.decode(#"{"steps":[{"action":"teleport","target":"x"}]}"#)))
        XCTAssertThrowsError(try PlanValidator.validate(try ModelPlanner.decode(#"{"steps":[{"action":"type","target":"text area"}]}"#)))
    }
    func testMalformedJSONThrows() {
        XCTAssertThrowsError(try ModelPlanner.decode("I'm not sure"))
    }

    func testEngineRepairsInvalidPlanWithoutExecutingIt() async {
        let app = FakeApp()
        let pl = RawPlanner(replies: [
            #"{"steps":[{"action":"press","target":null}]}"#,
            #"not json at all"#,
            #"{"steps":[{"action":"menu","target":"File > New","expect":"window:untitled 2"}],"completion":"window:untitled 2"}"#,
        ])
        let r = await ObjectiveEngine(env: app, planner: pl).run(objective: "new doc", app: nil)
        XCTAssertEqual(r.status, .verified)
        XCTAssertEqual(app.presses, ["File > New"], "malformed steps must never execute")
        XCTAssertTrue(pl.box.contexts[1].contains("missing required"))
    }
    func testEngineGivesUpAfterBoundedRepairs() async {
        let app = FakeApp()
        let r = await ObjectiveEngine(env: app, planner: RawPlanner(replies: [#"{"steps":[]}"#])).run(objective: "x", app: nil)
        XCTAssertEqual(r.status, .failed); XCTAssertTrue(app.presses.isEmpty)
    }
    func testTransientProviderErrorRetriedOnce() async {
        let app = FakeApp()
        let good = Plan(steps: [PlanStep(action: "menu", target: "File > New", expect: "window:untitled 2")], completion: "window:untitled 2")
        let r = await ObjectiveEngine(env: app, planner: FlakyPlanner(good: good)).run(objective: "x", app: nil)
        XCTAssertEqual(r.status, .verified)
    }
    func testWaitRefreshesObservationAndContinuesSamePlanBatch() async {
        let app = FakeApp()
        let planner = ScriptPlanner(plans: [Plan(steps: [
            PlanStep(action: "wait", target: "", text: "0.5"),
            PlanStep(action: "menu", target: "Format > Bold", expect: "checked:format > bold")
        ], completion: "checked:format > bold")])
        let engine = ObjectiveEngine(env: app, planner: planner)
        engine.maxPlannerCalls = 2
        let result = await engine.run(objective: "Wait for the document, then bold it", app: "Fake")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(result.plannerCalls, 1)
        XCTAssertEqual(planner.box.i, 1)
        XCTAssertEqual(app.presses, ["Format > Bold"])
    }
    func testVisualRecoveryCanCompleteAXMissingStepOnlyWithFreshProof() async {
        let app = FakeApp()
        let planner = ScriptPlanner(plans: [Plan(steps: [
            PlanStep(action: "click", target: "Invisible toggle", expect: "checked:Format > Bold")
        ], completion: "checked:Format > Bold")])
        let engine = ObjectiveEngine(env: app, planner: planner)
        let recoveryCalls = VisualRecoveryCounter()
        engine.visualRecovery = { _, _, _, _ in
            recoveryCalls.increment()
            app.bold = true
            let fresh = try? await app.observe(app: "Fake")
            return VisualRecoveryResult(actionDispatched: true, observation: fresh, note: "synthetic visual click")
        }
        let result = await engine.run(objective: "Click Visual Bold", app: "Fake")
        XCTAssertEqual(result.status, .verified, result.summary)
        XCTAssertEqual(recoveryCalls.count, 1)
        XCTAssertTrue(app.presses.isEmpty, "the fallback acts through the injected visual executor, not stale AX refs")
        XCTAssertTrue(result.trace.contains { $0.outcome == .verified && $0.note.contains("synthetic visual click") })
    }

    func testVisualRecoveryStopsAfterDispatchedActionWithoutFreshProof() async {
        let app = FakeApp()
        let planner = ScriptPlanner(plans: [Plan(steps: [
            PlanStep(action: "click", target: "Invisible toggle", expect: "checked:Format > Bold")
        ], completion: "checked:Format > Bold")])
        let engine = ObjectiveEngine(env: app, planner: planner)
        let recoveryCalls = VisualRecoveryCounter()
        engine.visualRecovery = { _, observation, _, _ in
            recoveryCalls.increment()
            return VisualRecoveryResult(actionDispatched: true, observation: observation, note: "synthetic visual click")
        }
        let result = await engine.run(objective: "Click Visual Bold", app: "Fake")
        XCTAssertEqual(result.status, .unverified)
        XCTAssertEqual(recoveryCalls.count, 1, "an unverified visual side effect must never be replayed")
        XCTAssertTrue(app.presses.isEmpty)
    }
    func testCancellationAfterVisualDispatchReportsPossibleEffectWithoutRetry() async {
        let app = FakeApp()
        let planner = ScriptPlanner(plans: [Plan(steps: [
            PlanStep(action: "click", target: "Invisible toggle", expect: "checked:Format > Bold")
        ], completion: "checked:Format > Bold")])
        let engine = ObjectiveEngine(env: app, planner: planner)
        let control = VisualRecoveryCounter()
        engine.isCancelled = { control.isCancelled }
        engine.visualRecovery = { _, _, _, _ in
            control.increment(); control.cancel()
            return VisualRecoveryResult(actionDispatched: true, observation: nil, note: "synthetic visual click")
        }
        let result = await engine.run(objective: "Click Visual Bold", app: "Fake")
        XCTAssertEqual(result.status, .cancelled)
        XCTAssertEqual(control.count, 1)
        XCTAssertTrue(result.summary.contains("may have taken effect"))
        XCTAssertTrue(app.presses.isEmpty)
    }
    func testVisualRecoveryRequestsAreBoundedPerObjective() async {
        let app = FakeApp()
        let planner = ScriptPlanner(plans: [
            Plan(steps: [PlanStep(action: "click", target: "Invisible A", expect: "value:done")], completion: "value:done"),
            Plan(steps: [PlanStep(action: "click", target: "Invisible B", expect: "value:done")], completion: "value:done"),
            Plan(steps: [PlanStep(action: "click", target: "Invisible C", expect: "value:done")], completion: "value:done"),
        ])
        let engine = ObjectiveEngine(env: app, planner: planner)
        engine.maxPlannerCalls = 3
        engine.maxVisualRecoveryCalls = 1
        let recoveryCalls = VisualRecoveryCounter()
        engine.visualRecovery = { _, observation, _, _ in
            recoveryCalls.increment()
            return VisualRecoveryResult(actionDispatched: false, observation: observation, note: "visual unavailable")
        }
        _ = await engine.run(objective: "Click the Invisible controls", app: "Fake")
        XCTAssertEqual(recoveryCalls.count, 1, "visual requests are capped to bound captures/provider cost")
        XCTAssertTrue(app.presses.isEmpty)
    }
    func testVisualRecoveryNeverCapturesOrActsBeforeConsequentialApproval() async {
        let app = FakeApp()
        let planner = ScriptPlanner(plans: [Plan(steps: [
            PlanStep(action: "click", target: "Send message", expect: "value:sent")
        ], completion: "value:sent")])
        let engine = ObjectiveEngine(env: app, planner: planner)
        let recoveryCalls = VisualRecoveryCounter()
        engine.requestApproval = { _, _ in false }
        engine.visualRecovery = { _, _, _, _ in
            recoveryCalls.increment()
            return VisualRecoveryResult(actionDispatched: true, observation: nil, note: "must not run")
        }
        let result = await engine.run(objective: "Click Send message", app: "Fake")
        XCTAssertEqual(result.status, .awaitingApproval)
        XCTAssertEqual(recoveryCalls.count, 0)
        XCTAssertTrue(app.presses.isEmpty)
    }
    func testCooldownAdviceUsesConfiguredGeminiModelAndFallbackToggle() {
        let health = ProviderHealth()
        let now = Date()
        let key = ProviderHealth.healthKey(provider: "Gemini", model: "configured-test-model")
        health.recordRateLimit(key, kind: .daily, retryAfter: 3_600, detail: "synthetic cooldown", latencyMs: 0,
                              retry: false, now: now)
        let secrets = MemorySecretStore()
        let withoutFallback = ModelPlanner(provider: GeminiProvider(secrets: secrets, model: "configured-test-model",
                                                                     allowModelFallback: false))
        let blocked = ObjectiveEngine.providerAvailability(for: withoutFallback, health: health, now: now)
        XCTAssertEqual(blocked?.available, false)
        XCTAssertEqual(blocked?.kind, .daily)
        XCTAssertGreaterThan(blocked?.retryAfterSeconds ?? 0, 0)

        let withFallback = ModelPlanner(provider: GeminiProvider(secrets: secrets, model: "configured-test-model",
                                                                  allowModelFallback: true))
        XCTAssertEqual(ObjectiveEngine.providerAvailability(for: withFallback, health: health, now: now)?.available, true)
    }
    func testRepairDoesNotExceedPlannerBudget() async {
        let app = FakeApp()
        let planner = RawPlanner(replies: [#"{"steps":[]}"#])
        let engine = ObjectiveEngine(env: app, planner: planner)
        engine.maxPlannerCalls = 1
        let result = await engine.run(objective: "new doc", app: nil)
        XCTAssertEqual(result.status, .budget)
        XCTAssertEqual(result.plannerCalls, 1)
        XCTAssertEqual(planner.box.i, 1)
        XCTAssertTrue(app.presses.isEmpty)
    }
    func testDisplayedValueIsAFact() {
        let o = Observation(app: "Calculator", window: "Calculator",
                            elements: [UIElement(id: "e0", role: "statictext", label: "\u{200E}408")])
        XCTAssertTrue(o.facts.contains("value:408"))
    }
}

final class PlannerPromptOrderingTests: XCTestCase {
    /// Regression: a chat composer deep in a large web page was truncated out of the planner prompt.
    func testEditableFieldsSurviveTruncation() async throws {
        final class Capture: ReasoningProvider, @unchecked Sendable {
            let name = "capture"; var user = ""
            func complete(system: String, user: String, effort: String) async throws -> ModelReply {
                self.user = user
                return ModelReply(text: #"{"steps":[{"action":"done","target":"","text":"","expect":""}],"completion":"","reason":""}"#, tokensIn: 0, tokensOut: 0)
            }
        }
        var els = (0..<400).map { UIElement(id: "e\($0)", role: "statictext", label: "line \($0)") }
        els.append(UIElement(id: "c", role: "textarea", label: "Ask ChatGPT"))
        let cap = Capture()
        _ = try? await ModelPlanner(provider: cap).plan(objective: "type hi", observation: Observation(app: "Dia", window: "ChatGPT", elements: els),
                                                         trace: [], context: "")
        XCTAssertTrue(cap.user.contains("Ask ChatGPT"))
    }
    func testSaveObjectiveReceivesCurrentDocumentPathButOtherObjectivesDoNot() async throws {
        final class Capture: ReasoningProvider, @unchecked Sendable {
            let name = "capture"; var user = ""
            func complete(system: String, user: String, effort: String) async throws -> ModelReply {
                self.user = user
                return ModelReply(text: #"{"steps":[{"action":"done","target":"","text":"","expect":""}],"completion":"","reason":""}"#, tokensIn: 0, tokensOut: 0)
            }
        }
        let path = "/tmp/Gemini-acceptance.txt"
        let observation = Observation(app: "TextEdit", window: "Gemini-acceptance.txt", elements: [], documentPath: path)
        let capture = Capture(), planner = ModelPlanner(provider: capture)
        _ = try await planner.plan(objective: "Type the result and save it", observation: observation, trace: [], context: "")
        XCTAssertTrue(capture.user.contains("Open document file fact: file:\(path)"))
        _ = try await planner.plan(objective: "Make the current text bold", observation: observation, trace: [], context: "")
        XCTAssertFalse(capture.user.contains(path), "document paths are sent only when saving is requested")
    }
}
