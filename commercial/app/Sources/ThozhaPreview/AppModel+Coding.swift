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
        if let p = config.primary, p.method == .cli, Self.cliAllowed { return .cli(p.vendor == .openai ? .codex : .claude) }
        let prov = provider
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
        guard let backend = codingBackend else {
            return ["status": "unavailable", "error": "No coding engine is configured (Settings › Reasoning)."] }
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
        let agent = CodingAgent(tasks: tasks, backend: backend)
        let resumeOf: String? = nil
        let req = CodingRequest(operation: operation, objective: objective, workspace: workspace, conversation: conv, resumeOf: resumeOf)
        let t = agent.submit(req)
        let h = CodingProcess(); reg.handles[t.id] = h; reg.lastCodingTask[conv] = t.id
        conversations.append(Message(role: .task, text: "Coding agent queued (\(operation.rawValue), \(agent.providerName)) in \(workspace.lastPathComponent).", taskID: t.id), to: conv)
        refresh()
        launchCoding(agent, t.id, req, h)
        return ["status": "running", "task_id": t.id, "operation": operation.rawValue, "workspace": workspace.lastPathComponent,
                "provider": agent.providerName, "note": "Work is running in the background. Do not claim it is finished; the result will be announced."]
    }

    private func launchCoding(_ agent: CodingAgent, _ id: String, _ req: CodingRequest, _ h: CodingProcess) {
        let conv = req.conversation
        Task.detached { [tasks, conversations] in
            let r = await agent.run(id, req, handle: h)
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
    func taskControl(_ action: String, taskID: String?, conversation conv: String) -> [String: Any] {
        let mine = tasks.all.filter { $0.conversationID == conv && $0.parentID == nil }.sorted { $0.updated > $1.updated }
        let target = taskID.flatMap { tasks.get($0) } ?? CodingRegistry.shared.lastCodingTask[conv].flatMap { tasks.get($0) }
            ?? mine.first { !$0.state.isTerminal } ?? mine.first
        func describe(_ t: TaskRecord) -> [String: Any] {
            let recent = t.events.suffix(6).map { "\($0.kind): \($0.detail.prefix(120))" }
            return ["task_id": t.id, "role": t.role, "objective": String(t.objective.prefix(160)), "state": t.state.rawValue,
                    "elapsed_s": Int(t.updated.timeIntervalSince(t.created)), "recent_events": recent,
                    "result": String((t.result ?? "").prefix(400)), "files": t.artifacts.prefix(10).map { URL(fileURLWithPath: $0).lastPathComponent }]
        }
        switch action {
        case "status":
            let active = tasks.running.filter { $0.conversationID == conv && $0.parentID == nil }
            guard let t = target else { return ["status": "none", "note": "No tasks in this conversation."] }
            return ["status": "ok", "task": describe(t), "active_count": active.count]
        case "cancel":
            guard let t = target, !t.state.isTerminal else { return ["status": "none", "note": "Nothing is running to cancel."] }
            cancel(t.id)
            return ["status": "cancelled", "task_id": t.id, "note": "Cancellation sent to the running executor."]
        case "resume":
            guard let t = target else { return ["status": "none"] }
            if t.role == "coding" {
                guard let cp = t.checkpoint.flatMap({ try? JSONDecoder().decode(CodingAgent.Checkpoint.self, from: Data($0.utf8)) }),
                      [.interrupted, .failed, .cancelled, .unverified].contains(t.state) else {
                    return ["status": "refused", "note": "That task is \(t.state.rawValue); nothing to resume."] }
                CodingRegistry.shared.projectByConversation[conv] = URL(fileURLWithPath: cp.workspace)
                guard let backend = codingBackend else { return ["status": "unavailable"] }
                let agent = CodingAgent(tasks: tasks, backend: backend)
                let req = CodingRequest(operation: CodingOperation(rawValue: cp.operation) == .build ? .improve : CodingOperation(rawValue: cp.operation) ?? .improve,
                                        objective: cp.objective, workspace: URL(fileURLWithPath: cp.workspace), conversation: conv, resumeOf: t.id)
                let n = agent.submit(req); let h = CodingProcess()
                CodingRegistry.shared.handles[n.id] = h; CodingRegistry.shared.lastCodingTask[conv] = n.id
                launchCoding(agent, n.id, req, h)
                return ["status": "running", "task_id": n.id, "resumes": t.id]
            }
            if t.role == "supervisor" { resume(t.id); return ["status": "submitted", "task_id": t.id] }
            return ["status": "refused", "note": "Desktop actions are not replayed automatically; ask again to run them fresh."]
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
