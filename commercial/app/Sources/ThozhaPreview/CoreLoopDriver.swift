import Foundation
import ThozhaCore
import ThozhaAX

/// Common control surface for the Swift loop and the shared-core loop.
protocol LoopControl: AnyObject { func pause(); func resume(); func cancel(); func amend(_ instruction: String) }
extension AutonomousLoop: LoopControl {}

/// Drives the cross-platform Rust task engine (`core-rs/src/engine.rs`) on macOS. The engine owns
/// planning, routing, gating, verification, retries, checkpoints and memory; this driver only
/// performs OS work: observe the screen and execute a step with the engine the core selected.
final class CoreLoopDriver: LoopControl, @unchecked Sendable {
    private let id: String
    private let executor: StepExecutor
    private let gate: ExecutionGate
    private let mode: OperatingMode
    private let config: [String: Any]
    private let env: [String: Any]
    private let heavy: Bool
    private let strategies: StrategyMemory?
    private let lock = NSLock()
    private var cancelled = false
    var onEvent: (@Sendable (String) -> Void)?
    var onCheckpoint: (@Sendable (String) async -> Void)?

    init(id: String, executor: StepExecutor, gate: ExecutionGate, mode: OperatingMode, config: [String: Any],
         env: EngineEnvironment, heavy: Bool, strategies: StrategyMemory? = nil) {
        self.id = id; self.executor = executor; self.gate = gate; self.mode = mode; self.config = config; self.heavy = heavy
        self.strategies = strategies
        self.env = ["mode": env.mode.rawValue, "accessibilityGranted": env.accessibilityGranted, "screenRecordingGranted": env.screenRecordingGranted,
                    "browserCompanionConnected": env.browserCompanionConnected, "localRuntimeAvailable": env.localRuntimeAvailable,
                    "localGrounderAvailable": env.localGrounderAvailable, "cloudReasoningAvailable": env.cloudReasoningAvailable,
                    "codexAvailable": env.codexAvailable, "shellAvailable": env.shellAvailable,
                    "mcpToolCount": env.mcpToolNames.count, "freeMemoryGb": env.freeMemoryGB]
    }

