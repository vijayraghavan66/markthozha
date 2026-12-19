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
    @Published var pendingApproval: (task: String, why: String, action: ActionDescriptor, objective: String, checkpoint: String?)? {
        didSet { if pendingApproval != nil, oldValue?.task != pendingApproval?.task { presentApprovalDialog() } }
    }
    @Published var pendingClarification: (task: String, question: String, objective: String, checkpoint: String?)?
    private weak var approvalModel: AppModel?
    private var dialogShown = false
    @Published var emergencyStopped = false
    private var loops: [String: LoopControl] = [:]
    private var takeoverMonitor: Any?
    private var takeover = Takeover()
    /// User-configured MCP servers (`mcp-servers.json` in the app data folder); started on demand.
    let mcp = MCPRegistry(configURL: AppPaths.default().file("mcp-servers.json"))
    @Published var mcpToolNames: Set<String> = []

    private init() {
        let paths = AppPaths.default()
        activity = ActivityLog(url: paths.file("activity-log.jsonl"))
        strategies = StrategyMemory(paths: paths)
        gate = ExecutionGate(log: activity, mode: .cloud)
    }

    func attach(_ m: AppModel) {
        approvalModel = m
        if supervisor == nil {
            supervisor = AgentSupervisor(store: m.tasks)
            supervisor?.onProgress = { [weak self] id, p in Task { @MainActor in self?.progress[id] = p; m.refresh() } }
        }
        gate.boundary = PrivacyBoundary(mode: m.operatingMode)
        EgressGuard.mode = m.operatingMode
        installTakeoverMonitor()
        CompanionBridge.shared.start(m)
        CapabilityHealth.shared.onChange = { [weak m] in Task { @MainActor in m?.refresh() } }
        // Model discovery is a free metadata call; local probe is loopback only.
        Task { await m.refreshProviderHealth() }
        refreshMCPServers(mode: m.operatingMode)
    }

    func refreshMCPServers(mode: OperatingMode) {
        guard mode != .offline else {
            mcpToolNames = []
            Task.detached { [mcp] in mcp.stopAll() }
            return
        }
        Task.detached { [weak self, mcp] in
            let names = Set(mcp.tools().map { "\($0.server).\($0.name)" })
            await self?.updateMCPToolNames(names, mode: mode)
        }
    }

    func shutdown() { mcp.stopAll() }

    private func updateMCPToolNames(_ names: Set<String>, mode: OperatingMode) {
        guard approvalModel?.operatingMode == mode else { return }
        mcpToolNames = names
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
        pendingApproval = nil; pendingClarification = nil
        for l in loops.values { l.cancel() }
        supervisor?.cancelAll()
        BrowserAI.shared.cancelAgent()          // browser agents: stop, drop checkpoint, clear their cursors
        AgentCursorModel.shared.clear()
        InputLease.shared.revokeForUser()
        m.refresh()
    }
    func releaseEmergencyStop() { EmergencyStop.shared.release(); emergencyStopped = false }

    func environment(_ m: AppModel) -> EngineEnvironment {
        let mode = m.operatingMode
        return EngineEnvironment(mode: mode, accessibilityGranted: AXEnvironment.trusted,
                                 screenRecordingGranted: CGPreflightScreenCaptureAccess(),
                                 browserCompanionConnected: m.browserPairing.isPaired && m.browserCommands.connected,
                                 localRuntimeAvailable: localStatus?.reasoningModel != nil,
                                 localGrounderAvailable: localStatus?.groundingModel != nil,
                                 cloudReasoningAvailable: mode != .offline && m.hasGeminiKey,
                                 codexAvailable: mode != .offline && m.codingBackend != nil,
                                 mcpToolNames: mcpToolNames, freeMemoryGB: Self.freeMemoryGB())
    }

    static func freeMemoryGB() -> Double {
        var stats = vm_statistics64(); var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.size / MemoryLayout<integer_t>.size)
        let r = withUnsafeMutablePointer(to: &stats) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count) } }
        guard r == KERN_SUCCESS else { return 4 }
        let page = Double(vm_kernel_page_size)
        return (Double(stats.free_count) + Double(stats.inactive_count) + Double(stats.purgeable_count)) * page / 1_073_741_824
    }

    func reasoning(_ m: AppModel) -> ReasoningProvider? {
        let local = LocalRuntimeProbe.effectiveModel(selected: m.config.localReasoningModel, status: localStatus).map { OllamaReasoningProvider(model: $0) }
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
                      resume: (id: String, checkpoint: String?)? = nil, approved: Bool = false,
                      clarification: String? = nil) -> String? {
        guard let planner = reasoning(m), !(planner is UnconfiguredProvider) else {
            m.conversations.append(Message(role: .system, text: m.operatingMode == .offline
                ? "Offline mode needs a local reasoning model. \(localStatus?.detail ?? "")"
                : "No reasoning provider is configured for \(m.operatingMode.displayName) mode."), to: conversation)
            m.refresh(); return nil
        }
        guard let supervisor else { return nil }
        let groundersSnapshot = grounders(m)
        let envSnapshot = environment(m)
        let browserOn = envSnapshot.browserCompanionConnected
        let broker = m.browserCommands
        let mcp = self.mcp
        let gateSnapshot = self.gate
        let modeSnapshot = m.operatingMode
        let coreConfig = coreProviderConfig(m)
        let heavy = Self.isHeavy(objective)
        let strategiesSnapshot = self.strategies
        let work: AgentSupervisor.Work = { [weak self] id, checkpointJSON, isCancelled in
            let browser = browserOn ? Self.browserDelegate(broker: broker, taskID: id, objective: objective) : nil
            let codex = Self.codexDelegate(parent: id, conversation: conversation, model: m, isCancelled: isCancelled)
            let executor = NativeStepExecutor(owner: id, tools: ComputerToolService(isCancelled: isCancelled), grounders: { groundersSnapshot },
                                              browser: browser, codex: codex, mcp: mcp)
            let loop = CoreLoopDriver(id: id, executor: executor, gate: gateSnapshot, mode: modeSnapshot, config: coreConfig,
                                      env: envSnapshot, heavy: heavy, strategies: strategiesSnapshot)
            loop.onEvent = { [weak self] e in Task { @MainActor [weak self] in self?.progress[id] = e } }
            loop.onCheckpoint = { [weak self] cp in
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    self.supervisor?.checkpoint(id, cp, progress: self.progress[id] ?? "")
                }
            }
            await MainActor.run { [weak self] in self?.loops[id] = loop }
            let outcome = await loop.run(objective: objective, resume: resume?.checkpoint ?? checkpointJSON,
                                         approved: approved, clarification: clarification)
            await MainActor.run { [weak self] in self?.loops[id] = nil }
            return await MainActor.run { [weak self] in self?.finish(id, outcome, objective: objective, conversation: conversation, model: m) ?? (.failed, "Runtime unavailable.") }
        }
        if let resume {
            if approved || clarification != nil { supervisor.resumeAfterCurrentRun(resume.id, work: work) }
            else { supervisor.resume(resume.id, work: work) }
            return resume.id
        }
        let id = supervisor.spawn(objective: objective, role: "universal", conversation: conversation, work: work)
        m.conversations.append(Message(role: .task, text: "Started (\(m.operatingMode.displayName) mode): \(objective)", taskID: id), to: conversation)
        m.refresh()
        return id
    }

    /// Provider credentials/hosts handed to the shared core for this task. Offline mode gets no cloud keys at all.
    func coreProviderConfig(_ m: AppModel) -> [String: Any] {
        var c: [String: Any] = [:]
        if m.operatingMode != .offline {
            if m.geminiInferenceAllowed, let k = m.secrets.get("gemini"), !k.isEmpty { c["geminiKey"] = k }
            if let k = m.secrets.get("openai"), !k.isEmpty { c["openaiKey"] = k }
            // Discovered, ranked candidates (no hard-coded model the key may not have).
            let candidates = GeminiProvider.modelCandidates(primary: GeminiProvider.defaultModel, allowFallback: true)
            c["geminiModels"] = candidates
            c["geminiModel"] = candidates.first ?? GeminiProvider.defaultModel
        }
        if let lm = LocalRuntimeProbe.effectiveModel(selected: m.config.localReasoningModel, status: localStatus) { c["localModel"] = lm }
        return c
    }
    static func isHeavy(_ o: String) -> Bool {
        let l = o.lowercased(); return o.count > 280 || ["code", "refactor", "debug", "analy", "research", "compare", "plan"].contains { l.contains($0) }
    }

    nonisolated static func browserDelegate(broker: BrowserCommandBroker, taskID: String, objective: String) -> NativeStepExecutor.Delegate {
        { step in
            let env = BrowserExtensionEnvironment(broker: broker, taskID: taskID, objective: objective, browserName: step.app ?? "Browser")
            return await BrowserStepAdapter(env: env).run(step)
        }
    }
    nonisolated static func codexDelegate(parent: String, conversation: String, model: AppModel,
                                          isCancelled: @escaping @Sendable () -> Bool) -> NativeStepExecutor.Delegate {
        { step in await delegateCoding(step, parent: parent, conversation: conversation, model: model, isCancelled: isCancelled) }
    }

    /// Codex delegation as a Beta 2 engine: reuses the app's coding agent (workspace authorization,
    /// credential isolation, independent build/test verification). Success only when the child
    /// coding task ends `.done`, i.e. independently verified.
    nonisolated static func delegateCoding(_ step: PlannedStep, parent: String, conversation: String, model m: AppModel,
                                           isCancelled: @escaping @Sendable () -> Bool) async -> Result<String, StepFailure> {
        let instruction = (step.text?.isEmpty == false ? step.text! : step.target)
        let started: [String: Any] = await MainActor.run {
            if step.target != "new", step.target.hasPrefix("/") || step.target.hasPrefix("~") {
                let url = URL(fileURLWithPath: (step.target as NSString).expandingTildeInPath)
                if let ok = try? WorkspacePolicy.validateExisting(url) { CodingRegistry.shared.projectByConversation[conversation] = ok }
            }
            return m.startCoding(instruction, operation: step.target == "new" ? "build" : nil,
                                 useSelectedProject: step.target != "new", conversation: conversation)
        }
        guard let child = started["task_id"] as? String else {
            return .failure(.init("codex", started["error"] as? String ?? "The coding agent did not start."))
        }
        m.tasks.update(child) { $0.parentID = parent }
        // Bounded wait: a vanished child record or a coding run with no terminal state after the
        // ceiling must not keep the parent task alive forever.
        let deadline = Date().addingTimeInterval(45 * 60)
        var missingPolls = 0
        while true {
            if isCancelled() || EmergencyStop.shared.isEngaged {
                await MainActor.run { m.cancel(child) }
                return .failure(.init("cancelled", "Coding task cancelled."))
            }
            guard let current = m.tasks.get(child) else {
                missingPolls += 1
                if missingPolls >= 5 { return .failure(.init("codex", "The coding task record disappeared; its outcome is unknown. Check the project before retrying.")) }
                try? await Task.sleep(nanoseconds: 1_000_000_000); continue
            }
            missingPolls = 0
            if Date() > deadline {
                await MainActor.run { m.cancel(child) }
                return .failure(.init("codex", "The coding task made no final progress within 45 minutes and was stopped; partial changes may exist."))
            }
            if current.state.isTerminal, let t = Optional(current) {
                let files = t.artifacts.prefix(8).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
                return t.state == .done ? .success("Coding task verified: \(t.result ?? "")\nFiles: \(files)")
                    : .failure(.init("codex", "Coding task \(t.state.rawValue): \(t.result ?? "")"))
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func finish(_ id: String, _ outcome: LoopOutcome, objective: String, conversation: String, model m: AppModel) -> (TaskRecord.State, String) {
        let (state, text): (TaskRecord.State, String)
        switch outcome {
        case .completed(let s): (state, text) = (.done, s)
        case .unverified(let s): (state, text) = (.unverified, "Not verified: \(s)")
        case .blocked(let s):
            m.recordPlannerOutcome(s, failed: true)
            let kind = ProviderFailureKind.classify(text: s)
            // Planner failures are reported as such (with recovery), not as a vague block.
            (state, text) = (.failed, s.localizedCaseInsensitiveContains("planner unavailable")
                ? "I couldn't run this task: \(kind.userMessage) Nothing was changed on your Mac." : "Blocked: \(s)")
        case .budgetExhausted(let s): (state, text) = (.unverified, s)
        case .cancelled: (state, text) = (.cancelled, "Cancelled.")
        case .needsApproval(let why, let action):
            let cp = m.tasks.get(id)?.checkpoint
            pendingApproval = (id, why, action, objective, cp)
            (state, text) = (.paused, "Waiting for your approval: \(why)")
        case .needsInput(let question):
            let cp = m.tasks.get(id)?.checkpoint
            pendingClarification = (id, question, objective, cp)
            (state, text) = (.paused, "Waiting for your clarification: \(question)")
        }
        m.conversations.append(Message(role: .task, text: text, taskID: id), to: conversation)
        m.announceToVoice(conversation, text)
        m.refresh()
        return (state, text)
    }

    /// Secure desktop approval dialog. Decisions go through the same `approvePending`/`denyPending`
    /// path as the in-app strip, so the central gate's one-time approval is the only way through.
    private func presentApprovalDialog() {
        guard !dialogShown, let m = approvalModel, let p = pendingApproval else { return }
        dialogShown = true
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Thozha needs your approval"
        a.informativeText = "\(p.why)\n\nThis runs once. Thozha will not repeat it without asking again.\n\nAction: \(p.action.verb) “\(p.action.targetLabel)” in \(p.action.app.isEmpty ? "the current app" : p.action.app)"
        a.addButton(withTitle: "Deny")
        a.addButton(withTitle: "Approve once")
        a.buttons.first?.keyEquivalent = "\u{1b}"
        DispatchQueue.main.async { [weak self] in
            let r = a.runModal()
            self?.dialogShown = false
            guard let self, self.pendingApproval?.task == p.task else { return }
            if r == .alertSecondButtonReturn { self.approvePending(m) } else { self.denyPending(m) }
        }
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
                     resume: (p.task, p.checkpoint), approved: true)
    }
    func denyPending(_ m: AppModel) {
        guard let p = pendingApproval else { return }
        pendingApproval = nil
        m.tasks.setState(p.task, .cancelled, result: "You declined: \(p.why)")
        m.refresh()
    }

    func replyToClarification(_ m: AppModel, answer raw: String) {
        guard let pending = pendingClarification, let task = m.tasks.get(pending.task) else { return }
        let answer = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1000))
        guard !answer.isEmpty else { return }
        guard runObjective(pending.objective, conversation: task.conversationID, model: m,
                           resume: (pending.task, pending.checkpoint), clarification: answer) != nil else { return }
        pendingClarification = nil
        m.conversations.append(Message(role: .user, text: answer), to: task.conversationID)
        m.refresh()
    }

    func cancelClarification(_ m: AppModel) {
        guard let pending = pendingClarification else { return }
        pendingClarification = nil
        m.cancel(pending.task)
    }

    /// Offline request handling: deterministic local actions first, then the local model decides
    /// between a direct answer and a Beta 2 task. No cloud provider is ever consulted.
    func offlineRequest(_ text: String, conversation conv: String, model m: AppModel) {
        if m.runLocal(text, conversation: conv) { return }
        guard let local = LocalRuntimeProbe.effectiveModel(selected: m.config.localReasoningModel, status: localStatus).map({ OllamaReasoningProvider(model: $0) }) else {
            m.conversations.append(Message(role: .system, text: "Offline mode needs a local model. \(localStatus?.detail ?? "Start Ollama.")"), to: conv)
            m.refresh(); return
        }
        m.busy = true
        let history = (m.conversations.get(conv)?.messages.suffix(8) ?? []).map { "\($0.role.rawValue): \(Redactor.redact($0.text))" }.joined(separator: "\n")
        Task { @MainActor in
            defer { m.busy = false; m.refresh() }
            let sys = """
            You are Thozha, running fully offline on the user's computer. Decide whether the latest user message needs actions on the computer (apps, files, browser, commands) or is conversation.
            Reply with ONE JSON object: {"task": true|false, "reply": "short spoken answer if task is false, else a one-line acknowledgement"}.
            """
            do {
                let r = try await local.complete(system: sys, user: history, effort: "low")
                let j = DeixisFormat.firstJSON(r.text) ?? [:]
                if j["task"] as? Bool == true {
                    guard AXEnvironment.trusted else { m.conversations.append(Message(role: .system, text: "Accessibility permission is required for computer tasks."), to: conv); return }
                    self.runObjective(text, conversation: conv, model: m)
                } else {
                    let reply = (j["reply"] as? String) ?? r.text
                    m.conversations.append(Message(role: .assistant, text: reply), to: conv)
                    m.announceToVoice(conv, reply)
                }
            } catch {
                m.conversations.append(Message(role: .system, text: "The local model did not answer: \(error)"), to: conv)
            }
        }
    }

    func pause(_ id: String) { loops[id]?.pause() }
    func resume(_ id: String) { loops[id]?.resume() }
    func cancel(_ id: String) {
        if pendingApproval?.task == id { pendingApproval = nil }
        if pendingClarification?.task == id { pendingClarification = nil }
        loops[id]?.cancel(); supervisor?.cancel(id)
    }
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
        let previous = operatingMode
        configure { $0.operatingMode = mode }
        if LocalRuntimePolicy.shouldAutoProbe(mode: mode) { Task { await Beta2Runtime.shared.probeLocal(self) } }
        Beta2Runtime.shared.gate.boundary = PrivacyBoundary(mode: mode)
        EgressGuard.mode = mode
        if previous != mode {
            for task in tasks.all where task.role == "universal" && !task.state.isTerminal { cancel(task.id) }
            Beta2Runtime.shared.refreshMCPServers(mode: mode)
        }
        if voiceOn || OfflineVoice.shared.listening { stopVoice() }   // voice backend depends on mode
    }

    /// Offline voice: on-device STT → the same typed-request pipeline → on-device TTS.
    func startOfflineVoice() {
        Task { @MainActor in
            let conv = currentID
            voiceConversation = conv
            if let problem = await OfflineVoice.shared.start(onUtterance: { [weak self] text in
                guard let self else { return }
                if Beta2VoiceControl.handle(text, conversation: conv, model: self) { return }
                self.draft = text; self.send()
            }) { voiceStatus = problem; voiceError = problem; return }
            voiceStatus = "Listening (offline)"
        }
    }
    func stopOfflineVoice() { OfflineVoice.shared.stop(); OfflineVoice.shared.interruptSpeech(); voiceStatus = "Off" }
}


