import Foundation
import Darwin

/// Dedicated development executor (behavioural parity with Personal's dev agent:
/// build / improve / fix / feature / inspect / status / cancel / resume / verify / preview).
/// Independently implemented for the commercial tree; no Personal source is included.
///
/// Contract: the agent runs the user's official coding CLI *inside an approved project
/// directory* (never a temp dir with read-only text replies), tracks the real process
/// group, streams structured progress into the task record, enforces overall and
/// inactivity budgets, cancels by killing the whole process group, preserves partial
/// artifacts, and only reports `done` when independent checks pass.
public enum CodingOperation: String, Codable, Sendable, CaseIterable {
    case build, improve, fix, feature, inspect
    public var writes: Bool { self != .inspect }
}

public struct CodingRequest: Sendable {
    public var operation: CodingOperation
    public var objective: String
    public var workspace: URL
    public var conversation: String
    public var resumeOf: String?
    public init(operation: CodingOperation, objective: String, workspace: URL, conversation: String, resumeOf: String? = nil) {
        self.operation = operation; self.objective = objective; self.workspace = workspace
        self.conversation = conversation; self.resumeOf = resumeOf
    }
}

public enum WorkspacePolicy {
    public enum Refusal: Error, CustomStringConvertible, Equatable {
        case notApproved(String)
        public var description: String { if case .notApproved(let s) = self { return s }; return "" }
    }

    /// Disposable project root owned by Thozha.
    public static func projectsRoot(_ paths: AppPaths) -> URL { paths.root.appendingPathComponent("projects", isDirectory: true) }

    public static func slug(_ s: String) -> String {
        let words = s.lowercased().replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
            .split(separator: " ").filter { !["a", "an", "the", "me", "build", "create", "make", "small", "simple", "please"].contains($0) }
        let base = words.prefix(4).joined(separator: "-")
        return base.isEmpty ? "project" : String(base.prefix(40))
    }

    /// A new, empty directory under the projects root.
    public static func newProject(_ paths: AppPaths, objective: String) throws -> URL {
        let root = projectsRoot(paths)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var url = root.appendingPathComponent(slug(objective))
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) { url = root.appendingPathComponent("\(slug(objective))-\(n)"); n += 1 }
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        return url
    }

    /// Existing directories must be explicitly selected by the user and must not be the
    /// home folder, a system location, the Thozha source tree or contain credentials stores.
    public static func validateExisting(_ url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) throws -> URL {
        let u = url.standardizedFileURL.resolvingSymlinksInPath()
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: u.path, isDirectory: &isDir), isDir.boolValue else {
            throw Refusal.notApproved("That folder does not exist.") }
        let h = home.standardizedFileURL.resolvingSymlinksInPath().path
        guard u.path.hasPrefix(h + "/") else { throw Refusal.notApproved("Only folders inside your home folder can be used.") }
        let rel = String(u.path.dropFirst(h.count + 1))
        let first = rel.split(separator: "/").first.map(String.init) ?? ""
        if ["Library", ".ssh", ".codex", ".claude", ".config", ".gnupg", "Applications"].contains(first) || rel.split(separator: "/").count < 2 && ["Desktop", "Documents", "Downloads", "Projects"].contains(first) {
            throw Refusal.notApproved("\(rel) is too broad or sensitive; select a specific project folder.") }
        if FileManager.default.fileExists(atPath: u.appendingPathComponent("commercial/app/Sources/ThozhaCore").path)
            || u.path.contains("/Thozha-3.0") {
            throw Refusal.notApproved("Thozha's own source tree is never modified by the coding agent.") }
        return u
    }
}

