import Foundation

/// Isolated coding workspaces for projects that are Git repositories.
///
/// A writing coding task runs in its own `git worktree` on a private branch (`thozha/<task>`),
/// so several coding agents can work on one repository at the same time without touching the
/// user's checkout or each other. After independent verification the result is integrated only
/// when it is provably safe (fast-forward onto an unchanged, clean checkout); otherwise the work
/// stays on its branch and the conflict is reported — never force-merged.
///
/// Projects that are not Git repositories (or Macs without Git) keep the existing direct mode,
/// serialized by `WorkspaceLocks`.
public enum CodingWorktree {
    public struct Lease: Codable, Equatable, Sendable {
        public var repo: String       // user's checkout (top level)
        public var path: String       // isolated worktree directory
        public var branch: String     // thozha/<task>
        public var base: String       // commit the worktree started from
    }

    public enum Integration: Equatable, Sendable {
        case fastForwarded(commit: String)
        case noChanges
        case keptOnBranch(reason: String)
    }

    /// Runs git with a hard timeout. Never uses a shell; arguments are passed verbatim.
    @discardableResult
    static func git(_ args: [String], in dir: String, timeout: TimeInterval = 30) -> (code: Int32, out: String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", dir] + args
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"; env["GIT_OPTIONAL_LOCKS"] = "0"
        // Commits made by Thozha are attributed explicitly and never signed with the user's keys.
        env["GIT_AUTHOR_NAME"] = "Thozha Agent"; env["GIT_AUTHOR_EMAIL"] = "agent@thozha.local"
        env["GIT_COMMITTER_NAME"] = "Thozha Agent"; env["GIT_COMMITTER_EMAIL"] = "agent@thozha.local"
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        do { try p.run() } catch { return (-1, "\(error)") }
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { usleep(20_000) }
        if p.isRunning { p.terminate(); return (-2, "git timed out") }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// True when Git actually runs on this Mac (the /usr/bin shim fails without developer tools).
    public static var available: Bool {
        FileManager.default.isExecutableFile(atPath: "/usr/bin/git") && git(["--version"], in: "/", timeout: 10).code == 0
    }

    /// The repository top level when `ws` is the root of a Git checkout with at least one commit.
    public static func repository(_ ws: URL) -> String? {
        let top = git(["rev-parse", "--show-toplevel"], in: ws.path)
        guard top.code == 0, !top.out.isEmpty,
              URL(fileURLWithPath: top.out).resolvingSymlinksInPath().path == ws.resolvingSymlinksInPath().path,
              git(["rev-parse", "--verify", "HEAD"], in: ws.path).code == 0 else { return nil }
        return top.out
    }

    public static func branchName(_ task: String) -> String {
        "thozha/" + task.lowercased().filter { $0.isLetter || $0.isNumber || $0 == "-" }.prefix(40)
    }

    /// Creates an isolated worktree for `task` under `root`. Returns nil when isolation is unavailable.
    public static func create(repo: String, task: String, under root: URL) -> Lease? {
        guard available else { return nil }
        let head = git(["rev-parse", "HEAD"], in: repo)
        guard head.code == 0 else { return nil }
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent(task.filter { $0.isLetter || $0.isNumber || $0 == "-" }).path
        let branch = branchName(task)
        guard !FileManager.default.fileExists(atPath: path),
              git(["worktree", "add", "-b", branch, path, head.out], in: repo, timeout: 120).code == 0 else { return nil }
        return Lease(repo: repo, path: path, branch: branch, base: head.out)
    }

    /// Commits everything the agent changed inside its worktree. Returns the new commit, or nil when nothing changed.
    public static func commit(_ l: Lease, message: String) -> String? {
        guard git(["add", "-A"], in: l.path, timeout: 60).code == 0 else { return nil }
        if git(["diff", "--cached", "--quiet"], in: l.path).code == 0 { return nil }
        let msg = String(message.replacingOccurrences(of: "\n", with: " ").prefix(200))
        guard git(["-c", "commit.gpgsign=false", "commit", "-q", "--no-verify", "-m", msg], in: l.path, timeout: 60).code == 0 else { return nil }
        let c = git(["rev-parse", "HEAD"], in: l.path)
        return c.code == 0 ? c.out : nil
    }

    /// Integrates the agent's branch into the user's checkout only when it is safe:
    /// the checkout is clean, on a branch whose HEAD is still the worktree's base (or an ancestor
    /// of the agent commit), so a fast-forward cannot lose anything. Otherwise the branch is kept.
    public static func integrate(_ l: Lease, commit: String?) -> Integration {
        guard let commit else { return .noChanges }
        let status = git(["status", "--porcelain", "--untracked-files=normal"], in: l.repo)
        guard status.code == 0 else { return .keptOnBranch(reason: "the project's Git status could not be read") }
        guard status.out.isEmpty else {
            return .keptOnBranch(reason: "your checkout has uncommitted changes, so nothing was merged into it")
        }
        guard git(["symbolic-ref", "-q", "HEAD"], in: l.repo).code == 0 else {
            return .keptOnBranch(reason: "your checkout is not on a branch")
        }
        guard git(["merge-base", "--is-ancestor", "HEAD", commit], in: l.repo).code == 0 else {
            return .keptOnBranch(reason: "your branch moved on since the agent started; review and merge \(l.branch) yourself")
        }
        let m = git(["merge", "--ff-only", "-q", commit], in: l.repo, timeout: 120)
        guard m.code == 0 else { return .keptOnBranch(reason: "fast-forward was refused by Git") }
        return .fastForwarded(commit: commit)
    }

    /// Removes the worktree directory. The branch is deleted only when its work was integrated or empty.
    public static func remove(_ l: Lease, keepBranch: Bool) {
        git(["worktree", "remove", "--force", l.path], in: l.repo, timeout: 60)
        if !keepBranch { git(["branch", "-D", l.branch], in: l.repo) }
        git(["worktree", "prune"], in: l.repo)
    }
}
