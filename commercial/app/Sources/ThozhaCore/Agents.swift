import Foundation

/// Spec F-AGENT. Supervisor that decomposes an objective into real model calls
/// (research → development → verification), each a persisted child task.
public final class Supervisor: @unchecked Sendable {
    let tasks: TaskStore
    let provider: ReasoningProvider
    let memory: MemoryStore
    public var maxChildren = 4

    public init(tasks: TaskStore, provider: ReasoningProvider, memory: MemoryStore) {
        self.tasks = tasks; self.provider = provider; self.memory = memory
    }

    /// Runs an objective to completion. Returns the parent task id.
    /// Persisted progress so a restart resumes at the next child, never repeating finished ones.
    public struct Checkpoint: Codable, Equatable {
        public struct Sub: Codable, Equatable { public let role: String; public let objective: String }
        public var subtasks: [Sub]; public var completed: Int; public var prior: String; public var prev: String?
        public var workspace: String
    }

    @discardableResult
    public func run(objective: String, conversation: String, workspace: URL) async -> String {
        let parent = tasks.create(objective: objective, role: "supervisor", conversation: conversation, resumable: true)
        return await drive(parent.id, objective: objective, conversation: conversation, workspace: workspace, checkpoint: nil)
    }

    /// Resumes a requeued supervisor task from its checkpoint (after restart).
    @discardableResult
    public func resume(_ id: String) async -> String {
        guard let t = tasks.get(id), t.role == "supervisor", t.state == .queued || t.state == .paused else { return id }
        let cp = t.checkpoint.flatMap { try? JSONDecoder().decode(Checkpoint.self, from: Data($0.utf8)) }
        tasks.event(id, "resume", cp.map { "from step \($0.completed + 1)" } ?? "from start")
        let ws = cp.map { URL(fileURLWithPath: $0.workspace) } ?? FileManager.default.temporaryDirectory.appendingPathComponent(id)
        return await drive(id, objective: t.objective, conversation: t.conversationID, workspace: ws, checkpoint: cp)
    }

    private func save(_ id: String, _ cp: Checkpoint) {
        if let d = try? JSONEncoder().encode(cp) { tasks.update(id) { $0.checkpoint = String(decoding: d, as: UTF8.self) } }
    }

    private func drive(_ pid: String, objective: String, conversation: String, workspace: URL, checkpoint: Checkpoint?) async -> String {
        let parent = (id: pid, ())
        tasks.setState(parent.id, .running)
        let rev = memory.instructionRevision
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            var cp: Checkpoint
            if let c = checkpoint { cp = c } else {
                let plan = try await call(parent.id, "supervisor",
                    "Split the objective into at most \(maxChildren) sequential sub-tasks for roles research, development, verification. The last must be verification. Reply JSON {\"subtasks\":[{\"role\":\"…\",\"objective\":\"…\"}]}.",
                    objective)
                struct P: Decodable { let subtasks: [Checkpoint.Sub] }
                guard let s = plan.firstIndex(of: "{"), let e = plan.lastIndex(of: "}"),
                      let p = try? JSONDecoder().decode(P.self, from: Data(plan[s...e].utf8)), !p.subtasks.isEmpty
                else { tasks.setState(parent.id, .failed, result: "Supervisor returned no usable plan"); return parent.id }
                cp = Checkpoint(subtasks: Array(p.subtasks.prefix(maxChildren)), completed: 0, prior: "", prev: nil, workspace: workspace.path)
                save(parent.id, cp)
            }
            var prior = cp.prior; var prev = cp.prev
            for (i, sub) in cp.subtasks.enumerated() where i >= cp.completed {
                if tasks.get(parent.id)?.state == .cancelled { return parent.id }
                if tasks.pauseRequested(parent.id) {
                    tasks.clearPause(parent.id)
                    tasks.setState(parent.id, .paused, result: "Paused before step \(i + 1) of \(cp.subtasks.count)")
                    return parent.id
                }
                // Safe boundary: refresh instructions if they changed mid-run.
                if memory.instructionRevision != rev { tasks.event(parent.id, "instructions", "refreshed at step boundary") }
                let child = tasks.create(objective: sub.objective, role: sub.role, conversation: conversation,
                                         parent: parent.id, dependsOn: prev.map { [$0] } ?? [])
                tasks.setState(child.id, .running)
                let out = try await call(child.id, sub.role,
                    sub.role == "verification"
                    ? "You are an independent verification agent. Check the previous results against the objective critically. End with a line exactly 'VERDICT: PASS' only if the deliverable fully meets the objective, otherwise 'VERDICT: FAIL' with reasons."
                    : "You are a \(sub.role) agent. Produce the deliverable as plain text. If writing a file, start a line with FILE: name, then the content, then END FILE.",
                    "Objective: \(sub.objective)\nPrevious results:\n\(prior.suffix(6000))")
                let files = try Self.writeFiles(out, into: workspace)
                tasks.update(child.id) { $0.artifacts = files }
                tasks.setState(child.id, sub.role == "verification" ? Self.verdict(out) : .done, result: String(out.prefix(1500)))
                prior += "\n[\(sub.role)] \(out.prefix(3000))"; prev = child.id
                cp.completed = i + 1; cp.prior = String(prior.suffix(9000)); cp.prev = prev
                save(parent.id, cp)
            }
            let kids = tasks.children(of: parent.id)
            let verified = kids.contains { $0.role == "verification" && $0.state == .done }
            tasks.update(parent.id) { $0.artifacts = kids.flatMap { $0.artifacts } }
            tasks.setState(parent.id, verified ? .done : .unverified,
                           result: verified ? "Completed and verified by an independent agent" : "Completed without independent verification")
        } catch {
            tasks.setState(parent.id, .failed, result: "\(error)")
        }
        return parent.id
    }

    private func call(_ taskID: String, _ role: String, _ system: String, _ user: String) async throws -> String {
        let r = try await provider.complete(system: system + "\n" + memory.contextBlock(forAgent: true, query: user), user: user, effort: "low")
        tasks.update(taskID) { $0.tokensIn += r.tokensIn; $0.tokensOut += r.tokensOut }
        tasks.event(taskID, "model", "\(role) reply \(r.text.count) chars")
        return r.text
    }

    static func verdict(_ s: String) -> TaskRecord.State {
        let l = s.lowercased()
        if l.contains("verdict: fail") || l.contains("verdict: unverified") { return .unverified }
        return l.contains("verdict: pass") ? .done : .unverified
    }

    /// Writes FILE blocks safely inside the workspace (no path traversal).
    static func writeFiles(_ s: String, into dir: URL) throws -> [String] {
        var files: [String] = []; var name: String?; var buf: [Substring] = []
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("FILE:") { name = line.dropFirst(5).trimmingCharacters(in: .whitespaces); buf = []; continue }
            if line.hasPrefix("END FILE"), let n = name {
                let safe = URL(fileURLWithPath: n).lastPathComponent
                guard !safe.isEmpty, safe != "..", !safe.hasPrefix(".") else { name = nil; continue }
                let url = dir.appendingPathComponent(safe)
                try buf.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                files.append(url.path); name = nil; continue
            }
            if name != nil { buf.append(line) }
        }
        return files
    }
}