/// Parsed progress from a CLI's structured stream (Codex `--json`, Claude `stream-json`).
public enum CodingEventParser {
    public static func parse(_ line: String) -> (kind: String, detail: String)? {
        guard let o = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
        // Codex exec --json: {"type":"item.completed","item":{"type":"command_execution"|"file_change"|"agent_message",...}}
        if let type = o["type"] as? String {
            if let item = o["item"] as? [String: Any], let it = item["type"] as? String {
                switch it {
                case "command_execution": return type == "item.started" ? ("command", String((item["command"] as? String ?? "").prefix(160))) : nil
                case "file_change":
                    let ch = (item["changes"] as? [[String: Any]] ?? []).compactMap { c -> String? in
                        guard let p = c["path"] as? String else { return nil }; return "\(c["kind"] as? String ?? "edit") \(URL(fileURLWithPath: p).lastPathComponent)" }
                    return type == "item.completed" ? ("files", ch.joined(separator: ", ")) : nil
                case "agent_message": return type == "item.completed" ? ("message", String((item["text"] as? String ?? "").prefix(300))) : nil
                case "reasoning": return nil
                default: return nil
                }
            }
            if type == "turn.completed" { return ("turn", "completed") }
            if type == "turn.failed" || type == "error" { return ("error", String(describing: o["error"] ?? o["message"] ?? "").prefix(200).description) }
            // Claude stream-json: {"type":"assistant","message":{"content":[{"type":"tool_use","name":"Write","input":{...}}]}}
            if type == "assistant", let m = o["message"] as? [String: Any], let content = m["content"] as? [[String: Any]] {
                for c in content {
                    if c["type"] as? String == "tool_use" {
                        let name = c["name"] as? String ?? "tool"
                        let input = c["input"] as? [String: Any] ?? [:]
                        let what = (input["file_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent } ?? (input["command"] as? String).map { String($0.prefix(120)) } ?? ""
                        return (["Write", "Edit", "MultiEdit"].contains(name) ? "files" : name == "Bash" ? "command" : "tool", "\(name) \(what)")
                    }
                    if c["type"] as? String == "text", let t = c["text"] as? String, !t.isEmpty { return ("message", String(t.prefix(300))) }
                }
            }
            if type == "result" { return ((o["is_error"] as? Bool) == true ? "error" : "turn", String((o["subtype"] as? String ?? "result").prefix(80))) }
        }
        return nil
    }
}

/// Independent, deterministic verification of deliverables (no model involved).
public enum CodingVerifier {
    public struct Report: Sendable, Equatable { public var passed: Bool; public var evidence: [String] }

    static let ignored: Set<String> = [".git", "node_modules", "__pycache__", ".venv", "venv", ".thozha-agent"]

    public static func files(in ws: URL, limit: Int = 2000) -> [String] {
        let root = ws.standardizedFileURL.resolvingSymlinksInPath()
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return [] }
        var out: [String] = []
        for case let u as URL in e {
            if ignored.contains(u.lastPathComponent) { e.skipDescendants(); continue }
            if (try? u.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
                let p = u.resolvingSymlinksInPath().path
                guard p.hasPrefix(root.path + "/") else { continue }
                out.append(String(p.dropFirst(root.path.count + 1)))
                if out.count >= limit { break }
            }
        }
        return out.sorted()
    }

    /// Runs only bounded, side-effect-free checks: Python byte-compilation, test discovery
    /// when the project ships tests (no network, 60 s), and HTML entry presence.
    public static func verify(_ ws: URL, before: [String: Date], operation: CodingOperation) async -> Report {
        let now = files(in: ws)
        var ev: [String] = []; var ok = true
        let changed = now.filter { p in
            let d = (try? FileManager.default.attributesOfItem(atPath: ws.appendingPathComponent(p).path)[.modificationDate] as? Date) ?? nil
            return before[p] == nil || (d != nil && d! > before[p]!)
        }
        ev.append("\(now.count) files; \(changed.count) created or modified")
        if operation.writes && changed.isEmpty { ok = false; ev.append("no file was created or changed") }
        let py = now.filter { $0.hasSuffix(".py") }
        if !py.isEmpty {
            let r = await CLIRunner.run("/usr/bin/env", ["python3", "-m", "py_compile"] + py.prefix(200), timeout: 60, cwd: ws)
            if r.code == 0 { ev.append("python3 -m py_compile: \(py.count) files OK") } else { ok = false; ev.append("py_compile failed: \(r.err.suffix(300))") }
            if now.contains(where: { $0.hasPrefix("test") || $0.contains("/test_") || $0.hasPrefix("tests/") }) {
                var env = ["PYTHONDONTWRITEBYTECODE": "1"]; env["NO_NETWORK"] = "1"
                let t = await CLIRunner.run("/usr/bin/env", ["python3", "-m", "unittest", "discover", "-q"], timeout: 90, cwd: ws)
                let pytestish = (t.out + t.err)
                if t.code == 0 { ev.append("unittest discover: passed (\(pytestish.components(separatedBy: "Ran ").last?.prefix(30) ?? ""))") }
                else if pytestish.contains("Ran 0 tests") { ev.append("unittest discover: no unittest tests found") }
                else { ok = false; ev.append("unittest discover failed: \(pytestish.suffix(300))") }
            }
        }
        if now.contains(where: { $0.hasSuffix(".html") }) {
            let idx = now.first { $0 == "index.html" || $0.hasSuffix("/index.html") }
            ev.append(idx.map { "HTML entry: \($0)" } ?? "HTML files present (no index.html)")
            if let idx, let s = try? String(contentsOf: ws.appendingPathComponent(idx), encoding: .utf8) {
                if !s.lowercased().contains("<html") && !s.lowercased().contains("<!doctype") { ok = false; ev.append("index.html is not an HTML document") }
            }
        }
        return Report(passed: ok, evidence: ev)
    }

    public static func snapshot(_ ws: URL) -> [String: Date] {
        Dictionary(uniqueKeysWithValues: files(in: ws).map { p in
            (p, (try? FileManager.default.attributesOfItem(atPath: ws.appendingPathComponent(p).path)[.modificationDate] as? Date) ?? .distantPast)
        })
    }

    public static func previewEntry(_ ws: URL) -> URL? {
        let fs = files(in: ws)
        for c in ["index.html", "public/index.html", "dist/index.html", "docs/index.html", "site/index.html"] where fs.contains(c) {
            return ws.appendingPathComponent(c)
        }
        return nil
    }
}

/// Live handle on one running CLI process group. Cancellation kills the group.
public final class CodingProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var pid: pid_t = 0
    private var cancelled = false
    public init() {}
    func attach(_ p: pid_t) { lock.lock(); pid = p; let c = cancelled; lock.unlock(); if c { kill() } }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public var processID: pid_t { lock.lock(); defer { lock.unlock() }; return pid }
    public func cancel() { lock.lock(); cancelled = true; lock.unlock(); kill() }
    func kill() {
        let p = processID; guard p > 0 else { return }
        // setpgid after exec can race, so also walk the live process tree.
        let tree = Self.descendants(of: p) + [p]
        Darwin.kill(-p, SIGTERM); tree.forEach { Darwin.kill($0, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            Darwin.kill(-p, SIGKILL); (Self.descendants(of: p) + tree).forEach { Darwin.kill($0, SIGKILL) }
        }
    }

    public static func descendants(of pid: pid_t) -> [pid_t] {
        var out: [pid_t] = []; var stack = [pid]
        while let cur = stack.popLast(), out.count < 512 {
            var buf = [pid_t](repeating: 0, count: 256)
            let n = proc_listchildpids(cur, &buf, Int32(buf.count * MemoryLayout<pid_t>.size))
            let kids = n > 0 ? Array(buf.prefix(Int(n))).filter { $0 > 0 } : []
            out += kids; stack += kids
        }
        return out
    }

    public static func isAlive(_ pid: pid_t) -> Bool { pid > 0 && Darwin.kill(pid, 0) == 0 }
}

public final class CodingAgent: @unchecked Sendable {
    public enum Backend: Sendable { case cli(CLITool), api(ReasoningProvider) }
    let tasks: TaskStore
    let backend: Backend
    public var overallBudget: TimeInterval = 900
    public var inactivityBudget: TimeInterval = 240

