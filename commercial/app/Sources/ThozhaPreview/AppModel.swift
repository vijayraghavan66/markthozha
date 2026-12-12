import SwiftUI
import CryptoKit
import ThozhaCore
import ThozhaAX

/// Single source of truth for the UI. Everything shown is read from the stores.
@MainActor
final class AppModel: ObservableObject {
    let paths = AppPaths.default()
    let conversations: ConversationStore
    let memory: MemoryStore
    let tasks: TaskStore
    let skills: SkillStore
    let ledger: UsageLedger
    let secrets: SecretStore = KeychainStore()

    @Published var currentID: String = ""
    @Published var revision = 0          // bump to refresh views after store mutations
    @Published var draft = ""
    @Published var busy = false
    @Published var lastError: String?
    @Published var onboarded: Bool
    @Published var license: LicenseStatus = .noLicense
    @Published var recovered: (requeued: [String], interrupted: [String]) = ([], [])

    init() {
        conversations = ConversationStore(paths: paths)
        memory = MemoryStore(paths: paths)
        tasks = TaskStore(paths: paths)
        skills = SkillStore(paths: paths)
        ledger = UsageLedger(paths: paths)
        onboarded = FileManager.default.fileExists(atPath: paths.file("onboarded").path)
        recovered = tasks.recoverAfterRestart()
        currentID = conversations.currentOrFirst().id
        tasks.onChange = { [weak self] in Task { @MainActor in self?.revision += 1 } }
        loadLicense()
    }

    var hasOpenAIKey: Bool { (secrets.get("openai") ?? "").isEmpty == false }
    var current: Conversation? { _ = revision; return conversations.get(currentID) }
    var provider: ReasoningProvider { MeteredProvider(inner: OpenAIProvider(secrets: secrets), ledger: ledger) }

    func refresh() { revision += 1 }

    func select(_ id: String) { conversations.select(id); currentID = id; refresh() }
    func newConversation() { currentID = conversations.create().id; refresh() }

    func finishOnboarding() {
        try? FileManager.default.createDirectory(at: paths.root, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: paths.file("onboarded").path, contents: Data())
        onboarded = true
    }

    // MARK: chat

    func send() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !busy else { return }
        draft = ""
        let conv = currentID
        conversations.append(Message(role: .user, text: text), to: conv)
        refresh()
        if let (kind, body) = MemoryStore.classify(text) {
            memory.remember(body, kind: kind, conversation: conv)
            conversations.append(Message(role: .assistant, text: kind == .instruction ? "Saved as an instruction for all conversations." : "Remembered."), to: conv)
            refresh(); return
        }
        if text.lowercased().hasPrefix("agent:") || text.lowercased().hasPrefix("build ") {
            startAgents(objective: text.replacingOccurrences(of: "agent:", with: ""), conversation: conv); return
        }
        if text.lowercased().hasPrefix("do:") {
            startObjective(String(text.dropFirst(3)).trimmingCharacters(in: .whitespaces), conversation: conv); return
        }
        busy = true
        let history = (conversations.get(conv)?.messages.suffix(16) ?? []).map { "\($0.role.rawValue): \($0.text)" }.joined(separator: "\n")
        let system = "You are Thozha, a personal macOS assistant developed by Vijay Raghavan P. Reasoning runs on OpenAI models via the user's own API key. Be concise.\n" + memory.contextBlock(forAgent: false)
        let p = provider
        Task {
            do {
                let r = try await p.complete(system: system, user: history, effort: "low")
                conversations.append(Message(role: .assistant, text: r.text), to: conv)
            } catch { lastError = "\(error)" ; conversations.append(Message(role: .system, text: "Not sent to a model: \(error)"), to: conv) }
            busy = false; refresh()
        }
    }

    func startAgents(objective: String, conversation: String) {
        let sup = Supervisor(tasks: tasks, provider: provider, memory: memory)
        let ws = paths.root.appendingPathComponent("workspaces").appendingPathComponent(newID("ws"))
        conversations.append(Message(role: .assistant, text: "Started background agents. Progress is in Activity."), to: conversation)
        refresh()
        Task.detached { [tasks, conversations] in
            let id = await sup.run(objective: objective, conversation: conversation, workspace: ws)
            let t = tasks.get(id)
            conversations.append(Message(role: .task, text: "Task \(t?.state.rawValue ?? "?"): \(t?.result ?? "")\nArtifacts: \(t?.artifacts.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ") ?? "")", taskID: id), to: conversation)
            await MainActor.run { self.refresh() }
        }
    }

    func startObjective(_ objective: String, conversation: String) {
        guard AXEnvironment.trusted else {
            conversations.append(Message(role: .system, text: "Accessibility permission is required for computer actions."), to: conversation); refresh(); return
        }
        let t = tasks.create(objective: objective, role: "computer", conversation: conversation)
        tasks.setState(t.id, .running)
        let engine = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
        engine.isCancelled = { [tasks] in tasks.get(t.id)?.state == .cancelled }
        engine.onStep = { [tasks] e in tasks.event(t.id, e.outcome.rawValue, "\(e.step.action) \(e.step.target)") }
        Task.detached { [tasks, conversations] in
            let app = NSWorkspace.shared.runningApplications.first { $0.isActive == false && $0.activationPolicy == .regular && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }?.localizedName
            let r = await engine.run(objective: objective, app: nil ?? app)
            let state: TaskRecord.State = switch r.status { case .verified: .done; case .unverified, .budget: .unverified
                case .cancelled: .cancelled; case .awaitingApproval: .awaitingApproval; case .failed: .failed }
            tasks.setState(t.id, state, result: r.summary)
            conversations.append(Message(role: .task, text: "\(r.status.rawValue): \(r.summary)", taskID: t.id), to: conversation)
            await MainActor.run { self.refresh() }
        }
    }

    func cancel(_ id: String) {
        tasks.setState(id, .cancelled)
        for c in tasks.children(of: id) where !c.state.isTerminal { tasks.setState(c.id, .cancelled) }
    }

    // MARK: license

    var licensePublicKey: Curve25519.Signing.PublicKey? {
        guard let url = Bundle.main.url(forResource: "license", withExtension: "pub"),
              let s = try? String(contentsOf: url, encoding: .utf8),
              let d = Data(base64Encoded: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        return try? .init(rawRepresentation: d)
    }

    func loadLicense() {
        guard let tok = secrets.get("license"), let pk = licensePublicKey else { license = .noLicense; return }
        license = LicenseCodec.verify(tok, publicKey: pk)
    }

    func activate(_ token: String) {
        guard let pk = licensePublicKey else { license = .malformed; return }
        let s = LicenseCodec.verify(token, publicKey: pk)
        if s.isUsable { try? secrets.set(token.trimmingCharacters(in: .whitespacesAndNewlines), for: "license") }
        license = s
    }
}