/// Spoken task control that must work without a model round trip (offline voice, barge-in):
/// "stop", "pause", "resume", "cancel everything", and "actually …"/"no, …" corrections
/// while a Beta 2 task is running in this conversation.
@MainActor
enum Beta2VoiceControl {
    static func handle(_ raw: String, conversation conv: String, model m: AppModel) -> Bool {
        let t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        if ["stop everything", "emergency stop", "cancel everything", "stop all"].contains(t) {
            Beta2Runtime.shared.engageEmergencyStop(m); OfflineVoice.shared.speak("Stopped everything."); return true
        }
        let running = m.tasks.all.filter { $0.conversationID == conv && $0.role == "universal" && !$0.state.isTerminal }
            .sorted { $0.updated > $1.updated }.first
        guard let task = running else { return false }
        func say(_ s: String) { m.conversations.append(Message(role: .system, text: s), to: conv); OfflineVoice.shared.speak(s); m.refresh() }
        switch t {
        case "stop", "cancel", "cancel that", "stop that", "abort": m.cancel(task.id); say("Cancelled."); return true
        case "pause", "wait", "hold on", "pause that": m.pause(task.id); say("Paused."); return true
        case "resume", "continue", "go on", "carry on": m.resume(task.id); say("Continuing."); return true
        default: break
        }
        for p in ["actually ", "no, ", "no ", "instead ", "change it to ", "correction "] where t.hasPrefix(p) {
            let r = m.taskControl("correct", taskID: task.id, conversation: conv, text: raw)
            say(r["status"] as? String == "applied" ? "Got it, updating the task." : (r["note"] as? String ?? "I couldn't apply that."))
            return true
        }
        return false
    }
}
