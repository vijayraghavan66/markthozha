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
    @discardableResult
    public func run(objective: String, conversation: String, workspace: URL) async -> String {
        let parent = tasks.create(objective: objective, role: "supervisor", conversation: conversation)
        tasks.setState(parent.id, .running)
        let rev = memory.instructionRevision
        do {
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
            let plan = try await call(parent.id, "supervisor",
                "Split the objective into at most \(maxChildren) sequential sub-tasks for roles research, development, verification. Reply JSON {\"subtasks\":[{\"role\":\"…\",\"objective\":\"…\"}]}.",
                objective)
            struct P: Decodable { struct S: Decodable { let role: String; let objective: String }; let subtasks: [S] }
            guard let s = plan.firstIndex(of: "{"), let e = plan.lastIndex(of: "}"),
                  let p = try? JSONDecoder().decode(P.self, from: Data(plan[s...e].utf8)), !p.subtasks.isEmpty
            else { tasks.setState(parent.id, .failed, result: "Supervisor returned no usable plan"); return parent.id }

            var prior = ""; var prev: String?
            for sub in p.subtasks.prefix(maxChildren) {
                if tasks.get(parent.id)?.state == .cancelled { return parent.id }
                // Safe boundary: refresh instructions if they changed mid-run.
                if memory.instructionRevision != rev { tasks.event(parent.id, "instructions", "refreshed at step boundary") }
                let child = tasks.create(objective: sub.objective, role: sub.role, conversation: conversation,
                                         parent: parent.id, dependsOn: prev.map { [$0] } ?? [])
                tasks.setState(child.id, .running)
                let out = try await call(child.id, sub.role,
                    "You are a \(sub.role) agent. Produce the deliverable as plain text. If writing a file, start a line with FILE: name, then the content, then END FILE.",
                    "Objective: \(sub.objective)\nPrevious results:\n\(prior.suffix(6000))")
                let files = try Self.writeFiles(out, into: workspace)
                tasks.update(child.id) { $0.artifacts = files }
                tasks.setState(child.id, sub.role == "verification" ? Self.verdict(out) : .done, result: String(out.prefix(1500)))
                prior += "\n[\(sub.role)] \(out.prefix(3000))"; prev = child.id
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
