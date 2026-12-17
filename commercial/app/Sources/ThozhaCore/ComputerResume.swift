import Foundation

/// Production resume path for checkpointed native objectives.
///
/// Order is fixed: decode → certainty gate → fresh observation of the target app →
/// `ObjectiveRecoveryPolicy.decide` → atomic claim. Nothing is dispatched here; an approved
/// resume only yields planning context listing steps that must not be repeated.
public enum ComputerResume {
    public enum Outcome: Equatable, Sendable {
        /// Resume approved and claimed. `context` tells the planner what is already done.
        case resume(taskID: String, objective: String, app: String?, context: String)
        /// Re-dispatch exactly one final idempotent step whose postcondition is absent.
        case retryIdempotent(taskID: String, objective: String, app: String?, step: CheckpointStep, context: String)
        case refused(String)
        case unavailable(String)
    }

    public static func decodeCheckpoint(_ raw: String?) -> ComputerObjectiveCheckpoint? {
        guard let raw, let cp = try? JSONDecoder().decode(ComputerObjectiveCheckpoint.self, from: Data(raw.utf8)),
              !cp.objective.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return cp
    }

    /// Steps used for recovery decisions. A legacy checkpoint with steps > 0 but no history is
    /// treated as one uncertain unknown step so it can never be auto-replayed.
    public static func recordedSteps(_ cp: ComputerObjectiveCheckpoint) -> [CheckpointStep] {
        if let c = cp.completed { return c }
        return cp.steps == 0 ? [] : [CheckpointStep(action: "unknown", target: "", outcome: .unverified)]
    }

    public static func prepare(task: TaskRecord, store: TaskStore, env: DesktopEnvironment) async -> Outcome {
        guard task.role == "computer", task.resumable, [.paused, .queued].contains(task.state),
              let cp = decodeCheckpoint(task.checkpoint) else {
            return .refused("This task has no safe checkpoint. Review the app and submit a fresh request instead of replaying actions.")
        }
        let steps = recordedSteps(cp)
        var observation: Observation?
        if !steps.isEmpty {
            // Fresh observation before resuming: the app may have changed while paused.
            if let app = cp.app { _ = await env.activate(app: app) }
            observation = try? await env.observe(app: cp.app)
            if let o = observation, let app = cp.app, o.app.lowercased() != app.lowercased(), !o.ownedByAssistant {
                return .refused("\(app) is no longer the active app (found \(o.app)). Nothing was repeated; reopen it and ask again.")
            }
            if observation?.appTerminated == true {
                return .refused("\(cp.app ?? "The target app") is no longer running. Nothing was repeated.")
            }
        }
        let decision = ObjectiveRecoveryPolicy.decide(steps: steps, observation: observation)
        switch decision {
        case .requireReview(let why):
            store.update(task.id) { $0.resumable = false }
            store.event(task.id, "recovery-review", why)
            store.setState(task.id, .unverified, result: why)
            return .refused(why)
        case .continueFresh(let skip), .continueAfterProven(let skip):
            guard store.claimComputerResume(task.id, approvedSteps: steps.count) != nil else {
                return .refused("The task is no longer safely resumable or another request already claimed it.")
            }
            store.event(task.id, "recovery", "resume after fresh observation; \(skip.count) completed step(s) excluded")
            return .resume(taskID: task.id, objective: cp.objective, app: cp.app,
                           context: ObjectiveRecoveryPolicy.planningContext(skip: skip))
        case .retryIdempotent(let step):
            guard store.claimComputerResume(task.id, approvedSteps: steps.count) != nil else {
                return .refused("The task is no longer safely resumable or another request already claimed it.")
            }
            let done = steps.filter { $0.outcome == .verified }
            store.event(task.id, "recovery", "postcondition absent; retrying idempotent \(step.action)")
            return .retryIdempotent(taskID: task.id, objective: cp.objective, app: cp.app, step: step,
                                    context: ObjectiveRecoveryPolicy.planningContext(skip: done))
        }
    }
}