    public init(tasks: TaskStore, backend: Backend) { self.tasks = tasks; self.backend = backend }

    public var providerName: String {
        switch backend { case .cli(let t): t == .codex ? "Codex CLI" : "Claude Code CLI"; case .api(let p): p.name }
    }

    public struct Checkpoint: Codable, Equatable {
        public var operation: String; public var workspace: String; public var objective: String; public var provider: String
    }

    /// Creates the task record (queued). Run separately so the caller can register cancellation first.
    public func submit(_ r: CodingRequest) -> TaskRecord {
        let t = tasks.create(objective: r.objective, role: "coding", conversation: r.conversation, resumable: false)
        let cp = Checkpoint(operation: r.operation.rawValue, workspace: r.workspace.path, objective: r.objective, provider: providerName)
        tasks.update(t.id) { $0.checkpoint = (try? JSONEncoder().encode(cp)).map { String(decoding: $0, as: UTF8.self) } }
        tasks.event(t.id, "workspace", "\(r.operation.rawValue) in \(r.workspace.path) via \(providerName)")
        if let prior = r.resumeOf { tasks.event(t.id, "resume", "continues \(prior)") }
        return t
    }

    static func prompt(_ r: CodingRequest, resumeNote: String?) -> String {
        let rules = """
        You are Thozha's coding agent working ONLY inside the current directory (an approved project workspace).
        Rules: do not read or write outside it; do not access credentials; do not deploy, publish, push or install global packages; \
        no network unless strictly needed for the task. Prefer the standard library. Keep the project runnable with a short README.md.
        When tests are appropriate, add Python unittest-compatible tests and run them. Finish with a 3-line summary of what changed and how it was verified.
        """
        let op: String
        switch r.operation {
        case .build: op = "Create a new project here that fulfils the objective."
        case .improve: op = "Improve the existing project here as requested. Read it first; keep unrelated code unchanged."
        case .fix: op = "Find and fix the bug described. Reproduce it first if possible, then verify the fix."
        case .feature: op = "Implement the requested feature in the existing project, following its conventions."
        case .inspect: op = "Inspect and explain this project. Do NOT modify any file."
        }
        return "\(rules)\n\n\(op)\n\(resumeNote.map { "This continues interrupted work; inspect existing files and finish what remains. \($0)\n" } ?? "")Objective: \(r.objective)"
    }

