import AppKit
import ThozhaCore

/// Coding executor wiring: one entry point for voice (`coding_agent` tool), typed chat
/// (route `coding`) and task management (`task_control`). Work runs detached; the UI and
/// Gemini Live audio are never blocked. Cancellation reaches the real process group.
@MainActor
final class CodingRegistry {
    static let shared = CodingRegistry()
    var handles: [String: CodingProcess] = [:]
    /// Explicitly user-selected (or Thozha-created) project per conversation.
    var projectByConversation: [String: URL] = [:]
    var lastCodingTask: [String: String] = [:]
}

extension AppModel {
    var codingBackend: CodingAgent.Backend? {
        if let p = config.primary, p.method == .cli {
            guard Self.cliAllowed, p.vendor == .openai else { return nil }
            return .cli(.codex)
        }
        let prov = selectedProvider
        if (prov as? MeteredProvider)?.inner is UnconfiguredProvider { return nil }
        return .api(prov)
    }

    static func codingOperation(_ s: String?, objective: String) -> CodingOperation {
        if let s, let op = CodingOperation(rawValue: s.lowercased()) { return op }
        let l = objective.lowercased()
        if l.range(of: #"\b(fix|bug|broken|error|crash|sari pannu)\b"#, options: .regularExpression) != nil { return .fix }
        if l.range(of: #"\b(explain|understand|inspect|what does|how does|review)\b"#, options: .regularExpression) != nil { return .inspect }
        if l.range(of: #"\b(add|implement|feature)\b"#, options: .regularExpression) != nil { return .feature }
        if l.range(of: #"\b(improve|refactor|update|change|modify)\b"#, options: .regularExpression) != nil { return .improve }
        return .build
    }

    /// Asks the user to choose a project folder (explicit authorization for existing projects).
    func chooseProject(conversation: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true; p.canChooseFiles = false; p.allowsMultipleSelection = false
        p.message = "Choose the project folder \(assistantName)'s coding agent may modify."; p.prompt = "Allow"
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let u = p.url else { return nil }
        do {
            let ok = try WorkspacePolicy.validateExisting(u)
            CodingRegistry.shared.projectByConversation[conversation] = ok
            return ok
        } catch {
            conversations.append(Message(role: .system, text: "\(error)"), to: conversation); refresh(); return nil
        }
    }

    /// Starts real coding work. Returns a structured status for the tool response.
    @discardableResult
    func startCoding(_ objective: String, operation op: String?, useSelectedProject: Bool?, conversation conv: String) -> [String: Any] {
        if config.primary == ReasoningChoice(vendor: .claude, method: .cli) {
            return ["status": "unavailable", "error": CodingAgent.claudeCLIIsolationMessage]
        }
        guard let backend = codingBackend else {
            return ["status": "unavailable", "error": "No coding engine is configured (Settings › Reasoning)."] }
        guard tasks.persistenceFailure == nil else {
            return ["status": "unavailable", "error": "Task storage is unavailable; the coding task was not started."]
        }
        let operation = Self.codingOperation(op, objective: objective)
        let reg = CodingRegistry.shared
        let workspace: URL
        do {
            if operation == .build && useSelectedProject != true {
                workspace = try WorkspacePolicy.newProject(paths, objective: objective)
                reg.projectByConversation[conv] = workspace
            } else if let w = reg.projectByConversation[conv] {
                workspace = w
            } else if let w = chooseProject(conversation: conv) {
                workspace = w
            } else {
                return ["status": "awaiting_authorization", "error": "No project folder was selected; nothing was started."]
            }
        } catch { return ["status": "failed", "error": "\(error)"] }
        // Git projects run each writer in its own worktree, so a second agent may start in parallel.
        if operation.writes, CodingWorktree.repository(workspace) == nil, let owner = WorkspaceLocks.shared.owner(workspace) {
            return ["status": "refused", "error": "Task \(owner) is still modifying \(workspace.lastPathComponent). Wait for it or cancel it first."] }
        let agent = makeCodingAgent(backend)
        let resumeOf: String? = nil
        let req = CodingRequest(operation: operation, objective: objective, workspace: workspace, conversation: conv, resumeOf: resumeOf)
        let t = agent.submit(req)
        if let failure = tasks.persistenceFailure {
            tasks.setState(t.id, .interrupted, result: "Coding was not started because task persistence failed: \(failure)")
            return ["status": "unavailable", "error": "Task state could not be saved; the coding process was not started."]
        }
        let h = CodingProcess(); reg.handles[t.id] = h; reg.lastCodingTask[conv] = t.id
        conversations.append(Message(role: .task, text: "Coding agent queued (\(operation.rawValue), \(agent.providerName)) in \(workspace.lastPathComponent).", taskID: t.id), to: conv)
        refresh()
        launchCoding(agent, t.id, req, h)
        return ["status": "queued", "task_id": t.id, "operation": operation.rawValue, "workspace": workspace.lastPathComponent,
                "provider": agent.providerName, "note": "Work is running in the background. Do not claim it is finished; the result will be announced."]
    }

    func makeCodingAgent(_ backend: CodingAgent.Backend) -> CodingAgent {
        let a = CodingAgent(tasks: tasks, backend: backend)
        a.projectsRoot = WorkspacePolicy.projectsRoot(paths)
        a.scratchRoot = paths.root.appendingPathComponent("verify-scratch", isDirectory: true)
        a.worktreesRoot = paths.root.appendingPathComponent("worktrees", isDirectory: true)
        return a
    }

    private func launchCoding(_ agent: CodingAgent, _ id: String, _ req: CodingRequest, _ h: CodingProcess) {
        let conv = req.conversation
        Task.detached { [tasks, conversations] in
            let r = await agent.run(id, req, handle: h)
            if let parent = req.resumeOf, let result = r {
                tasks.setState(parent, result.state, result: "Resumed task \(id) ended \(result.state.rawValue): \((result.result ?? "").prefix(600))")
            }
            let files = (r?.artifacts ?? []).prefix(8).map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
            conversations.append(Message(role: .task, text: "Coding \(r?.state.rawValue ?? "?"): \(r?.result ?? "")\nFiles: \(files)", taskID: id), to: conv)
            await MainActor.run {
                CodingRegistry.shared.handles[id] = nil
                self.refresh()
                self.announceToVoice(conv, "Coding task \(r?.state.rawValue ?? "?") — \(String((r?.result ?? "").prefix(350)))")
            }
            _ = tasks
        }
    }

    /// Task management for voice and chat: status / cancel / resume / preview.
    func taskControl(_ action: String, taskID: String?, conversation conv: String, text: String? = nil) -> [String: Any] {
        let mine = tasks.all.filter { $0.conversationID == conv && $0.parentID == nil }.sorted { $0.updated > $1.updated }
        // Explicit IDs must belong to this conversation (strict isolation).
        if let tid = taskID, let t = tasks.get(tid), t.conversationID != conv {
            return ["status": "refused", "note": "That task belongs to another conversation."] }
        let target = taskID.flatMap { tasks.get($0) } ?? mine.first { !$0.state.isTerminal }
            ?? CodingRegistry.shared.lastCodingTask[conv].flatMap { tasks.get($0) } ?? mine.first
        func describe(_ t: TaskRecord) -> [String: Any] {
            let recent = t.events.suffix(6).map { "\($0.kind): \($0.detail.prefix(120))" }
            return ["task_id": t.id, "role": t.role, "objective": String(t.objective.prefix(160)), "state": t.state.rawValue,
                    "elapsed_s": Int(t.updated.timeIntervalSince(t.created)), "recent_events": recent,
                    "result": String((t.result ?? "").prefix(400)), "files": t.artifacts.prefix(10).map { URL(fileURLWithPath: $0).lastPathComponent }]
        }
        switch action {
        case "agents":
            // Per-agent progress straight from task records (no estimated percentages).
            let parents = tasks.all.filter { $0.conversationID == conv && $0.parentID == nil && $0.role == "supervisor" && !$0.state.isTerminal }
            let objectives: [[String: Any]] = parents.map { p in
                let kids = tasks.children(of: p.id)
                return ["task_id": p.id, "objective": String(p.objective.prefix(120)), "state": p.state.rawValue,
                        "agents_finished": kids.filter { $0.state == .done || $0.state == .unverified }.count, "agents_total": kids.count,
                        "agents": kids.map { k in ["task_id": k.id, "role": k.role, "state": k.state.rawValue,
                                                   "last_event": k.events.last.map { "\($0.kind): \($0.detail.prefix(100))" } ?? ""] }]
            }
            let browser: [[String: Any]] = BrowserAI.shared.activeRuns.map { r in
                ["task_id": r.taskID ?? "", "objective": String(r.objective.prefix(120)), "status": r.status, "steps": r.checkpoint.step,
                 "last": r.log.last ?? "", "visible": BrowserStore.shared.selected == r.tab?.id]
            }
            let coding = tasks.running.filter { $0.conversationID == conv && $0.role == "coding" }.map { describe($0) }
            return ["status": "ok", "objectives": objectives, "browser_agents": browser, "coding_agents": coding,
                    "agent_slots_in_use": AgentSlots.shared.active, "provider_throttled": AgentSlots.shared.throttledUntil != nil,
                    "note": "Native desktop actions are never parallel; they take turns on the shared desktop."]
        case "ghost":
            let objective = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !objective.isEmpty else { return ["status": "rejected", "note": "No objective to run in Ghost Mode."] }
            return startGhost(objective, conversation: conv)
        case "foreground", "background":
            let runs = BrowserAI.shared.activeRuns
            guard let run = taskID.flatMap({ id in runs.first { $0.taskID == id } }) ?? runs.last, let tab = run.tab else {
                return ["status": "none", "note": "No background browser agent is running. Native desktop tasks already run in the foreground."] }
            let store = BrowserStore.shared
            if action == "foreground" {
                store.selected = tab.id; store.wantsFront.toggle()
                return ["status": "foreground", "task_id": run.taskID ?? "", "note": "The agent's tab is now visible; it keeps working in its own isolated session. Do not type into it while it works."]
            }
            if store.selected == tab.id { store.selected = store.userTabs.first?.id }
            return ["status": "background", "task_id": run.taskID ?? "", "note": "The agent continues out of sight."]
        case "pause":
            if let t = target, Supervisor.pauseAgent(t.id, tasks: tasks) { refresh(); return ["status": "paused", "task_id": t.id, "note": "Only this agent paused; the others keep working."] }
            guard let t = target, t.state == .running else { return ["status": "none", "note": "Nothing is running to pause."] }
            pause(t.id)
            return ["status": tasks.get(t.id)?.state.rawValue ?? "unknown", "task_id": t.id]
        case "correct":
            let c = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !c.isEmpty else { return ["status": "rejected", "note": "No correction text."] }
            guard let t = target, !t.state.isTerminal, t.role == "universal",
                  Beta2Runtime.shared.activeLoopIDs.contains(t.id) else {
                return ["status": "none", "note": "No running Beta 2 task can take a correction; start a new request instead."] }
            Beta2Runtime.shared.amend(t.id, c)
            if t.state == .paused { resume(t.id) }
            tasks.event(t.id, "correction", String(c.prefix(200)))
            return ["status": "applied", "task_id": t.id, "note": "The running task will replan with this correction on its next step."]
        case "status":
            let active = tasks.running.filter { $0.conversationID == conv && $0.parentID == nil }
            guard let t = target else { return ["status": "none", "note": "No tasks in this conversation."] }
            var r: [String: Any] = ["status": "ok", "task": describe(t), "active_count": active.count]
            // "Why didn't it work?": actual strategies tried and their outcomes (privacy-safe).
            if [.failed, .unverified, .interrupted].contains(t.state) {
                r["recovery_attempts"] = t.events.filter { ["diagnose", "recover", "repair", "replan", "verify", "refused"].contains($0.kind) }
                    .suffix(8).map { "\($0.kind): \($0.detail.prefix(140))" }
                r["recent_learning"] = ExecutionLearning.shared.summary(last: 3)
            }
            return r
        case "cancel_all":
            // One stop for every surface: tasks in this conversation, browser actions/research/cursors, queued browser commands.
            let live = tasks.running.filter { $0.conversationID == conv && $0.parentID == nil }
            for t in live { cancel(t.id) }
            for t in BrowserStore.all.flatMap(\.tabs) { t.navGeneration += 1; if t.isLoading { t.webView.stopLoading() } }
            BrowserAI.shared.cancelAgent(); AgentCursorModel.shared.clear(); browserCommands.cancelAll()
            WorkspaceLedger.shared.cancelPlan()
            WorkspaceLedger.shared.record(.conversation, action: "stop everything", status: "ok", detail: "\(live.count) task(s) cancelled")
            return ["status": "cancelled", "cancelled_tasks": live.count, "note": "Everything in this conversation, plus browser actions and research, was stopped."]
        case "cancel":
            guard let t = target, !t.state.isTerminal else { return ["status": "none", "note": "Nothing is running to cancel."] }
            cancel(t.id)
            let h = CodingRegistry.shared.handles[t.id]
            let stopped = h?.isStopped ?? true
            return ["status": stopped ? "cancelled" : "cancellation_pending", "task_id": t.id,
                    "note": stopped ? "Executor stopped." : "Termination signalled; processes are shutting down."]
        case "resume":
            guard tasks.persistenceFailure == nil else { return ["status": "unavailable", "note": "Task storage is unavailable; nothing was resumed."] }
            guard let t = target else { return ["status": "none"] }
            if t.role == "coding" {
                guard let cp = t.checkpoint.flatMap({ try? JSONDecoder().decode(CodingAgent.Checkpoint.self, from: Data($0.utf8)) }),
                      [.interrupted, .failed, .cancelled, .unverified].contains(t.state) else {
                    return ["status": "refused", "note": "That task is \(t.state.rawValue); nothing to resume."] }
                let ws: URL
                do { ws = try WorkspacePolicy.revalidate(URL(fileURLWithPath: cp.workspace), projectsRoot: WorkspacePolicy.projectsRoot(paths)) }
                catch { return ["status": "refused", "note": "\(error)"] }
                if let owner = WorkspaceLocks.shared.owner(ws) { return ["status": "refused", "note": "Task \(owner) is still working there."] }
                CodingRegistry.shared.projectByConversation[conv] = ws
                guard let backend = codingBackend else { return ["status": "unavailable"] }
                let agent = makeCodingAgent(backend)
                if let child = tasks.children(of: t.id).first(where: { $0.role == "coding" }) {
                    return ["status": "refused", "note": "A resume task already exists (\(child.id)); resume that task to avoid starting a duplicate process."]
                }
                guard tasks.claimCodingResume(t.id) != nil else {
                    return ["status": "refused", "note": "Another resume request already claimed that coding task; no second process was launched."]
                }
                let req = CodingRequest(operation: CodingOperation(rawValue: cp.operation) ?? .improve,
                                        objective: cp.objective, workspace: URL(fileURLWithPath: cp.workspace), conversation: conv, resumeOf: t.id)
                let n = agent.submit(req)
                if tasks.persistenceFailure != nil {
                    tasks.setState(n.id, .interrupted, result: "Resume was not started because task persistence failed.")
                    return ["status": "unavailable", "note": "Task state could not be saved; no coding process was launched."]
                }
                let h = CodingProcess()
                CodingRegistry.shared.handles[n.id] = h; CodingRegistry.shared.lastCodingTask[conv] = n.id
                launchCoding(agent, n.id, req, h)
                return ["status": "queued", "task_id": n.id, "resumes": t.id, "note": "Continues in the same workspace; existing files are kept."]
            }
            if t.role == BrowserToolLifecycle.role {
                guard t.state == .paused else { return ["status": "refused", "note": "That browser task is \(t.state.rawValue); start a new browser request instead of replaying steps."] }
                resume(t.id)
                return ["status": "running", "task_id": t.id, "note": "Browser work resumed; earlier steps are not replayed."]
            }
            if t.role == "supervisor" {
                resume(t.id)
                return ["status": "submitted", "task_id": t.id]
            }
            if t.role == "computer" {
                return resumeRateLimitedComputerTask(t)
            }
            return ["status": "refused", "note": "Desktop actions are not replayed automatically unless paused for recovery; ask again to run them fresh."]
        case "preview":
            guard let ws = CodingRegistry.shared.projectByConversation[conv], let entry = CodingVerifier.previewEntry(ws) else {
                return ["status": "unavailable", "note": "No static web entry point (index.html) in the current project."] }
            NSWorkspace.shared.open(entry)   // local file only; no server, no deployment
            return ["status": "opened", "file": entry.lastPathComponent]
        case "select_project":
            guard let u = chooseProject(conversation: conv) else { return ["status": "cancelled"] }
            return ["status": "selected", "project": u.lastPathComponent]
        default:
            return ["status": "rejected", "note": "Unknown action"]
        }
    }
}
