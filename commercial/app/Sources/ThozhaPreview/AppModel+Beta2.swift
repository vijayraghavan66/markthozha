import AppKit
import ThozhaCore
import ThozhaAX

/// Beta 2 runtime: one gate, one activity log, one strategy memory and one supervisor shared by
/// every engine. Kept in an extension-owned singleton so Beta 1 state in `AppModel` is untouched.
@MainActor
final class Beta2Runtime: ObservableObject {
    static let shared = Beta2Runtime()
    let activity: ActivityLog
    let strategies: StrategyMemory
    let gate: ExecutionGate
    private(set) var supervisor: AgentSupervisor?
    @Published var localStatus: LocalRuntimeProbe.Status?
    @Published var progress: [String: String] = [:]
    @Published var pendingApproval: (task: String, why: String, action: ActionDescriptor, objective: String, checkpoint: LoopCheckpoint?)?
    @Published var emergencyStopped = false
    private var loops: [String: AutonomousLoop] = [:]
    private var takeoverMonitor: Any?
    private var takeover = Takeover()

    private init() {
        let paths = AppPaths.default()
        activity = ActivityLog(url: paths.file("activity-log.jsonl"))
        strategies = StrategyMemory(paths: paths)
        gate = ExecutionGate(log: activity, mode: .cloud)
    }

    func attach(_ m: AppModel) {
        if supervisor == nil {
            supervisor = AgentSupervisor(store: m.tasks)
            supervisor?.onProgress = { [weak self] id, p in Task { @MainActor in self?.progress[id] = p; m.refresh() } }
        }
        gate.boundary = PrivacyBoundary(mode: m.operatingMode)
        installTakeoverMonitor()
        Task { await probeLocal(m) }
    }

    func probeLocal(_ m: AppModel) async {
        let s = await LocalRuntimeProbe().probe()
        localStatus = s
    }

