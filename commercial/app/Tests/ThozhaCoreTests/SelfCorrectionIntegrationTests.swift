import XCTest
@testable import ThozhaCore

// Production-path self-correction tests: every scenario runs the real `ObjectiveEngine.run`
// against a deterministic scripted app (state machine) and a scripted planner.

/// Deterministic app fixture. `observeHook`/`performHook` mutate state; everything is recorded.
private final class SCFixtureApp: DesktopEnvironment, @unchecked Sendable {
    var app = "Editor"
    var window = "Doc — Edited"
    var elements: [UIElement] = [UIElement(id: "save", role: "button", label: "Save")]
    var menus: [String: Bool] = [:]
    var dialog: ModalDialog?
    var terminated: Bool?
    var frontOverride: [String] = []          // queued front-app names returned by successive observes
    var performed: [String] = []
    var activated: [String] = []
    var observes = 0
    var onPerform: (SCFixtureApp, PlanStep, UIElement?) throws -> Bool = { _, _, _ in true }

    func activate(app: String) async -> Bool { activated.append(app); return true }
    func observe(app: String?) async throws -> Observation {
        observes += 1
        let front = frontOverride.isEmpty ? self.app : frontOverride.removeFirst()
        return Observation(app: front, window: front == self.app ? window : "\(front) window", elements: front == self.app ? elements : [],
                           menus: front == self.app ? menus : [:], dialog: front == self.app ? dialog : nil, appTerminated: terminated)
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        performed.append("\(step.action):\(step.target)\(element.map { "@\($0.id)" } ?? "")")
        return try onPerform(self, step, element)
    }
}

/// Scripted planner: `script` receives (round, observation, context) and returns a plan. Contexts are kept.
private final class SCPlanner: ObjectivePlanner, @unchecked Sendable {
    var contexts: [String] = []
    var calls = 0
    let script: (Int, Observation, String) throws -> Plan
    init(_ script: @escaping (Int, Observation, String) throws -> Plan) { self.script = script }
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        calls += 1; contexts.append(context)
        return try script(calls, observation, context)
    }
}

private func axError(_ code: Int) -> NSError { NSError(domain: "com.thozha.ax.action", code: code) }
private let savedDone = Plan(steps: [PlanStep(action: "done", target: "")], completion: "window:doc — saved")

final class SelfCorrectionIntegrationTests: XCTestCase {

    private func engine(_ env: SCFixtureApp, _ planner: SCPlanner) -> ObjectiveEngine {
        let e = ObjectiveEngine(env: env, planner: planner)
        e.maxDuration = 20
        return e
    }

    // MARK: stale references / strategy alternatives