    static func args(_ tool: CLITool, operation: CodingOperation, workspace: URL) -> [String] {
        switch tool {
        case .codex:
            return ["exec", "--json", "--skip-git-repo-check", "--color", "never",
                    "-s", operation.writes ? "workspace-write" : "read-only",
                    "-c", "approval_policy=\"never\"", "-c", "sandbox_workspace_write.network_access=false",
                    "-C", workspace.path, "-"]
        case .claude:
            return ["-p", "--output-format", "stream-json", "--verbose",
                    "--permission-mode", operation.writes ? "acceptEdits" : "plan",
                    "--allowedTools", operation.writes ? "Read,Write,Edit,MultiEdit,Glob,Grep,Bash(python3:*),Bash(ls:*)" : "Read,Glob,Grep"]
        }
    }

    /// Runs the task to a terminal state. Returns the final record.
    @discardableResult
    public func run(_ id: String, _ r: CodingRequest, handle: CodingProcess) async -> TaskRecord? {
        let started = Date()
        guard !handle.isCancelled, tasks.get(id)?.state != .cancelled else {
            tasks.setState(id, .cancelled, result: "Cancelled before start"); return tasks.get(id) }
        tasks.setState(id, .running)
        let before = CodingVerifier.snapshot(r.workspace)
        let resumeNote = r.resumeOf.flatMap { tasks.get($0)?.result }.map { "Previous status: \($0.prefix(400))" }
        var summary = ""
        switch backend {
        case .cli(let tool):
            guard let path = CLIRunner.locate(tool) else {
                tasks.setState(id, .failed, result: "\(providerName) is not installed. \(tool.installHint)"); return tasks.get(id) }
            let out = await stream(path: path, args: Self.args(tool, operation: r.operation, workspace: r.workspace),
                                   stdin: Self.prompt(r, resumeNote: resumeNote), cwd: r.workspace, taskID: id, handle: handle)
            summary = out.lastMessage
            if handle.isCancelled || tasks.get(id)?.state == .cancelled {
                let files = CodingVerifier.files(in: r.workspace)
                tasks.update(id) { $0.artifacts = files.map { r.workspace.appendingPathComponent($0).path } }
                tasks.setState(id, .cancelled, result: "Cancelled; process group \(out.pid) stopped. Partial files kept: \(files.count)")
                return tasks.get(id)
            }
            if let why = out.timeout {
                tasks.update(id) { $0.resumable = true }
                tasks.setState(id, .interrupted, result: "Stopped: \(why). Partial work kept in \(r.workspace.lastPathComponent); say continue to resume.")
                return tasks.get(id)
            }
            if out.code != 0 {
                tasks.update(id) { $0.resumable = true }
                tasks.setState(id, .failed, result: "\(providerName) exited \(out.code): \(Redactor.redact(out.stderrTail))")
                return tasks.get(id)
            }
        case .api(let provider):
            // API mode: model output is applied as FILE blocks inside the workspace (no command execution).
            do {
                let existing = CodingVerifier.files(in: r.workspace).prefix(60).joined(separator: "\n")
                let rep = try await provider.complete(system: Self.prompt(r, resumeNote: resumeNote) +
                    "\nYou cannot run commands. For each file write a line `FILE: relative/path`, the full content, then `END FILE`.",
                    user: "Existing files:\n\(existing)", effort: "high")
                if handle.isCancelled || tasks.get(id)?.state == .cancelled { tasks.setState(id, .cancelled, result: "Cancelled before files were written"); return tasks.get(id) }
                let written = r.operation.writes ? try Self.writeFiles(rep.text, into: r.workspace) : []
                tasks.event(id, "files", written.joined(separator: ", "))
                summary = String(rep.text.components(separatedBy: "END FILE").last?.prefix(400) ?? "")
            } catch {
                tasks.setState(id, .failed, result: "\(error)"); return tasks.get(id)
            }
        }
        tasks.setState(id, .verifying)
        let rep = await CodingVerifier.verify(r.workspace, before: before, operation: r.operation)
        for e in rep.evidence { tasks.event(id, "verify", e) }
        let files = CodingVerifier.files(in: r.workspace)
        tasks.update(id) { $0.artifacts = files.prefix(200).map { r.workspace.appendingPathComponent($0).path } }
        let secs = Int(Date().timeIntervalSince(started))
        let text = "\(r.operation == .inspect ? "Inspection" : "Work") finished in \(secs) s in \(r.workspace.lastPathComponent). Checks: \(rep.evidence.joined(separator: "; ")). \(summary.isEmpty ? "" : "Agent summary: \(summary.prefix(400))")"
        // Inspection succeeds when nothing changed; writes need passing independent checks.
        let state: TaskRecord.State = r.operation == .inspect ? (rep.evidence.contains { $0.contains("0 created") } ? .done : .unverified)
            : (rep.passed ? .done : .unverified)
        tasks.setState(id, state, result: text)
        return tasks.get(id)
    }