    /// Spacedive takeover detection on real (untagged) mouse movement while an agent holds input.
    private func installTakeoverMonitor() {
        guard takeoverMonitor == nil else { return }
        takeoverMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged, .keyDown]) { [weak self] ev in
            guard let self else { return }
            if ev.cgEvent?.getIntegerValueField(.eventSourceUserData) == ThozhaEventTag.value { return }
            Task { @MainActor in
                if ev.type == .keyDown, ev.keyCode == Keys.escapeKeyCode { self.userTookOver(reason: "Esc"); return }
                guard InputLease.shared.currentHolder != nil else { return }
                if self.takeover.moved(x: ev.deltaX, y: ev.deltaY, at: ProcessInfo.processInfo.systemUptime) {
                    self.userTookOver(reason: "mouse")
                }
            }
        }
    }

    func userTookOver(reason: String) {
        guard InputLease.shared.currentHolder != nil || !loops.isEmpty else { return }
        for l in loops.values { l.pause() }
        InputLease.shared.revokeForUser()
        activity.append(.init(at: Date(), taskID: nil, engine: .visual, verb: "takeover", target: reason, app: "", outcome: "paused all agents"))
    }

    func engageEmergencyStop(_ m: AppModel) {
        EmergencyStop.shared.engage(); emergencyStopped = true
        for l in loops.values { l.cancel() }
        supervisor?.cancelAll()
        InputLease.shared.revokeForUser()
        m.refresh()
    }
    func releaseEmergencyStop() { EmergencyStop.shared.release(); emergencyStopped = false }

    func environment(_ m: AppModel) -> EngineEnvironment {
        let mode = m.operatingMode
        return EngineEnvironment(mode: mode, accessibilityGranted: AXEnvironment.trusted,
                                 screenRecordingGranted: CGPreflightScreenCaptureAccess(),
                                 browserCompanionConnected: false, // companion runs its own tab-scoped executor (Beta 1 path)
                                 localRuntimeAvailable: localStatus?.reasoningModel != nil,
                                 localGrounderAvailable: localStatus?.groundingModel != nil,
                                 cloudReasoningAvailable: mode != .offline && m.hasGeminiKey,
                                 codexAvailable: false, freeMemoryGB: Self.freeMemoryGB())
    }

    static func freeMemoryGB() -> Double {
        var stats = vm_statistics64(); var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        guard r == KERN_SUCCESS else { return 4 }
        let page = Double(vm_kernel_page_size)
        return (Double(stats.free_count) + Double(stats.inactive_count) + Double(stats.purgeable_count)) * page / 1_073_741_824
    }

    func reasoning(_ m: AppModel) -> ReasoningProvider? {
        let local = localStatus?.reasoningModel.map { OllamaReasoningProvider(model: m.config.localReasoningModel ?? $0) }
        let cloud: ReasoningProvider? = m.geminiInferenceAllowed ? m.provider : nil
        return ModeProviderPolicy.reasoning(mode: m.operatingMode, cloud: cloud, local: local)
    }

    func grounders(_ m: AppModel) -> [VisualGrounder] {
        let local = localStatus?.groundingModel.map { OllamaGrounder(model: m.config.localGroundingModel ?? $0) }
        let cloud: VisualGrounder? = m.geminiInferenceAllowed ? GeminiGrounder(provider: GeminiProvider(secrets: m.secrets)) : nil
        return GroundingSelector(cloud: cloud, local: local).ordered(for: m.operatingMode)
    }

    /// Runs a general objective through the Beta 2 loop as a supervised background task.
    @discardableResult
    func runObjective(_ objective: String, conversation: String, model m: AppModel,
                      resume: (id: String, checkpoint: LoopCheckpoint)? = nil) -> String? {
        guard let planner = reasoning(m), !(planner is UnconfiguredProvider) else {
            m.conversations.append(Message(role: .system, text: m.operatingMode == .offline
                ? "Offline mode needs a local reasoning model. \(localStatus?.detail ?? "")"
                : "No reasoning provider is configured for \(m.operatingMode.displayName) mode."), to: conversation)
            m.refresh(); return nil
        }
        guard let supervisor else { return nil }
        let groundersSnapshot = grounders(m)
        let envSnapshot = environment(m)
        let work: AgentSupervisor.Work = { [weak self] id, checkpointJSON, isCancelled in
            let executor = NativeStepExecutor(owner: id, tools: ComputerToolService(isCancelled: isCancelled), grounders: { groundersSnapshot })
            let loop = AutonomousLoop(planner: planner, executor: executor, gate: await self?.gate ?? ExecutionGate(log: ActivityLog(url: nil), mode: .offline),
                                      strategies: await self?.strategies, environment: { envSnapshot })
            loop.onEvent = { e in Task { @MainActor in self?.progress[id] = Self.describe(e) } }
            loop.onCheckpoint = { cp in
                if let d = try? JSONEncoder().encode(cp), let s = String(data: d, encoding: .utf8) {
                    Task { @MainActor in self?.supervisor?.checkpoint(id, s, progress: "step \(cp.stepIndex)") }
                }
            }
            await MainActor.run { self?.loops[id] = loop }
            let cp = resume?.checkpoint ?? checkpointJSON.flatMap { try? JSONDecoder().decode(LoopCheckpoint.self, from: Data($0.utf8)) }
            let outcome = await loop.run(objective: objective, resumeFrom: cp, taskID: id)
            await MainActor.run { self?.loops[id] = nil }
            return await MainActor.run { self?.finish(id, outcome, objective: objective, conversation: conversation, model: m) ?? (.failed, "Runtime unavailable.") }
        }
        if let resume { supervisor.resume(resume.id, work: work); return resume.id }
        let id = supervisor.spawn(objective: objective, role: "universal", conversation: conversation, work: work)
        m.conversations.append(Message(role: .task, text: "Started (\(m.operatingMode.displayName) mode): \(objective)", taskID: id), to: conversation)
        m.refresh()
        return id
    }

    private func finish(_ id: String, _ outcome: LoopOutcome, objective: String, conversation: String, model m: AppModel) -> (TaskRecord.State, String) {
        let (state, text): (TaskRecord.State, String)
        switch outcome {
        case .completed(let s): (state, text) = (.done, s)
        case .unverified(let s): (state, text) = (.unverified, "Not verified: \(s)")
        case .blocked(let s): (state, text) = (.failed, "Blocked: \(s)")
        case .budgetExhausted(let s): (state, text) = (.unverified, s)
        case .cancelled: (state, text) = (.cancelled, "Cancelled.")
        case .needsApproval(let why, let action):
            let cp = m.tasks.get(id)?.checkpoint.flatMap { try? JSONDecoder().decode(LoopCheckpoint.self, from: Data($0.utf8)) }
            pendingApproval = (id, why, action, objective, cp)
            (state, text) = (.paused, "Waiting for your approval: \(why)")
        }
        m.conversations.append(Message(role: .task, text: text, taskID: id), to: conversation)
        m.announceToVoice(conversation, text)
        m.refresh()
        return (state, text)
    }

    /// Explicit user approval of the pending consequential action; resumes from the checkpoint.
    func approvePending(_ m: AppModel) {
        guard let p = pendingApproval, let task = m.tasks.get(p.task) else { return }
        pendingApproval = nil
        var a = p.action; a.origin = .user
        gate.approveOnce(a)
        // Approved actions carry origin `.user`; re-register under the plan origin key too.
        gate.approveOnce(p.action)
        runObjective(p.objective, conversation: task.conversationID, model: m,
                     resume: (p.task, p.checkpoint ?? LoopCheckpoint(objective: p.objective, completedSteps: [], failures: [], stepIndex: 0)))
    }
    func denyPending(_ m: AppModel) {
        guard let p = pendingApproval else { return }
        pendingApproval = nil
        m.tasks.setState(p.task, .cancelled, result: "You declined: \(p.why)")
        m.refresh()
    }

    func pause(_ id: String) { loops[id]?.pause() }
    func resume(_ id: String) { loops[id]?.resume() }
    func cancel(_ id: String) { loops[id]?.cancel(); supervisor?.cancel(id) }
    /// Mid-task correction from the user (voice or text); also remembered as a correction.
    func amend(_ id: String, _ text: String) {
        loops[id]?.amend(text)
        strategies.recordCorrection(objective: loops[id] == nil ? text : id, correction: text)
    }
    var activeLoopIDs: [String] { Array(loops.keys) }

    nonisolated static func describe(_ e: LoopEvent) -> String {
        switch e {
        case .observing: "Observing the screen"
        case .planned(let s): "Next: \(s)"
        case .executing(let t, let en): "Acting on “\(t)” via \(en.rawValue)"
        case .verified(let s): "Verified: \(s)"
        case .retrying(let t, let en): "Retrying “\(t)” via \(en.rawValue)"
        case .awaitingApproval(let s): "Needs approval: \(s)"
        case .paused: "Paused"
        case .checkpoint(let n): "Checkpoint \(n)"
        }
    }
}

extension AppModel {
    var operatingMode: OperatingMode { config.operatingMode ?? .cloud }
    func setOperatingMode(_ mode: OperatingMode) {
        configure { $0.operatingMode = mode }
        Beta2Runtime.shared.gate.boundary = PrivacyBoundary(mode: mode)
        if mode == .offline, voiceOn { stopVoice() }   // Gemini Live is a cloud service
    }
}