    func pause() { SharedCore.call(["op": "enginePause", "id": id, "on": true]) }
    func resume() { SharedCore.call(["op": "enginePause", "id": id, "on": false]) }
    func cancel() { lock.lock(); cancelled = true; lock.unlock(); SharedCore.call(["op": "taskCancel", "id": id]) }
    func amend(_ instruction: String) { SharedCore.call(["op": "engineCorrect", "id": id, "text": instruction]) }
    private var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }

    private func core(_ req: [String: Any]) async -> [String: Any] { await Task.detached { SharedCore.call(req) }.value }

    func run(objective: String, resume checkpoint: String?, approved: Bool, clarification: String? = nil) async -> LoopOutcome {
        // Sessions keep API credentials in memory (they are deliberately excluded
        // from checkpoints). Clear the shared-core session on every terminal exit,
        // including clarification, malformed output, cancellation and approval.
        defer { _ = SharedCore.call(["op": "engineDiscard", "id": id]) }
        var start: [String: Any] = ["op": "engineStart", "id": id, "objective": objective, "mode": mode.rawValue, "config": config, "env": env,
                                    "heavy": heavy, "approved": approved]
        if let clarification { start["clarification"] = String(clarification.prefix(1000)) }
        let hints = strategies?.hints(for: objective) ?? ""
        if !hints.isEmpty { start["hints"] = hints }
        let fileProofRequest = ExactFileProofRequest.parse(objective)
        if let fileProofRequest {
            guard !fileProofRequest.path.isEmpty else {
                return .blocked("I couldn't resolve the requested save destination safely. Give a filename and a quoted absolute path, a ~/ path, or a Desktop, Documents, or Downloads folder destination.")
            }
            start["fileProof"] = ["path": fileProofRequest.path]
        }
        if let checkpoint { start["resume"] = checkpoint }
        var r = await core(start)
        var lastApp: String?
        var executedSteps: [PlannedStep] = []
        var lastStep: PlannedStep?
        while true {
            if isCancelled {
                _ = await core(["op": "engineDiscard", "id": id])
                // Truthful partial outcome: steps that already ran are not undone by cancelling.
                if let partial = PartialExecution.cancelled(executedSteps.map(\.target)) { return .unverified(partial) }
                return .cancelled
            }
            guard r["ok"] as? Bool == true else {
                return .blocked(PartialExecution.annotate(r["error"] as? String ?? "shared core error", executed: executedSteps.map(\.target)))
            }
            if let say = r["say"] as? String, !say.isEmpty { onEvent?("Next: \(say)") }
            var input: [String: Any] = [:]
            switch r["cmd"] as? String {
            case "observe":
                onEvent?("Observing the screen")
                let w = await executor.observe(app: lastApp)
                var observation = "Front app: \(w.frontApp). Window: \(w.windowTitle)\n" + SensitiveContentFilter.scrub(String(w.summary.prefix(6000)))
                if let fileProofRequest {
                    let proof = fileProofRequest.verify()
                    input["fileProof"] = ["path": fileProofRequest.path, "pathMatches": proof.pathMatches, "contentMatches": proof.contentMatches]
                    observation += proof.exactMatch
                        ? "\nHost typed file proof: the requested path contains the exact requested bytes."
                        : "\nHost typed file proof: the requested path/content check is not satisfied."
                }
                input["observation"] = observation
            case "execute":
                guard let sd = r["step"] as? [String: Any], let eng = r["engine"] as? String, let ad = r["action"] as? [String: Any] else { return .blocked("malformed core command") }
                let intent = sd["intent"] as? String ?? ""
                guard let kind = CoreCommandMapping.intent(intent), let engine = CoreCommandMapping.engine(eng) else {
                    return .blocked("shared core returned an unsupported engine or intent")
                }
                let app = (sd["app"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                lastApp = app ?? lastApp
                let text = (sd["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                let step = PlannedStep(intent: kind.rawValue, app: app, target: sd["target"] as? String ?? "", text: text,
                                       expect: sd["expect"] as? String ?? "", done: false, blocker: nil)
                lastStep = step
                let action = ActionDescriptor(verb: ad["verb"] as? String ?? "press", targetLabel: ad["targetLabel"] as? String ?? step.target,
                                              app: ad["app"] as? String ?? "", origin: .plan)
                onEvent?("Acting on “\(step.target)” via \(eng)")
                switch gate.authorize(action, engine: engine, payload: engine == .visual ? .screenshot : .text, taskID: id) {
                case .denied(let why): input["result"] = ["ok": false, "detail": "denied: \(why)"]
                case .needsApproval(let why): input["result"] = ["ok": false, "detail": "needs approval: \(why)"]
                case .proceed(let pass):
                    switch await executor.execute(step, engine: engine, pass: pass) {
                    case .success(let out):
                        executedSteps.append(step)
                        input["result"] = ["ok": true, "detail": String(out.prefix(500))]
                    case .failure(let f): input["result"] = ["ok": false, "detail": "\(f.category): \(f.detail)"]
                    }
                }
            case "approval":
                let ad = r["action"] as? [String: Any] ?? [:]
                let cp = (await core(["op": "engineCheckpoint", "id": id]))["checkpoint"] as? String
                if let cp { await onCheckpoint?(cp) }
                let action = ActionDescriptor(verb: ad["verb"] as? String ?? "press", targetLabel: ad["targetLabel"] as? String ?? "",
                                              app: ad["app"] as? String ?? "", origin: .plan)
                onEvent?("Needs approval")
                return .needsApproval(r["why"] as? String ?? "approval required", action)
            case "ask":
                let reason = r["say"] as? String ?? "The assistant needs your input."
                if let cp = (await core(["op": "engineCheckpoint", "id": id]))["checkpoint"] as? String { await onCheckpoint?(cp) }
                return .needsInput(reason)
            case "done":
                strategies?.recordSuccess(objective: objective, steps: executedSteps)
                return .completed("Verified: \(r["summary"] as? String ?? objective)")
            case "unverified":
                let reason = r["summary"] as? String ?? "not verified"
                if let lastStep { strategies?.recordFailure(objective: objective, step: lastStep, detail: reason) }
                return .unverified(reason)
            case "blocked":
                let reason = r["summary"] as? String ?? "blocked"
                if let lastStep { strategies?.recordFailure(objective: objective, step: lastStep, detail: reason) }
                return .blocked(PartialExecution.annotate(reason, executed: executedSteps.map(\.target)))
            case "cancelled":
                if let partial = PartialExecution.cancelled(executedSteps.map(\.target)) { return .unverified(partial) }
                return .cancelled
            case "paused", "await": try? await Task.sleep(nanoseconds: 300_000_000); r = await core(["op": "engineAdvance", "id": id, "input": [String: Any]()]); continue
            default: return .blocked("unknown core command")
            }
            if let cp = (await core(["op": "engineCheckpoint", "id": id]))["checkpoint"] as? String { await onCheckpoint?(cp) }
            r = await core(["op": "engineAdvance", "id": id, "input": input])
        }
    }
}