    func testStaleAccessibilityReferenceIsReboundFromFreshObservation() async {
        let env = SCFixtureApp()
        var first = true
        env.onPerform = { app, step, el in
            if first { first = false; app.elements = [UIElement(id: "save2", role: "button", label: "Save")]; throw axError(6) }
            if el?.id == "save2" { app.window = "Doc — Saved"; return true }
            throw axError(6)
        }
        let p = SCPlanner { _, o, _ in o.window.hasSuffix("Saved") ? savedDone : Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved") }
        let r = await engine(env, p).run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(env.performed, ["press:Save@save", "press:Save@save2"], "fresh reference used once, no menu or duplicate")
        XCTAssertEqual(r.recovery?.attemptedMethods, ["rebind"])
    }

    func testFailedClickFallsBackToSafeVisualTargetingAndVerifiesFromAX() async {
        let env = SCFixtureApp()
        env.onPerform = { _, _, _ in throw axError(1) }   // AX press never delivered; no menu equivalent
        var visualCalls = 0
        let p = SCPlanner { _, o, _ in o.window.hasSuffix("Saved") ? savedDone : Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved") }
        let e = engine(env, p)
        e.visualRecovery = { step, obs, _, _ in
            visualCalls += 1
            env.window = "Doc — Saved"
            var after = obs; after.window = "Doc — Saved"
            return VisualRecoveryResult(actionDispatched: true, observation: after, note: "visual click", durationMs: 5)
        }
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(visualCalls, 1, "visual fallback used exactly once")
        XCTAssertEqual(env.performed, ["press:Save@save"], "the undelivered AX press is not retried")
        XCTAssertEqual(r.recovery?.attemptedMethods, ["visual"])
    }

    func testVisualFallbackNeverUsedAfterPossiblyDeliveredFailure() async {
        let env = SCFixtureApp()
        env.onPerform = { _, _, _ in throw axError(99) }
        var visualCalls = 0
        let p = SCPlanner { _, _, _ in Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved") }
        let e = engine(env, p)
        e.visualRecovery = { _, _, _, _ in visualCalls += 1; return nil }
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertEqual(visualCalls, 0)
        XCTAssertEqual(env.performed.filter { $0.hasPrefix("press:Save") }.count, 1, "uncertain consequential press never repeated")
        XCTAssertEqual(r.recovery?.diagnoses.first?.kind, .uncertainOutcome)
    }

    func testDisabledControlLeadsToGenuinelyDifferentKeyboardStrategy() async {
        let env = SCFixtureApp()
        env.elements = [UIElement(id: "b", role: "button", label: "Bold", enabled: false)]
        env.onPerform = { app, step, _ in
            if step.action == "key" { app.window = "Doc — Bold"; return true }
            return false
        }
        let p = SCPlanner { round, o, ctx in
            if o.window.hasSuffix("Bold") { return Plan(steps: [PlanStep(action: "done", target: "")], completion: "window:doc — bold") }
            if ctx.contains("disabled_control") { return Plan(steps: [PlanStep(action: "key", target: "", text: "cmd+b", expect: "window:doc — bold")], completion: "window:doc — bold") }
            return Plan(steps: [PlanStep(action: "menu", target: "Format > Bold")], completion: "window:doc — bold")
        }
        env.menus = ["Format > Bold": false]
        let r = await engine(env, p).run(objective: "make the text bold", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(env.performed, ["key:"], "disabled menu was never dispatched; keyboard used once")
        XCTAssertTrue(p.contexts.dropFirst().first?.contains("Approaches that failed") == true, "failure evidence reached the planner")
    }

    // MARK: dialogs, focus, contradictions

    func testUnexpectedErrorDialogContradictsApparentSuccess() async {
        let env = SCFixtureApp()
        env.elements = [UIElement(id: "x", role: "button", label: "Export")]
        env.onPerform = { app, _, _ in
            app.window = "Doc — Exporting"
            app.dialog = ModalDialog(title: "Export failed: disk is full", buttons: ["OK"], defaultButton: nil, hasTextInput: false)
            return true
        }
        let p = SCPlanner { round, _, _ in
            round == 1 ? Plan(steps: [PlanStep(action: "press", target: "Export")], completion: "window:doc — exported")
                       : Plan(steps: [PlanStep(action: "fail", target: "")], reason: "export failed")
        }
        let r = await engine(env, p).run(objective: "export the document", app: "Editor")
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertEqual(r.trace.first?.outcome, .unverified)
        XCTAssertTrue(r.trace.first?.note.hasPrefix("contradicted") == true, r.trace.first?.note ?? "")
        XCTAssertTrue(r.recovery?.diagnoses.contains { $0.kind == .unexpectedDialog || $0.kind == .contradicted } == true)
        XCTAssertEqual(env.performed.count, 1)
    }

    func testAppQuittingAfterActionIsContradictedNotSuccess() async {
        let env = SCFixtureApp()
        env.onPerform = { app, _, _ in app.terminated = true; app.window = "Doc — Saved"; return true }
        let p = SCPlanner { _, _, _ in Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved") }
        let r = await engine(env, p).run(objective: "save the document", app: "Editor")
        XCTAssertNotEqual(r.status, .verified, r.summary)
        XCTAssertTrue(r.recovery?.diagnoses.contains { $0.kind == .appStateChanged || $0.kind == .contradicted } == true)
        XCTAssertEqual(env.performed.count, 1)
    }

    func testIncorrectApplicationFocusIsCorrectedBeforeActing() async {
        let env = SCFixtureApp()
        env.onPerform = { app, _, _ in app.window = "Doc — Saved"; return true }
        let p = SCPlanner { round, o, _ in
            if o.window.hasSuffix("Saved") { return savedDone }
            return round == 1 ? Plan(steps: [PlanStep(action: "wait", target: "", text: "0.5")], completion: "window:doc — saved")
                              : Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved")
        }
        // Round 1 sees Editor; the wait's observation and the next round see Finder in front.
        env.frontOverride = ["Editor", "Finder", "Finder"]
        let r = await engine(env, p).run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertFalse(env.performed.contains { $0.contains("Finder") })
        XCTAssertGreaterThanOrEqual(env.activated.filter { $0 == "Editor" }.count, 2, "target re-activated after focus moved")
        XCTAssertTrue(r.recovery?.diagnoses.contains { $0.kind == .wrongApplication } == true)
    }

    // MARK: planning

    func testIncorrectInitialPlanIsRevisedWithEvidenceAndNotRepeated() async {
        let env = SCFixtureApp()
        env.onPerform = { app, step, _ in if step.target == "Save" { app.window = "Doc — Saved" }; return true }
        let p = SCPlanner { round, o, ctx in
            if o.window.hasSuffix("Saved") { return savedDone }
            if ctx.contains("press store") { return Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved") }
            return Plan(steps: [PlanStep(action: "press", target: "Store")], completion: "window:doc — saved")
        }
        let r = await engine(env, p).run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(env.performed, ["press:Save@save"])
        XCTAssertEqual(r.recovery?.diagnoses.first?.kind, .missingControl)
    }

    func testRevisedPlanRepeatingFailedApproachIsRejectedAndRecoveryStops() async {
        let env = SCFixtureApp()
        env.elements = [UIElement(id: "s", role: "button", label: "Apply")]
        env.onPerform = { _, _, _ in throw axError(99) }   // may have been delivered
        let p = SCPlanner { _, _, _ in Plan(steps: [PlanStep(action: "press", target: "Apply")], completion: "value:applied") }
        let r = await engine(env, p).run(objective: "apply the settings", app: "Editor")
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertEqual(env.performed.count, 1, "the uncertain Apply is never dispatched twice")
        XCTAssertTrue(r.summary.contains("Recovery stopped"), r.summary)
    }

    func testRepeatedUnsuccessfulStrategiesAreBounded() async {
        let env = SCFixtureApp()
        let p = SCPlanner { round, _, _ in Plan(steps: [PlanStep(action: "press", target: "Option \(round)")], completion: "value:done") }
        let r = await engine(env, p).run(objective: "finish the setup", app: "Editor")
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertTrue(env.performed.isEmpty)
        XCTAssertLessThanOrEqual(p.calls, 4, "recovery is bounded, not endless")
        XCTAssertFalse(r.summary.isEmpty)
    }

    func testProviderFailureStopsWithoutActionAndIsDiagnosed() async {
        let env = SCFixtureApp()
        let p = SCPlanner { _, _, _ in throw ProviderError.http(503, "unavailable") }
        let r = await engine(env, p).run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .failed)
        XCTAssertTrue(env.performed.isEmpty)
        XCTAssertEqual(r.recovery?.diagnoses.last?.kind, .provider)
    }

    func testPermissionFailureIsNotRetriedWithOtherMethods() async {
        let env = SCFixtureApp()
        env.menus = ["File > Save": true]
        env.onPerform = { _, _, _ in throw NSError(domain: "com.thozha.browser", code: 0, userInfo: nil) }
        // Direct diagnosis of a permission category: non-recoverable → budget stop reason.
        var m = RecoveryMemory()
        m.recordFailure(step: PlanStep(action: "press", target: "Save"),
                        diagnosis: FailureDiagnoser.diagnose(.dispatch(category: "accessibility_permission_denied"), step: nil, before: nil, fresh: nil, expectedApp: nil), state: nil)
        XCTAssertEqual(m.diagnoses.last?.kind, .permission)
        XCTAssertNotNil(RecoveryBudget().stopReason(m))
    }

    // MARK: multi-app, partial progress, cancellation, restart

    func testMultiApplicationWorkflowMovesFocusAnchorWithVerifiedOpenApp() async {
        let env = SCFixtureApp()
        env.app = "Finder"; env.window = "Downloads"
        env.onPerform = { app, step, _ in
            if step.action == "open_app" { app.app = "Notes"; app.window = "Notes"; app.elements = [UIElement(id: "n", role: "button", label: "New Note")] }
            if step.target == "New Note" { app.window = "Notes — New" }
            return true
        }
        let p = SCPlanner { _, o, _ in
            if o.app == "Finder" { return Plan(steps: [PlanStep(action: "open_app", target: "Notes")], completion: "window:notes — new") }
            if o.window == "Notes — New" { return Plan(steps: [PlanStep(action: "done", target: "")], completion: "window:notes — new") }
            return Plan(steps: [PlanStep(action: "press", target: "New Note")], completion: "window:notes — new")
        }
        let r = await engine(env, p).run(objective: "open Notes and create a new note", app: "Finder")
        XCTAssertEqual(r.status, .verified, r.summary)
        XCTAssertEqual(env.performed, ["open_app:Notes", "press:New Note@n"])
        XCTAssertFalse(r.recovery?.diagnoses.contains { $0.kind == .wrongApplication } ?? false, "verified app switch is not a focus error")
    }

    func testPartialCompletionPreservesVerifiedStepsWhenRecoveryStops() async {
        let env = SCFixtureApp()
        env.elements = [UIElement(id: "a", role: "button", label: "Step One"), UIElement(id: "b", role: "button", label: "Step Two")]
        env.onPerform = { app, step, _ in
            if step.target == "Step One" { app.window = "One done"; return true }
            throw axError(99)
        }
        let p = SCPlanner { _, o, _ in
            o.window == "One done" ? Plan(steps: [PlanStep(action: "press", target: "Step Two")], completion: "window:two done")
                                   : Plan(steps: [PlanStep(action: "press", target: "Step One", expect: "window:one done")], completion: "window:two done")
        }
        let r = await engine(env, p).run(objective: "do step one and step two", app: "Editor")
        XCTAssertNotEqual(r.status, .verified)
        XCTAssertEqual(r.recovery?.verified.map(\.target), ["Step One"], "verified progress is preserved")
        XCTAssertEqual(env.performed.filter { $0.hasPrefix("press:Step One") }.count, 1)
        XCTAssertEqual(env.performed.filter { $0.hasPrefix("press:Step Two") }.count, 1)
        XCTAssertNotNil(r.recovery?.stopReason)
    }

    func testCancellationDuringReplanningTakesNoLateAction() async {
        let env = SCFixtureApp()
        let cancelled = SCFlag()
        let p = SCPlanner { round, _, _ in
            if round == 2 { cancelled.set() }   // user cancels while the revised plan is being generated
            return Plan(steps: [PlanStep(action: "press", target: round == 1 ? "Missing" : "Save")], completion: "window:doc — saved")
        }
        let e = engine(env, p)
        e.isCancelled = { cancelled.value }
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .cancelled)
        XCTAssertTrue(env.performed.isEmpty, "the plan that arrived after cancellation was never executed")
    }

    func testCancellationRightAfterDispatchIsNeverReplayedOrReportedSuccessful() async {
        let env = SCFixtureApp()
        let cancelled = SCFlag()
        env.onPerform = { app, _, _ in app.window = "Doc — Saved"; cancelled.set(); return true }
        let p = SCPlanner { _, _, _ in Plan(steps: [PlanStep(action: "press", target: "Save")], completion: "window:doc — saved") }
        let e = engine(env, p)
        e.isCancelled = { cancelled.value }
        let r = await e.run(objective: "save the document", app: "Editor")
        XCTAssertEqual(r.status, .cancelled)
        XCTAssertEqual(env.performed.count, 1)
        XCTAssertEqual(r.trace.last?.outcome, .cancelled)
    }

    func testInterruptedRunPersistsMemoryAndRestartResumesWithoutRepeatingWork() async throws {
        let store = TaskStore(paths: tmpPaths())
        let task = store.create(objective: "do step one and step two", role: "computer", conversation: "c")
        let env = SCFixtureApp()
        env.elements = [UIElement(id: "a", role: "button", label: "Step One"), UIElement(id: "b", role: "button", label: "Step Two")]
        let interrupt = SCFlag(), phase2 = SCFlag()
        env.onPerform = { app, step, _ in
            if step.target == "Step One" { app.window = "One done" }
            if step.target == "Step Two" { app.window = "Two done" }
            return true
        }
        let planner = SCPlanner { _, o, ctx in
            if o.window == "One done", !phase2.value { interrupt.set() }   // restart while replanning
            if o.window == "Two done" { return Plan(steps: [PlanStep(action: "done", target: "")], completion: "window:two done") }
            // A naive planner that would restart from scratch unless told otherwise.
            if ctx.contains("do NOT repeat") || o.window == "One done" {
                return Plan(steps: [PlanStep(action: "press", target: "Step Two", expect: "window:two done")], completion: "window:two done")
            }
            return Plan(steps: [PlanStep(action: "press", target: "Step One", expect: "window:one done")], completion: "window:two done")
        }
        // Run 1: interrupted (Thozha restart) while planning after the verified first step.
        let e1 = engine(env, planner)
        e1.isCancelled = { interrupt.value }
        e1.onRecoveryMemory = { memory in
            let steps = memory.checkpointSteps
            let cp = ComputerObjectiveCheckpoint(objective: "do step one and step two", app: "Editor", steps: steps.count, completed: steps, recovery: memory)
            let encoded = String(decoding: try! JSONEncoder().encode(cp), as: UTF8.self)
            store.update(task.id) { $0.checkpoint = encoded; $0.resumable = ObjectiveRecoveryPolicy.isSafeToContinue(steps) }
        }
        let r1 = await e1.run(objective: "do step one and step two", app: "Editor")
        XCTAssertEqual(r1.status, .cancelled)
        store.setState(task.id, .paused, result: "interrupted")

        // Restart: the persisted checkpoint is decoded and gated by a fresh observation.
        let saved = try XCTUnwrap(store.get(task.id))
        let cp = try XCTUnwrap(ComputerResume.decodeCheckpoint(saved.checkpoint))
        XCTAssertEqual(cp.recovery?.verified.map(\.target), ["Step One"])
        XCTAssertFalse(saved.checkpoint?.contains("Doc") ?? true, "no screen content beyond app/window summary is persisted")
        let outcome = await ComputerResume.prepare(task: saved, store: store, env: env)
        guard case .resume(_, _, _, let context) = outcome else { return XCTFail("\(outcome)") }

        // Run 2: resumes from the verified checkpoint with the restored memory.
        phase2.set()
        env.window = "Doc — Edited"   // even if the screen looks like the start, step one is not redone
        let e2 = engine(env, planner)
        e2.seedRecovery = cp.recovery
        let r2 = await e2.run(objective: "do step one and step two", app: "Editor", context: context)
        XCTAssertEqual(r2.status, .verified, r2.summary)
        XCTAssertEqual(env.performed.filter { $0.hasPrefix("press:Step One") }.count, 1, "verified step one never repeated after restart")
        XCTAssertEqual(env.performed.filter { $0.hasPrefix("press:Step Two") }.count, 1)
    }

    // MARK: diagnosis & verification units on real evidence

    func testOutcomeAssessorFiveWayClassification() throws {
        let step = PlanStep(action: "press", target: "Save")
        let before = Observation(app: "A", window: "W", elements: [])
        var renamed = before; renamed.window = "W2"
        XCTAssertEqual(OutcomeAssessor.assess(step: step, before: before, after: renamed), .verifiedSuccess)
        XCTAssertEqual(OutcomeAssessor.assess(step: step, before: before, after: before), .unknown)
        var mine = before; mine.ownedByAssistant = true
        XCTAssertEqual(OutcomeAssessor.assess(step: step, before: before, after: mine), .contradicted)
        var err = before; err.dialog = ModalDialog(title: "The operation couldn’t be completed", buttons: ["OK"], defaultButton: "OK", hasTextInput: false)
        XCTAssertEqual(OutcomeAssessor.assess(step: step, before: before, after: err), .verifiedFailure)
        XCTAssertEqual(OutcomeAssessor.assess(step: step, before: before, after: renamed, policyBlocked: true), .blocked)
        var ocr = before; ocr.elements = [UIElement(id: "o", role: OCRAugmentedEnvironment.role, label: "Saved")]
        XCTAssertEqual(OutcomeAssessor.assess(step: step, before: before, after: ocr), .unknown, "OCR alone never proves success")

        let url = FileManager.default.temporaryDirectory.appendingPathComponent("sc-\(UUID().uuidString).txt")
        let start = Date().addingTimeInterval(-1)
        try Data("old".utf8).write(to: url)
        let old = try Data(contentsOf: url)
        XCTAssertEqual(OutcomeAssessor.assessFile(path: url.path, since: start, before: old), .contradicted, "unchanged bytes")
        try Data("new text".utf8).write(to: url)
        XCTAssertEqual(OutcomeAssessor.assessFile(path: url.path, since: start, before: old, mustContain: "new"), .verifiedSuccess)
        XCTAssertEqual(OutcomeAssessor.assessFile(path: url.path, since: start, before: old, mustContain: "absent"), .verifiedFailure)
        XCTAssertEqual(OutcomeAssessor.assessFile(path: url.path, since: Date().addingTimeInterval(60), before: old), .unknown)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(OutcomeAssessor.assessFile(path: url.path, since: start, before: old), .verifiedFailure)
    }

    func testDiagnoserClassifiesAllFailureKindsFromEvidence() {
        let o = Observation(app: "Editor", window: "W", elements: [UIElement(id: "1", role: "button", label: "Go", enabled: false)], menus: ["F > X": false])
        func k(_ s: FailureSignal, step: PlanStep? = nil, before: Observation? = nil, fresh: Observation? = nil, app: String? = "Editor") -> FailureKind {
            FailureDiagnoser.diagnose(s, step: step, before: before, fresh: fresh, expectedApp: app).kind
        }
        XCTAssertEqual(k(.dispatch(category: "ax_reference_expired")), .staleReference)
        XCTAssertEqual(k(.targetMissing, step: PlanStep(action: "press", target: "Go"), fresh: o), .disabledControl)
        XCTAssertEqual(k(.targetMissing, step: PlanStep(action: "press", target: "Nope"), fresh: o), .missingControl)
        XCTAssertEqual(k(.menuUnavailable, step: PlanStep(action: "menu", target: "F > X"), fresh: o), .disabledControl)
        var dlg = o; dlg.dialog = ModalDialog(title: "Oops", buttons: [], defaultButton: nil, hasTextInput: false)
        XCTAssertEqual(k(.postconditionUnverified, before: o, fresh: dlg), .unexpectedDialog)
        var other = o; other.app = "Finder"
        XCTAssertEqual(k(.targetMissing, fresh: other), .wrongApplication)
        var quit = o; quit.appTerminated = true
        XCTAssertEqual(k(.postconditionUnverified, fresh: quit), .appStateChanged)
        XCTAssertEqual(k(.planner(category: "provider_http_error")), .provider)
        XCTAssertEqual(k(.dispatch(category: "accessibility_permission_denied")), .permission)
        XCTAssertEqual(k(.dispatch(category: "ax_target_unavailable")), .wrongStrategy)
        XCTAssertEqual(k(.contradicted("x")), .contradicted)
        XCTAssertEqual(k(.dispatch(category: "unknown")), .uncertainOutcome)
        XCTAssertEqual(k(.duplicateRefused), .noProgress)
        XCTAssertEqual(k(.postconditionUnverified, before: o, fresh: o), .wrongStrategy, "accepted action with no screen change")
    }

    func testRecoveryMemoryIsBoundedAndSanitized() throws {
        var m = RecoveryMemory()
        for i in 0..<100 {
            m.recordFailure(step: PlanStep(action: "type", target: "Field \(i)", text: "secret-password-\(i)"),
                            diagnosis: .init(kind: .missingControl, evidence: "e", undelivered: true), state: nil)
            m.noteVerified(TraceEntry(step: PlanStep(action: "press", target: "B\(i)", text: "hunter2"), outcome: .verified, ms: 0, note: ""))
        }
        XCTAssertEqual(m.failedApproaches.count, RecoveryMemory.maxApproaches)
        XCTAssertEqual(m.diagnoses.count, RecoveryMemory.maxDiagnoses)
        XCTAssertEqual(m.verified.count, RecoveryMemory.maxVerified)
        let json = String(decoding: try JSONEncoder().encode(m), as: UTF8.self)
        XCTAssertFalse(json.contains("secret-password") || json.contains("hunter2"), "typed text is never stored")
        XCTAssertEqual(try JSONDecoder().decode(RecoveryMemory.self, from: Data(json.utf8)), m)
    }
}

private final class SCFlag: @unchecked Sendable {
    private let lock = NSLock(); private var v = false
    var value: Bool { lock.lock(); defer { lock.unlock() }; return v }
    func set() { lock.lock(); v = true; lock.unlock() }
}
