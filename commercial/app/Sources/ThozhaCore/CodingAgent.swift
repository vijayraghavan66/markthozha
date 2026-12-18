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

    /// Re-checks an approved workspace before every run/resume: still a real directory (no symlink
    /// swap), and either under Thozha's projects root or still passing `validateExisting`.
    /// (device, inode) of the approved directory; a replaced folder at the same path won't match.
    public static func identity(_ url: URL) -> String? {
        var st = stat(); guard lstat(url.path, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR else { return nil }
        return "\(st.st_dev):\(st.st_ino)"
    }

    public static func revalidate(_ url: URL, projectsRoot: URL?) throws -> URL {
        var st = stat()
        guard lstat(url.path, &st) == 0 else { throw Refusal.notApproved("The project folder no longer exists.") }
        let real = url.resolvingSymlinksInPath()
        if let root = projectsRoot?.resolvingSymlinksInPath().path, real.path.hasPrefix(root + "/") {
            guard (st.st_mode & S_IFMT) == S_IFDIR else { throw Refusal.notApproved("The project folder was replaced by a link.") }
            return real
        }
        return try validateExisting(real)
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
/// Generated code executes ONLY inside `CodingSandbox` on a staged copy; if the sandbox
/// cannot be proven sealed, runtime checks are reported unavailable (never run on host).
public enum CodingVerifier {
    /// Evidence ladder, weakest to strongest. Only `.testsPassed` / `.staticSite` justify `done`.
    public enum Level: Int, Codable, Sendable, Comparable {
        case nothing, sourceGenerated, staticChecksPassed, staticSite, testsPassed
        public static func < (a: Level, b: Level) -> Bool { a.rawValue < b.rawValue }
        public var label: String {
            switch self {
            case .nothing: "no deliverable"
            case .sourceGenerated: "source generated (not executed)"
            case .staticChecksPassed: "static checks passed; no tests executed"
            case .staticSite: "static site validated"
            case .testsPassed: "tests executed and passed"
            }
        }
    }

    public struct Report: Sendable, Equatable {
        public var passed: Bool
        public var evidence: [String]
        public var level: Level = .nothing
        public var testsRun: Int = 0
        public var runtimeAvailable: Bool = true
        /// Tail of failing compiler/test output, used to drive repair rounds.
        public var failure: String? = nil
        public var cancelled: Bool = false
        public init(passed: Bool, evidence: [String], level: Level = .nothing, testsRun: Int = 0,
                    runtimeAvailable: Bool = true, failure: String? = nil, cancelled: Bool = false) {
            self.passed = passed; self.evidence = evidence; self.level = level; self.testsRun = testsRun
            self.runtimeAvailable = runtimeAvailable; self.failure = failure; self.cancelled = cancelled
        }
    }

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

    /// Parses unittest's "Ran N tests".
    public static func testsRan(_ s: String) -> Int {
        guard let r = s.range(of: #"Ran (\d+) tests?"#, options: .regularExpression) else { return 0 }
        return Int(s[r].split(separator: " ")[1]) ?? 0
    }

    public static func hasTests(_ files: [String]) -> Bool {
        files.contains { f in
            let n = (f as NSString).lastPathComponent
            return f.hasSuffix(".py") && (n.hasPrefix("test_") || n.hasSuffix("_test.py") || f.hasPrefix("tests/"))
        }
    }

    final class StatusBox: @unchecked Sendable {
        private let l = NSLock(); private var v: CodingSandbox.Unavailable?? = nil
        func get() -> CodingSandbox.Unavailable?? { l.lock(); defer { l.unlock() }; return v }
        func set(_ x: CodingSandbox.Unavailable?) { l.lock(); v = .some(x); l.unlock() }
    }
    static let sandboxStatus = StatusBox()

    /// Self-probe once per process; a failed probe disables runtime verification (never host fallback).
    static func sandboxProblem(_ scratch: URL) async -> CodingSandbox.Unavailable? {
        if let c = sandboxStatus.get() { return c }
        let p = await CodingSandbox.selfCheck(scratchRoot: scratch)
        sandboxStatus.set(p)
        return p
    }

    public static func verify(_ ws: URL, before: [String: Date], operation: CodingOperation,
                              handle: CodingProcess? = nil, scratch: URL? = nil) async -> Report {
        let now = files(in: ws)
        var rep = Report(passed: true, evidence: [])
        let changed = now.filter { p in
            let d = (try? FileManager.default.attributesOfItem(atPath: ws.appendingPathComponent(p).path)[.modificationDate] as? Date) ?? nil
            return before[p] == nil || (d != nil && d! > before[p]!)
        }
        rep.evidence.append("\(now.count) files; \(changed.count) created or modified")
        if operation.writes && changed.isEmpty { rep.passed = false; rep.evidence.append("no file was created or changed"); return rep }
        rep.level = now.isEmpty ? .nothing : .sourceGenerated

        let html = now.first { $0 == "index.html" || $0.hasSuffix("/index.html") }
        if let html, let s = try? String(contentsOf: ws.appendingPathComponent(html), encoding: .utf8) {
            let l = s.lowercased()
            if l.contains("<html") || l.contains("<!doctype") {
                // Every local href/src referenced by the entry page must exist.
                let refs = matches(s, ##"(?:href|src)\s*=\s*"([^"#?:]+)""##).filter { !$0.hasPrefix("//") }
                let base = (html as NSString).deletingLastPathComponent
                let missing = refs.filter { r in !now.contains(((base as NSString).appendingPathComponent(r) as NSString).standardizingPath) }
                if missing.isEmpty { rep.evidence.append("HTML entry \(html) valid; \(refs.count) local references resolve"); rep.level = max(rep.level, .staticSite) }
                else { rep.passed = false; rep.failure = "index.html references missing files: \(missing.prefix(5).joined(separator: ", "))"; rep.evidence.append(rep.failure!) }
            } else { rep.passed = false; rep.failure = "\(html) is not an HTML document"; rep.evidence.append(rep.failure!) }
        }

        let py = now.filter { $0.hasSuffix(".py") }
        guard !py.isEmpty else {
            if html == nil && operation.writes { rep.passed = false; rep.evidence.append("no verifiable entry point (no Python or index.html)") }
            return rep
        }
        let scratchRoot = scratch ?? FileManager.default.temporaryDirectory.appendingPathComponent("thozha-verify")
        try? FileManager.default.createDirectory(at: scratchRoot, withIntermediateDirectories: true)
        if let problem = await sandboxProblem(scratchRoot) {
            rep.runtimeAvailable = false; rep.passed = false
            rep.evidence.append("runtime verification unavailable: \(problem); generated code was NOT executed")
            return rep
        }
        guard let python = CodingSandbox.python(), let stage = try? CodingSandbox.stage(ws, under: scratchRoot) else {
            rep.runtimeAvailable = false; rep.passed = false; rep.evidence.append("runtime verification unavailable: staging failed"); return rep }
        defer { try? FileManager.default.removeItem(at: stage) }

        let c = await CodingSandbox.run([python, "-I", "-B", "-c",
            "import ast,sys\nbad=[]\nfor f in sys.argv[1:]:\n  try: ast.parse(open(f,encoding='utf-8').read(),f)\n  except SyntaxError as e: bad.append(f'{f}:{e.lineno}: {e.msg}')\nprint('\\n'.join(bad)); sys.exit(1 if bad else 0)"]
            + py.prefix(400), stage: stage, timeout: 60, handle: handle)
        if c.cancelled { rep.cancelled = true; rep.passed = false; rep.evidence.append("verification cancelled"); return rep }
        if c.code == 0 { rep.evidence.append("sandboxed syntax check: \(py.count) Python files OK"); rep.level = max(rep.level, .staticChecksPassed) }
        else { rep.passed = false; rep.failure = "syntax errors:\n\(c.output.suffix(800))"; rep.evidence.append("syntax check failed: \(c.output.suffix(200))"); return rep }

        if hasTests(now) {
            let t = await CodingSandbox.run([python, "-I", "-B", "-m", "unittest", "discover", "-v"], stage: stage, timeout: 120, handle: handle)
            if t.cancelled { rep.cancelled = true; rep.passed = false; rep.evidence.append("verification cancelled"); return rep }
            let n = testsRan(t.output); rep.testsRun = n
            if t.timedOut { rep.passed = false; rep.failure = "tests timed out after 120 s"; rep.evidence.append(rep.failure!) }
            else if t.code == 0 && n > 0 { rep.evidence.append("sandboxed unittest (no network, no home access): \(n) tests passed"); rep.level = .testsPassed }
            else if n == 0 { rep.passed = false; rep.failure = "test files exist but 0 tests ran:\n\(t.output.suffix(600))"; rep.evidence.append("0 tests executed — not functional verification") }
            else { rep.passed = false; rep.failure = "tests failed:\n\(t.output.suffix(1500))"; rep.evidence.append("sandboxed unittest: \(n) ran, failures: \(t.output.suffix(240))") }
        } else if operation.writes {
            // Source compiles but nothing exercised it: honest, not "done".
            if rep.level < .staticSite { rep.passed = false; rep.evidence.append("no tests present; behaviour not executed") }
        }
        return rep
    }

    static func matches(_ s: String, _ pattern: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        return re.matches(in: s, range: NSRange(s.startIndex..., in: s)).compactMap { Range($0.range(at: 1), in: s).map { String(s[$0]) } }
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

/// Live handle on every executable process a coding task owns (CLI, verifier runs).
/// Cancellation reaches all of them; exited pids are detached so a recycled pid is never signalled.
public final class CodingProcess: @unchecked Sendable {
    private let lock = NSLock()
    private var pids: Set<pid_t> = []
    private var cancelled = false
    private var everAttached = false
    public init() {}
    func attach(_ p: pid_t) {
        lock.lock(); pids.insert(p); everAttached = true; let c = cancelled; lock.unlock()
        if c { Self.terminateTree(p) }
    }
    func detach(_ p: pid_t) { lock.lock(); pids.remove(p); lock.unlock() }
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    public var processID: pid_t { lock.lock(); defer { lock.unlock() }; return pids.first ?? 0 }
    public var livePIDs: [pid_t] { lock.lock(); defer { lock.unlock() }; return Array(pids) }
    /// True once nothing this task started is still running.
    public var isStopped: Bool { livePIDs.allSatisfy { !Self.isAlive($0) } }
    public func cancel() { lock.lock(); cancelled = true; let ps = pids; lock.unlock(); ps.forEach(Self.terminateTree) }
    /// Budget enforcement (not user cancellation).
    func kill() { livePIDs.forEach(Self.terminateTree) }

    /// Kernel start time of a pid; (pid, start) is a stable identity that a recycled pid cannot match.
    public static func startTime(_ pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let n = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        guard n == Int32(MemoryLayout<proc_bsdinfo>.size) else { return nil }
        return info.pbi_start_tvsec &* 1_000_000 &+ info.pbi_start_tvusec
    }

    static func terminateTree(_ p: pid_t) {
        guard p > 0, let leaderStart = startTime(p) else { return }
        // Capture identities now; the delayed SIGKILL only hits processes whose identity is unchanged.
        let ids: [(pid_t, UInt64)] = (descendants(of: p) + [p]).compactMap { q in startTime(q).map { (q, $0) } }
        Darwin.kill(-p, SIGTERM); ids.forEach { Darwin.kill($0.0, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if startTime(p) == leaderStart { Darwin.kill(-p, SIGKILL) }
            let late = (startTime(p) == leaderStart ? descendants(of: p) : []).compactMap { q in startTime(q).map { (q, $0) } }
            for (q, st) in ids + late where startTime(q) == st { Darwin.kill(q, SIGKILL) }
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
    /// Bounded autonomous repair rounds after a failed independent verification.
    public var repairBudget = 2
    /// Thozha-owned disposable root; workspaces under it are pre-approved.
    public var projectsRoot: URL?
    public var scratchRoot: URL?

    public init(tasks: TaskStore, backend: Backend) { self.tasks = tasks; self.backend = backend }

    public var providerName: String {
        switch backend { case .cli(let t): t == .codex ? "Codex CLI" : "Claude Code CLI"; case .api(let p): p.name }
    }

    public struct Checkpoint: Codable, Equatable {
        public var operation: String; public var workspace: String; public var objective: String; public var provider: String
        public var level: Int? = nil
        public var completedRounds: Int? = nil
        public var workspaceIdentity: String? = nil
    }

    /// Creates the task record (queued). Run separately so the caller can register cancellation first.
    public func submit(_ r: CodingRequest) -> TaskRecord {
        var cp = Checkpoint(operation: r.operation.rawValue, workspace: r.workspace.path, objective: r.objective, provider: providerName)
        cp.workspaceIdentity = WorkspacePolicy.identity(r.workspace.resolvingSymlinksInPath())
        let encodedCheckpoint = (try? JSONEncoder().encode(cp)).map { String(decoding: $0, as: UTF8.self) }
        let t = tasks.create(objective: r.objective, role: "coding", conversation: r.conversation, parent: r.resumeOf,
                             resumable: false, checkpoint: encodedCheckpoint)
        tasks.event(t.id, "workspace", "\(r.operation.rawValue) in \(r.workspace.path) via \(providerName)")
        if let prior = r.resumeOf { tasks.event(t.id, "resume", "continues \(prior)") }
        return t
    }

    static func prompt(_ r: CodingRequest, resumeNote: String?) -> String {
        let rules = """
        You are Thozha's coding agent working ONLY inside the current directory (an approved project workspace).
        Rules: do not read or write outside it; do not access credentials; do not deploy, publish, push or install global packages; \
        no network. Prefer the standard library. Keep the project runnable with a short README.md.
        For Python, add unittest-compatible tests (test_*.py) that exercise the requested behaviour and run them. \
        For websites, index.html must reference only files that exist. Finish with a 3-line summary of what changed and how it was verified.
        """
        let op: String
        switch r.operation {
        case .build: op = "Create a new project here that fulfils the objective."
        case .improve: op = "Improve the existing project here as requested. Read it first; keep unrelated code unchanged."
        case .fix: op = "Find and fix the bug described. Reproduce it first if possible, then verify the fix."
        case .feature: op = "Implement the requested feature in the existing project, following its conventions."
        case .inspect: op = "Inspect and explain this project. Do NOT modify any file."
        }
        return "\(rules)\n\n\(op)\n\(resumeNote.map { "This continues earlier work. Inspect the existing files first, keep everything that already works and finish only what remains. \($0)\n" } ?? "")Objective: \(r.objective)"
    }

    static func repairPrompt(_ r: CodingRequest, failure: String, round: Int) -> String {
        """
        You are Thozha's coding agent working ONLY inside the current directory. No network, no credentials, no global installs.
        Thozha independently verified this project in an isolated sandbox and it FAILED (repair round \(round)).
        Original objective: \(r.objective)
        Verifier output:
        \(failure.suffix(2000))
        Diagnose the root cause from this output, make the smallest scoped correction (fix the code, not the tests, unless the test itself is wrong), \
        and rerun the tests. Do not rewrite working files. Finish with a short summary of the cause and the fix.
        """
    }

    /// Directories that agent-run commands must never read, even if a profile is widened.
    static var deniedCredentialRoots: [String] {
        [AppPaths.default().root.resolvingSymlinksInPath().path]
    }
    static var deniedCredentialFiles: [String] {
        [AppPaths.default().root.resolvingSymlinksInPath().appendingPathComponent(DevelopmentSecretStore.fileName).path]
    }

    static func tomlString(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }

    static func codexFilesystemProfile(workspace: URL, writes: Bool,
                                       deniedRoots: [String] = deniedCredentialRoots,
                                       deniedFiles: [String] = deniedCredentialFiles) -> String {
        let ws = workspace.resolvingSymlinksInPath().path
        var entries = ["\":minimal\"=\"read\"", "\(tomlString(ws))=\(writes ? "\"write\"" : "\"read\"")"]
        for d in deniedRoots where !ws.hasPrefix(d + "/") { entries.append("\(tomlString(d))=\"none\"") }
        for f in deniedFiles { entries.append("\(tomlString(f))=\"none\"") }
        return "permissions.thozha_agent.filesystem={" + entries.joined(separator: ",") + "}"
    }

    /// Codex enforces a deny-profile in its OS sandbox. Claude Code's tool allowlist
    /// is not a filesystem/network boundary, so its CLI stays disabled until the app
    /// can provide equivalent enforced isolation. This check intentionally does not
    /// depend on whether a particular credential file currently exists.
    public static let claudeCLIIsolationMessage = "Claude Code CLI is disabled because this integration cannot enforce workspace-only filesystem access and network isolation. Use Codex CLI or an API coding provider."

    static func credentialIsolationBlock(_ tool: CLITool, credentialFiles: [String] = deniedCredentialFiles) -> String? {
        guard tool == .claude else { return nil }
        return claudeCLIIsolationMessage
    }

    static func args(_ tool: CLITool, operation: CodingOperation, workspace: URL) -> [String] {
        switch tool {
        case .codex:
            // Named permissions profile (Codex ≥0.17x): commands Codex runs may read only the
            // minimal system roots plus the workspace, never $HOME (credential file, ~/.ssh, CLI
            // auth), and have no network. The credential directory is also denied explicitly.
            return ["exec", "--json", "--skip-git-repo-check", "--color", "never",
                    "-c", "approval_policy=\"never\"",
                    "-c", "default_permissions=\"thozha_agent\"",
                    "-c", codexFilesystemProfile(workspace: workspace, writes: operation.writes),
                    "-c", "permissions.thozha_agent.network.enabled=false",
                    "-C", workspace.path, "-"]
        case .claude:
            return ["-p", "--output-format", "stream-json", "--verbose",
                    "--permission-mode", operation.writes ? "acceptEdits" : "plan",
                    "--allowedTools", operation.writes ? "Read,Write,Edit,MultiEdit,Glob,Grep,Bash(python3:*),Bash(ls:*)" : "Read,Glob,Grep"]
        }
    }

    private func finish(_ id: String, _ state: TaskRecord.State, _ result: String, _ ws: URL) -> TaskRecord? {
        let files = CodingVerifier.files(in: ws)
        tasks.update(id) { $0.artifacts = files.prefix(200).map { ws.appendingPathComponent($0).path } }
        tasks.setState(id, state, result: result)
        return tasks.get(id)
    }

    private func cancelled(_ id: String, _ h: CodingProcess) -> Bool { h.isCancelled || tasks.get(id)?.state == .cancelled }

    /// Runs the task to a terminal state. Returns the final record.
    @discardableResult
    public func run(_ id: String, _ r: CodingRequest, handle: CodingProcess) async -> TaskRecord? {
        let started = Date()
        guard !cancelled(id, handle) else { return finish(id, .cancelled, "Cancelled before start; nothing ran.", r.workspace) }
        // Persist an exclusive claim before any provider or workspace action.
        // A second run of the same task, a terminal task, or a failed save must
        // never launch the agent again.
        guard tasks.claimCodingStart(id) != nil else { return tasks.get(id) }
        guard !cancelled(id, handle) else { return finish(id, .cancelled, "Cancelled before start; nothing ran.", r.workspace) }
        // Revalidate the approved workspace on every execution and resume.
        let ws: URL
        do { ws = try WorkspacePolicy.revalidate(r.workspace, projectsRoot: projectsRoot) }
        catch { tasks.setState(id, .failed, result: "Workspace no longer approved: \(error)"); return tasks.get(id) }
        // Identity binding: the folder approved at submit time must be the same inode now.
        if let want = tasks.get(id)?.checkpoint.flatMap({ try? JSONDecoder().decode(Checkpoint.self, from: Data($0.utf8)) })?.workspaceIdentity,
           WorkspacePolicy.identity(ws) != want {
            tasks.setState(id, .failed, result: "The approved project folder was replaced since it was approved; not running. Select it again.")
            return tasks.get(id)
        }
        // Git projects: each writing task gets its own worktree, so parallel coding agents never
        // touch the user's checkout or each other. Others fall back to a serialized direct mode.
        var lease: CodingWorktree.Lease?
        if r.operation.writes, useWorktrees, let root = worktreesRoot, let repo = CodingWorktree.repository(ws) {
            lease = CodingWorktree.create(repo: repo, task: id, under: root)
            if let l = lease { tasks.event(id, "isolation", "git worktree on branch \(l.branch) from \(l.base.prefix(8))") }
        }
        if r.operation.writes, lease == nil, let owner = WorkspaceLocks.shared.acquire(ws, task: id) {
            tasks.setState(id, .failed, result: "Another coding task (\(owner)) is modifying \(ws.lastPathComponent); not started to avoid conflicting writes.")
            return tasks.get(id)
        }
        defer { if r.operation.writes, lease == nil { WorkspaceLocks.shared.release(ws, task: id) } }
        if let l = lease {
            let final = await runIsolated(id, r, lease: l, handle: handle, started: started)
            return final
        }
        return await runIn(id, r, ws: ws, handle: handle, started: started)
    }

    /// Git worktree root used for isolated coding tasks (nil disables isolation).
    public var worktreesRoot: URL?
    public var useWorktrees = true

    private func runIsolated(_ id: String, _ r: CodingRequest, lease l: CodingWorktree.Lease, handle: CodingProcess, started: Date) async -> TaskRecord? {
        let wt = URL(fileURLWithPath: l.path)
        let rec = await runIn(id, r, ws: wt, handle: handle, started: started)
        let commit = CodingWorktree.commit(l, message: "Thozha agent \(id): \(r.objective)")
        let state = tasks.get(id)?.state
        var note: String
        var keepBranch = commit != nil
        if state == .done, let c = commit {
            // Integrate one task at a time into the user's checkout.
            let repoURL = URL(fileURLWithPath: l.repo)
            while WorkspaceLocks.shared.acquire(repoURL, task: id) != nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            let result = CodingWorktree.integrate(l, commit: c)
            WorkspaceLocks.shared.release(repoURL, task: id)
            switch result {
            case .fastForwarded(let c): note = "Integrated into your checkout (fast-forward to \(c.prefix(8)))."; keepBranch = false
            case .noChanges: note = "No file changes to integrate."
            case .keptOnBranch(let why): note = "Kept on branch \(l.branch): \(why)."
            }
        } else if let c = commit {
            note = "Not integrated because the task ended \(state?.rawValue ?? "unknown"); the work is preserved on branch \(l.branch) (\(c.prefix(8)))."
        } else {
            note = "No file changes were made."
        }
        CodingWorktree.remove(l, keepBranch: keepBranch)
        tasks.event(id, "integration", note)
        let repoFiles = CodingVerifier.files(in: URL(fileURLWithPath: l.repo))
        tasks.update(id) { t in
            t.result = (t.result ?? "") + " " + note
            t.artifacts = repoFiles.prefix(200).map { URL(fileURLWithPath: l.repo).appendingPathComponent($0).path }
        }
        _ = rec
        return tasks.get(id)
    }

    private func runIn(_ id: String, _ r: CodingRequest, ws: URL, handle: CodingProcess, started: Date) async -> TaskRecord? {
        var req = r; req.workspace = ws
        let before = CodingVerifier.snapshot(ws)
        let resumeNote = r.resumeOf.flatMap { tasks.get($0) }.map { prior in
            "Previous status (\(prior.state.rawValue)): \((prior.result ?? "").prefix(400)). Existing files: \(CodingVerifier.files(in: ws).prefix(40).joined(separator: ", "))" }

        var summary = ""
        var rep = CodingVerifier.Report(passed: false, evidence: [])
        var round = 0
        var prompt = Self.prompt(req, resumeNote: resumeNote)
        var operation = req.operation
        while true {
            if let stop = await execute(id, req, operation: operation, prompt: prompt, handle: handle, summary: &summary) { return stop }
            if cancelled(id, handle) { return finish(id, .cancelled, "Cancelled after the agent step; partial files kept.", ws) }
            tasks.setState(id, .verifying)
            rep = await CodingVerifier.verify(ws, before: before, operation: req.operation, handle: handle, scratch: scratchRoot)
            for e in rep.evidence { tasks.event(id, "verify", e) }
            if rep.cancelled || cancelled(id, handle) {
                return finish(id, .cancelled, "Cancelled during verification; verifier processes stopped. Partial files kept.", ws) }
            guard !rep.passed, let failure = rep.failure, rep.runtimeAvailable, req.operation.writes, round < repairBudget,
                  Date().timeIntervalSince(started) < overallBudget * 0.8 else { break }
            // DIAGNOSE → REPLAN → ACT → VERIFY, with the real verifier output.
            round += 1
            tasks.setState(id, .running)
            tasks.event(id, "repair", "round \(round)/\(repairBudget): \(failure.prefix(160))")
            prompt = Self.repairPrompt(req, failure: failure, round: round)
            operation = .fix
        }
        tasks.update(id) { t in
            if var cp = t.checkpoint.flatMap({ try? JSONDecoder().decode(Checkpoint.self, from: Data($0.utf8)) }) {
                cp.level = rep.level.rawValue; cp.completedRounds = round + 1
                t.checkpoint = (try? JSONEncoder().encode(cp)).map { String(decoding: $0, as: UTF8.self) }
            }
            t.resumable = !rep.passed
        }
        let secs = Int(Date().timeIntervalSince(started))
        let text = "\(req.operation == .inspect ? "Inspection" : "Work") finished in \(secs) s in \(ws.lastPathComponent)\(round > 0 ? " after \(round) repair round(s)" : ""). Verification: \(rep.level.label). Checks: \(rep.evidence.joined(separator: "; ")). \(summary.isEmpty ? "" : "Agent summary: \(summary.prefix(400))")"
        let state: TaskRecord.State
        if req.operation == .inspect { state = rep.evidence.contains { $0.contains(" 0 created") } ? .done : .unverified }
        else { state = rep.passed && rep.level >= .staticSite ? .done : .unverified }
        return finish(id, state, text, ws)
    }

    /// One agent step (CLI turn or bounded API tool loop). Returns a terminal record to stop early.
    private func execute(_ id: String, _ r: CodingRequest, operation: CodingOperation, prompt: String,
                         handle: CodingProcess, summary: inout String) async -> TaskRecord? {
        switch backend {
        case .cli(let tool):
            guard let path = CLIRunner.locate(tool) else {
                tasks.setState(id, .failed, result: "\(providerName) is not installed. \(tool.installHint)"); return tasks.get(id) }
            if let block = Self.credentialIsolationBlock(tool) {
                tasks.setState(id, .failed, result: block); return tasks.get(id) }
            let out = await stream(path: path, args: Self.args(tool, operation: operation, workspace: r.workspace),
                                   stdin: prompt, cwd: r.workspace, taskID: id, handle: handle)
            if !out.lastMessage.isEmpty { summary = out.lastMessage }
            if cancelled(id, handle) {
                let stopped = handle.isStopped
                return finish(id, .cancelled, "Cancelled; \(providerName) process tree \(stopped ? "stopped" : "termination pending"). Partial files kept: \(CodingVerifier.files(in: r.workspace).count)", r.workspace)
            }
            if let why = out.timeout {
                tasks.update(id) { $0.resumable = true }
                return finish(id, .interrupted, "Stopped: \(why). Partial work kept in \(r.workspace.lastPathComponent); say continue to resume.", r.workspace)
            }
            if out.code != 0 {
                tasks.update(id) { $0.resumable = true }
                let diag = Diagnostics.classify(out.stderrTail)
                return finish(id, .failed, "\(providerName) exited \(out.code) (\(diag.rawValue)): \(Redactor.redact(String(out.stderrTail.suffix(300))))", r.workspace)
            }
            return nil
        case .api(let provider):
            do {
                summary = try await APICodingLoop(provider: provider, workspace: r.workspace, writes: operation.writes,
                                                  tasks: tasks, taskID: id, handle: handle, scratch: scratchRoot).run(prompt: prompt)
            } catch {
                if cancelled(id, handle) { return finish(id, .cancelled, "Cancelled during API coding loop; partial files kept.", r.workspace) }
                return finish(id, .failed, "\(Diagnostics.classify("\(error)").rawValue): \(Redactor.redact("\(error)"))", r.workspace)
            }
            return nil
        }
    }

    struct StreamResult { var code: Int32; var pid: pid_t; var timeout: String?; var lastMessage: String; var stderrTail: String }

    /// Spawns the CLI in its own process group, parses JSONL progress, enforces budgets.
    func stream(path: String, args: [String], stdin: String, cwd: URL, taskID: String, handle: CodingProcess) async -> StreamResult {
        await withCheckedContinuation { (cont: CheckedContinuation<StreamResult, Never>) in
            let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (CLIRunner.searchPaths + [env["PATH"] ?? ""]).joined(separator: ":")
            for k in env.keys where k.hasSuffix("_API_KEY") || k.hasSuffix("_TOKEN") || k.hasPrefix("AWS_") || k.hasSuffix("_SECRET") || k.contains("PASSWORD") { env[k] = nil }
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
                Darwin.kill(-proc.processIdentifier, SIGTERM)   // no orphaned group members
                handle.detach(proc.processIdentifier)
                let v = s.with { $0 }
                self.tasks.event(taskID, "process", "pid \(proc.processIdentifier) exited \(proc.terminationStatus)")
                cont.resume(returning: StreamResult(code: proc.terminationStatus, pid: proc.processIdentifier, timeout: v.timeout,
                                                    lastMessage: Redactor.redact(v.lastMsg), stderrTail: v.errTail))
            }
            if handle.isCancelled { cont.resume(returning: StreamResult(code: -1, pid: 0, timeout: nil, lastMessage: "", stderrTail: "cancelled")); return }
            do { try p.run() } catch {
                cont.resume(returning: StreamResult(code: -1, pid: 0, timeout: nil, lastMessage: "", stderrTail: error.localizedDescription)); return
            }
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

    /// FILE blocks with relative subpaths, confined to the workspace (symlink-safe).
    static func writeFiles(_ s: String, into dir: URL) throws -> [String] {
        var files: [String] = []; var name: String?; var buf: [Substring] = []
        for line in s.split(separator: "\n", omittingEmptySubsequences: false) {
            if line.hasPrefix("FILE:") { name = line.dropFirst(5).trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "`")); buf = []; continue }
            if line.hasPrefix("END FILE"), let n = name {
                name = nil
                var body = buf
                if body.first?.hasPrefix("```") == true { body.removeFirst() }
                if body.last?.hasPrefix("```") == true { body.removeLast() }
                if (try? SafeWorkspaceIO.write(body.joined(separator: "\n"), to: n, in: dir)) != nil { files.append(n) }
                continue
            }
            if name != nil { buf.append(line) }
        }
        return files
    }
}

/// Filesystem operations confined to an approved root without trusting lexical paths:
/// every existing component is lstat'ed (symlinks refused) and the final open uses O_NOFOLLOW.
public enum SafeWorkspaceIO {
    public enum Refused: Error, CustomStringConvertible {
        case badPath(String), symlink(String), outside(String), tooLarge
        public var description: String {
            switch self {
            case .badPath(let p): "invalid path \(p)"
            case .symlink(let p): "refused: \(p) is a symbolic link"
            case .outside(let p): "refused: \(p) is outside the approved workspace"
            case .tooLarge: "file too large"
            }
        }
    }

    static func components(_ rel: String) throws -> [String] {
        let parts = rel.split(separator: "/").map(String.init)
        guard !rel.hasPrefix("/"), !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." || $0.hasPrefix(".") || $0.contains("\0") }) else {
            throw Refused.badPath(rel) }
        return parts
    }

    static func isSymlink(_ path: String) -> Bool {
        var st = stat(); return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFLNK
    }

    /// Resolves (creating directories when asked) a path inside root, refusing any symlink hop.
    static func resolve(_ rel: String, in root: URL, createDirs: Bool) throws -> String {
        let base = root.resolvingSymlinksInPath().path
        guard !isSymlink(root.path) || root.resolvingSymlinksInPath().path == base else { throw Refused.symlink(root.path) }
        let parts = try components(rel)
        var cur = base
        for d in parts.dropLast() {
            cur += "/" + d
            if isSymlink(cur) { throw Refused.symlink(rel) }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: cur, isDirectory: &isDir) { guard isDir.boolValue else { throw Refused.badPath(rel) } }
            else if createDirs { guard mkdir(cur, 0o755) == 0 || errno == EEXIST else { throw Refused.badPath(rel) }; if isSymlink(cur) { throw Refused.symlink(rel) } }
            else { throw Refused.badPath(rel) }
        }
        let final = cur + "/" + parts.last!
        if isSymlink(final) { throw Refused.symlink(rel) }
        guard (URL(fileURLWithPath: final).deletingLastPathComponent().resolvingSymlinksInPath().path + "/").hasPrefix(base + "/") else { throw Refused.outside(rel) }
        return final
    }

    /// Descriptor-relative traversal: every hop is opened with O_NOFOLLOW|O_DIRECTORY relative to
    /// the previous hop's fd, so swapping a directory for a symlink after validation cannot
    /// redirect the write (no check-then-use window on paths).
    static func openParent(_ rel: String, in root: URL, createDirs: Bool) throws -> (fd: Int32, name: String) {
        let parts = try components(rel)
        var fd = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
        guard fd >= 0 else { throw Refused.symlink(root.path) }
        for d in parts.dropLast() {
            var next = openat(fd, d, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            if next < 0 && errno == ENOENT && createDirs {
                if mkdirat(fd, d, 0o755) != 0 && errno != EEXIST { close(fd); throw Refused.badPath(rel) }
                next = openat(fd, d, O_RDONLY | O_DIRECTORY | O_NOFOLLOW)
            }
            close(fd)
            guard next >= 0 else { throw (errno == ELOOP || errno == ENOTDIR) ? Refused.symlink(rel) : Refused.badPath(rel) }
            fd = next
        }
        return (fd, parts.last!)
    }

    public static func write(_ text: String, to rel: String, in root: URL) throws {
        let data = Data(text.utf8); guard data.count < 2_000_000 else { throw Refused.tooLarge }
        let (dir, name) = try openParent(rel, in: root, createDirs: true)
        defer { close(dir) }
        // No O_TRUNC until the opened inode is proven to be a private regular file (a hard link
        // to an outside file must not be truncated by the open itself).
        let fd = openat(dir, name, O_WRONLY | O_CREAT | O_NOFOLLOW, 0o644)
        guard fd >= 0 else { throw Refused.symlink(rel) }
        defer { close(fd) }
        var st = stat(); guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_nlink == 1 else { throw Refused.badPath(rel) }
        guard ftruncate(fd, 0) == 0 else { throw Refused.badPath(rel) }
        _ = data.withUnsafeBytes { Darwin.write(fd, $0.baseAddress, data.count) }
    }

    public static func read(_ rel: String, in root: URL, limit: Int = 60_000) throws -> String {
        let (dir, name) = try openParent(rel, in: root, createDirs: false)
        defer { close(dir) }
        let fd = openat(dir, name, O_RDONLY | O_NOFOLLOW); guard fd >= 0 else { throw Refused.badPath(rel) }
        let h = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        return String(decoding: (try? h.read(upToCount: limit)) ?? Data(), as: UTF8.self)
    }
}

/// API-backed coding: a bounded, workspace-scoped tool loop instead of one FILE-block reply.
/// Tools: list_files, read_file, write_file, run_checks (sandboxed verifier), finish.
struct APICodingLoop {
    let provider: ReasoningProvider
    let workspace: URL
    let writes: Bool
    let tasks: TaskStore
    let taskID: String
    let handle: CodingProcess
    let scratch: URL?
    var maxTurns = 14

    struct Cancelled: Error {}

    static let protocolText = """
    You operate through tools. Reply with EXACTLY ONE JSON object per turn and nothing else:
    {"tool":"list_files"}
    {"tool":"read_file","path":"relative/path"}
    {"tool":"write_file","path":"relative/path","content":"full file content"}
    {"tool":"run_checks"}   (Thozha runs syntax checks and unittest in an isolated sandbox and returns the output)
    {"tool":"finish","summary":"what changed and how it was verified"}
    Paths are relative to the project root. Read before editing existing files. Run checks before finishing when you wrote code.
    """

    func run(prompt: String) async throws -> String {
        var transcript: [String] = []
        let before = CodingVerifier.snapshot(workspace)
        for turn in 1...maxTurns {
            if handle.isCancelled { throw Cancelled() }
            let user = "Files: \(CodingVerifier.files(in: workspace).prefix(80).joined(separator: ", "))\n\n" +
                transcript.suffix(10).joined(separator: "\n\n") + "\n\nTurn \(turn)/\(maxTurns). Next tool call:"
            let rep = try await provider.complete(system: prompt + "\n\n" + Self.protocolText, user: ProviderBoundary.scrub(user), effort: "high")
            if handle.isCancelled { throw Cancelled() }
            guard let call = Self.parse(rep.text) else {
                transcript.append("ASSISTANT (invalid): \(rep.text.prefix(200))\nTOOL: reply with one JSON tool call only."); continue }
            let tool = call["tool"] as? String ?? ""
            let path = call["path"] as? String ?? ""
            var result: String
            switch tool {
            case "list_files": result = CodingVerifier.files(in: workspace).prefix(300).joined(separator: "\n")
            case "read_file": result = (try? SafeWorkspaceIO.read(path, in: workspace)) ?? "error: cannot read \(path)"
            case "write_file":
                if !writes { result = "error: this task is read-only" }
                else {
                    do { try SafeWorkspaceIO.write(call["content"] as? String ?? "", to: path, in: workspace); result = "wrote \(path)"; tasks.event(taskID, "files", "write \(path)") }
                    catch { result = "error: \(error)"; tasks.event(taskID, "refused", "\(error)") }
                }
            case "run_checks":
                tasks.event(taskID, "command", "sandboxed checks")
                let v = await CodingVerifier.verify(workspace, before: before, operation: writes ? .feature : .inspect, handle: handle, scratch: scratch)
                if v.cancelled { throw Cancelled() }
                result = (v.passed ? "PASSED: " : "FAILED: ") + v.evidence.joined(separator: "; ") + (v.failure.map { "\n\($0)" } ?? "")
            case "finish": return Redactor.redact(call["summary"] as? String ?? "")
            default: result = "error: unknown tool"
            }
            transcript.append("CALL: \(tool) \(path)\nRESULT: \(result.prefix(6000))")
        }
        return "Stopped after \(maxTurns) tool turns."
    }

    static func parse(_ s: String) -> [String: Any]? {
        guard let a = s.firstIndex(of: "{"), let b = s.lastIndex(of: "}"), a < b else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(s[a...b].utf8)) as? [String: Any]
    }
}

/// Classifies operational failures into categories the assistant can explain or recover from.
public enum Diagnostics {
    public enum Category: String, Sendable { case authentication, rateLimit = "rate_limit", unavailable, sandbox, malformed, permission, network, unknown }
    public static func classify(_ s: String) -> Category {
        let l = s.lowercased()
        if l.contains("401") || l.contains("unauthor") || l.contains("not logged in") || l.contains("login") || l.contains("api key") { return .authentication }
        if l.contains("429") || l.contains("rate limit") || l.contains("quota") || l.contains("usage limit") { return .rateLimit }
        if l.contains("sandbox") || l.contains("operation not permitted") { return .sandbox }
        if l.contains("permission denied") { return .permission }
        if l.contains("timed out") || l.contains("network") || l.contains("connection") || l.contains("503") || l.contains("502") { return .network }
        if l.contains("json") || l.contains("parse") || l.contains("malformed") { return .malformed }
        if l.contains("not found") || l.contains("not installed") || l.contains("no such file") { return .unavailable }
        return .unknown
    }
}