    struct StreamResult { var code: Int32; var pid: pid_t; var timeout: String?; var lastMessage: String; var stderrTail: String }

    /// Spawns the CLI in its own process group, parses JSONL progress, enforces budgets.
    func stream(path: String, args: [String], stdin: String, cwd: URL, taskID: String, handle: CodingProcess) async -> StreamResult {
        await withCheckedContinuation { (cont: CheckedContinuation<StreamResult, Never>) in
            let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (CLIRunner.searchPaths + [env["PATH"] ?? ""]).joined(separator: ":")
            for k in env.keys where k.hasSuffix("_API_KEY") || k.hasSuffix("_TOKEN") || k.hasPrefix("AWS_") { env[k] = nil }
            p.environment = env; p.currentDirectoryURL = cwd
            let o = Pipe(), e = Pipe(), i = Pipe()
            p.standardOutput = o; p.standardError = e; p.standardInput = i
            let s = StreamState()
            o.fileHandleForReading.readabilityHandler = { [tasks] h in
                let d = h.availableData; guard !d.isEmpty else { return }
                for l in s.feed(d) { if let ev = CodingEventParser.parse(l) {
                    if ev.kind == "message" { s.with { $0.lastMsg = ev.detail } }
                    if !ev.detail.isEmpty { tasks.event(taskID, ev.kind, ev.detail) }
                } }
            }
            e.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData; guard !d.isEmpty else { return }
                s.with { $0.last = Date(); $0.errTail = String(($0.errTail + String(decoding: d, as: UTF8.self)).suffix(600)) }
            }
            let watchdog = DispatchSource.makeTimerSource(queue: .global())
            p.terminationHandler = { proc in
                watchdog.cancel()
                o.fileHandleForReading.readabilityHandler = nil; e.fileHandleForReading.readabilityHandler = nil
                // Ensure no orphaned children survive the leader.
                Darwin.kill(-proc.processIdentifier, SIGTERM)
                let v = s.with { $0 }
                self.tasks.event(taskID, "process", "pid \(proc.processIdentifier) exited \(proc.terminationStatus)")
                cont.resume(returning: StreamResult(code: proc.terminationStatus, pid: proc.processIdentifier, timeout: v.timeout,
                                                    lastMessage: Redactor.redact(v.lastMsg), stderrTail: v.errTail))
            }
            do { try p.run() } catch {
                cont.resume(returning: StreamResult(code: -1, pid: 0, timeout: nil, lastMessage: "", stderrTail: error.localizedDescription)); return
            }
            // Own process group so cancellation reaches grandchildren (shells, test runners).
            setpgid(p.processIdentifier, p.processIdentifier)
            handle.attach(p.processIdentifier)
            tasks.event(taskID, "process", "pid \(p.processIdentifier) started")
            DispatchQueue.global().async {
                try? i.fileHandleForWriting.write(contentsOf: Data(stdin.utf8)); try? i.fileHandleForWriting.close()
            }
            let started = Date()
            watchdog.schedule(deadline: .now() + 2, repeating: 2)
            watchdog.setEventHandler { [overallBudget, inactivityBudget] in
                let idle = s.with { Date().timeIntervalSince($0.last) }
                if handle.isCancelled || self.tasks.get(taskID)?.state == .cancelled { handle.cancel(); return }
                if Date().timeIntervalSince(started) > overallBudget { s.with { $0.timeout = "overall budget \(Int(overallBudget)) s exceeded" }; handle.kill() }
                else if idle > inactivityBudget { s.with { $0.timeout = "no progress for \(Int(inactivityBudget)) s" }; handle.kill() }
            }
            watchdog.resume()
        }
    }

