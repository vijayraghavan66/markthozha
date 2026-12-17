import XCTest
@testable import ThozhaCore

/// Exercises the same `ComputerResume.prepare` call AppModel.resumeRateLimitedComputerTask uses,
/// against a real persisted TaskStore and a scripted desktop environment.
private final class ScriptedEnv: DesktopEnvironment, @unchecked Sendable {
    let observation: Observation?
    private(set) var observed = 0
    private(set) var performed = 0
    init(_ o: Observation?) { observation = o }
    func activate(app: String) async -> Bool { true }
    func observe(app: String?) async throws -> Observation {
        observed += 1
        guard let observation else { throw NSError(domain: "ax", code: 1) }
        return observation
    }
    func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool { performed += 1; return true }
}

final class ComputerResumeTests: XCTestCase {
    private func notes(_ text: String) -> Observation {
        Observation(app: "Notes", window: "Notes", elements: [UIElement(id: "1", role: "statictext", label: text)])
    }

    private func pausedTask(_ store: TaskStore, steps: [CheckpointStep]?, count: Int? = nil) throws -> TaskRecord {
        let cp = ComputerObjectiveCheckpoint(objective: "Write a note", app: "Notes", steps: count ?? steps?.count ?? 0, completed: steps)
        let t = store.create(objective: "Write a note", role: "computer", conversation: "c", resumable: true,
                             checkpoint: String(decoding: try JSONEncoder().encode(cp), as: UTF8.self))
        store.setState(t.id, .paused, result: "rate limited")
        return try XCTUnwrap(store.get(t.id))
    }

    func testResumeAfterRateLimitDoesNotRepeatVerifiedSteps() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "press", target: "New Note", expect: "window:notes", outcome: .verified)])
        let env = ScriptedEnv(notes("Ready"))
        let out = await ComputerResume.prepare(task: t, store: store, env: env)
        guard case .resume(_, _, _, let context) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(context.contains("do not repeat") && context.contains("New Note"))
        XCTAssertEqual(env.observed, 1, "fresh observation happens before resuming")
        XCTAssertEqual(env.performed, 0, "preparing a resume never dispatches an action")
        XCTAssertEqual(store.get(t.id)?.state, .running)
        let again = await ComputerResume.prepare(task: try XCTUnwrap(store.get(t.id)), store: store, env: env)
        guard case .refused = again else { return XCTFail("duplicate resume must be refused") }
    }

    func testUncertainConsequentialStepIsNotReplayedWhenResultAbsent() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "press", target: "Send", expect: "value:Sent", outcome: .executed)])
        let out = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(notes("Draft")))
        guard case .refused = out else { return XCTFail("\(out)") }
        XCTAssertEqual(store.get(t.id)?.state, .unverified)
        XCTAssertEqual(store.get(t.id)?.resumable, false)
    }

    func testUncertainStepProvenByFreshObservationContinues() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "press", target: "Send", expect: "value:Sent", outcome: .executed)])
        let out = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(notes("Sent")))
        guard case .resume(_, _, _, let ctx) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(ctx.contains("Send"))
    }

    func testObservationFailureRequiresReview() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "type", target: "Body", expect: "value:hi", outcome: .dispatched)])
        guard case .refused = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(nil)) else { return XCTFail() }
    }

    func testRefusedAndCancelledStepsAreNotTreatedAsCompleted() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "press", target: "Delete", outcome: .refused),
                                              CheckpointStep(action: "press", target: "Archive", outcome: .cancelled)])
        let out = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(notes("x")))
        guard case .resume(_, _, _, let ctx) = out else { return XCTFail("\(out)") }
        XCTAssertFalse(ctx.contains("Delete")); XCTAssertFalse(ctx.contains("Archive"))
    }

    func testLegacyPartialCheckpointWithoutHistoryIsNeverReplayed() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: nil, count: 2)
        guard case .refused = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(notes("x"))) else { return XCTFail() }
    }

    func testWrongFrontmostAppRefuses() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "press", target: "New", expect: "window:notes", outcome: .verified)])
        let other = Observation(app: "Safari", window: "Safari", elements: [])
        guard case .refused = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(other)) else { return XCTFail() }
        XCTAssertEqual(store.get(t.id)?.state, .paused, "nothing claimed when the app changed")
    }

    func testFinalIdempotentStepWithAbsentPostconditionRetriesOnce() async throws {
        let store = TaskStore(paths: tmpPaths())
        let t = try pausedTask(store, steps: [CheckpointStep(action: "open_app", target: "Notes", expect: "value:Folders", outcome: .dispatched)])
        guard case .retryIdempotent(_, _, _, let step, _) = await ComputerResume.prepare(task: t, store: store, env: ScriptedEnv(notes("x"))) else { return XCTFail() }
        XCTAssertEqual(step.action, "open_app")
    }

    func testCheckableHelper() {
        XCTAssertTrue(ObjectiveRecoveryPolicy.isCheckable([CheckpointStep(action: "press", target: "a", expect: "value:x", outcome: .executed)]))
        XCTAssertFalse(ObjectiveRecoveryPolicy.isCheckable([CheckpointStep(action: "press", target: "a", outcome: .executed)]))
    }
}