    final class StreamState: @unchecked Sendable {
        struct V { var last = Date(); var lastMsg = ""; var errTail = ""; var timeout: String?; var buf = Data() }
        private let lock = NSLock(); private var v = V()
        @discardableResult func with<T>(_ f: (inout V) -> T) -> T { lock.lock(); defer { lock.unlock() }; return f(&v) }
        func feed(_ d: Data) -> [String] {
            with { v in
                v.last = Date(); v.buf.append(d)
                var lines: [String] = []
                while let nl = v.buf.firstIndex(of: 0x0A) {
                    lines.append(String(decoding: v.buf[v.buf.startIndex..<nl], as: UTF8.self)); v.buf.removeSubrange(v.buf.startIndex...nl)
                }
                if v.buf.count > 256_000 { v.buf.removeAll() }
                return lines
            }
        }
    }

    /// FILE blocks with relative subpaths, confined to the workspace.
    static func writeFiles(_ s: String, into dir: URL) throws -> [String] {
        var files: [String] = []; var name: String?; var buf: [Substring] = []
        let root = dir.standardizedFileURL.path
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("FILE:") { name = line.dropFirst(5).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`")); buf = []; continue }
            if line.hasPrefix("END FILE"), let n = name {
                name = nil
                let url = dir.appendingPathComponent(n).standardizedFileURL
                guard url.path.hasPrefix(root + "/"), !n.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { continue }
                try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                var body = buf
                if body.first?.hasPrefix("```") == true { body.removeFirst() }
                if body.last?.hasPrefix("```") == true { body.removeLast() }
                try body.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
                files.append(n); continue
            }
            if name != nil { buf.append(line) }
        }
        return files
    }
}
