import Foundation
import Darwin

/// Enforced isolation for executing generated code (tests, compile checks).
///
/// Behavioural model studied from Personal `core/codex_verifier.py` (candidate is copied into a
/// fresh bounded stage; execution happens there with networking disabled). Independently
/// implemented: macOS Seatbelt (`sandbox-exec`) deny-default profile, empty environment,
/// CPU/file/process ulimits, own process group, tracked by `CodingProcess` so cancellation
/// reaches it. The approved workspace itself is never writable by generated code during
/// verification, and nothing persists outside the stage (which is deleted afterwards).
///
/// If the sandbox is unavailable or fails its self-probe, runtime verification is reported
/// as unavailable — there is NO fallback to unsandboxed host execution.
public enum CodingSandbox {
    public static let sandboxExec = "/usr/bin/sandbox-exec"

    public struct Result: Sendable { public var code: Int32; public var output: String; public var timedOut: Bool; public var cancelled: Bool }

    public enum Unavailable: Error, CustomStringConvertible {
        case noSandbox, noPython, probeFailed(String)
        public var description: String {
            switch self {
            case .noSandbox: "Seatbelt sandbox is unavailable"
            case .noPython: "no Python interpreter found"
            case .probeFailed(let s): "sandbox self-check failed (\(s))"
            }
        }
    }

    /// Deny-default profile: read system locations, no reads of the user's home (except the
    /// stage), writes only into the stage, no network of any kind.
    static func profile() -> String {
        """
        (version 1)
        (deny default)
        (allow process-fork)
        (allow process-exec)
        (allow signal (target same-sandbox))
        (allow sysctl-read)
        (allow mach-lookup)
        (allow ipc-posix-shm-read-data)
        (allow file-read*)
        (deny file-read* (subpath (param "HOME")))
        (deny file-read* (subpath "/Volumes"))
        (allow file-read* file-write* (subpath (param "STAGE")))
        (allow file-write-data (literal "/dev/null"))
        (deny network*)
        """
    }

    nonisolated(unsafe) private static var cachedPython: String??
    private static let pyLock = NSLock()

    /// Resolves the real interpreter binary (the /usr/bin shim needs xcrun, which the sandbox denies).
    public static func python() -> String? {
        pyLock.lock(); defer { pyLock.unlock() }
        if let c = cachedPython { return c }
        var found: String?
        for cand in ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] where FileManager.default.isExecutableFile(atPath: cand) {
            let p = Process(); p.executableURL = URL(fileURLWithPath: cand)
            p.arguments = ["-I", "-c", "import sys;print(sys.executable)"]
            let o = Pipe(); p.standardOutput = o; p.standardError = Pipe()
            guard (try? p.run()) != nil else { continue }
            p.waitUntilExit()
            let s = String(decoding: o.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            if p.terminationStatus == 0, FileManager.default.isExecutableFile(atPath: s) { found = s; break }
        }
        cachedPython = .some(found)
        return found
    }

    static let stageIgnored: Set<String> = [".git", "node_modules", "__pycache__", ".venv", "venv", ".thozha-agent", ".DS_Store"]

    /// Copies regular files only (symlinks are never followed), with size caps.
    public static func stage(_ ws: URL, under root: URL) throws -> URL {
        let stage = root.appendingPathComponent("verify-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        let src = ws.resolvingSymlinksInPath().path
        // Relative-path enumeration avoids /var vs /private/var prefix mismatches.
        guard let e = FileManager.default.enumerator(atPath: src) else { return stage }
        var total = 0, count = 0
        while let rel = e.nextObject() as? String {
            let name = (rel as NSString).lastPathComponent
            var st = stat()
            guard lstat(src + "/" + rel, &st) == 0 else { continue }
            let kind = st.st_mode & S_IFMT
            if stageIgnored.contains(name) { if kind == S_IFDIR { e.skipDescendants() }; continue }
            guard kind == S_IFREG else { continue }          // symlinks, devices, fifos never staged
            let size = Int(st.st_size)
            guard size < 5_000_000 else { continue }
            total += size; count += 1
            guard total < 50_000_000, count < 3000 else { throw Unavailable.probeFailed("project too large to stage") }
            let dst = stage.appendingPathComponent(rel)
            try FileManager.default.createDirectory(at: dst.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(atPath: src + "/" + rel, toPath: dst.path)
        }
        return stage
    }

    /// Runs `argv` inside the sandbox with cwd = stage. Registers the pid with `handle`.
    public static func run(_ argv: [String], stage: URL, timeout: TimeInterval, handle: CodingProcess?) async -> Result {
        // Seatbelt matches kernel paths: use realpath (Foundation maps /private/var back to /var).
        let st = realPath(stage.path)
        let home = realPath(FileManager.default.homeDirectoryForCurrentUser.path)
        // ulimits: CPU seconds, max file size (512-byte blocks), processes.
        let quoted = argv.map { "'" + $0.replacingOccurrences(of: "'", with: "'\\''") + "'" }.joined(separator: " ")
        let shell = "ulimit -t \(Int(timeout)) 2>/dev/null; ulimit -f 200000 2>/dev/null; exec /usr/bin/env -i PATH=/usr/bin:/bin HOME='\(st)' TMPDIR='\(st)' PYTHONDONTWRITEBYTECODE=1 \(quoted)"
        return await withCheckedContinuation { (cont: CheckedContinuation<Result, Never>) in
            let p = Process(); p.executableURL = URL(fileURLWithPath: sandboxExec)
            p.arguments = ["-p", profile(), "-D", "HOME=\(home)", "-D", "STAGE=\(st)", "/bin/sh", "-c", shell]
            p.environment = ["PATH": "/usr/bin:/bin"]
            p.currentDirectoryURL = URL(fileURLWithPath: st)
            let o = Pipe(); p.standardOutput = o; p.standardError = o; p.standardInput = FileHandle.nullDevice
            let buf = LockedData()
            o.fileHandleForReading.readabilityHandler = { h in let d = h.availableData; if !d.isEmpty { buf.append(d) } }
            let once = LockedFlag(); let timedOut = LockedFlag()
            p.terminationHandler = { proc in
                o.fileHandleForReading.readabilityHandler = nil
                buf.append(o.fileHandleForReading.readDataToEndOfFile())
                Darwin.kill(-proc.processIdentifier, SIGKILL)
                handle?.detach(proc.processIdentifier)
                guard once.set() else { return }
                cont.resume(returning: Result(code: proc.terminationStatus, output: Redactor.redact(String(buf.string.suffix(4000))),
                                              timedOut: timedOut.value, cancelled: handle?.isCancelled ?? false))
            }
            if handle?.isCancelled == true { cont.resume(returning: Result(code: -1, output: "", timedOut: false, cancelled: true)); return }
            do { try p.run() } catch {
                if once.set() { cont.resume(returning: Result(code: -1, output: "\(error)", timedOut: false, cancelled: false)) }; return
            }
            setpgid(p.processIdentifier, p.processIdentifier)
            handle?.attach(p.processIdentifier)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout + 2) {
                guard p.isRunning else { return }
                _ = timedOut.set(); CodingProcess.terminateTree(p.processIdentifier)
            }
        }
    }

    public static func realPath(_ p: String) -> String {
        guard let r = realpath(p, nil) else { return p }
        defer { free(r) }; return String(cString: r)
    }

    /// Proves the profile actually blocks network and writes outside the stage before trusting it.
    public static func selfCheck(scratchRoot: URL) async -> Unavailable? {
        guard FileManager.default.isExecutableFile(atPath: sandboxExec) else { return .noSandbox }
        guard let py = python() else { return .noPython }
        guard let stage = try? FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: scratchRoot, create: true) else { return .probeFailed("no scratch") }
        defer { try? FileManager.default.removeItem(at: stage) }
        let outside = scratchRoot.appendingPathComponent("probe-outside-\(UUID().uuidString.prefix(6))").path
        let code = """
        r=[]; import socket
        try:
            socket.create_connection(("1.1.1.1",80),timeout=2); r.append("NET")
        except Exception: pass
        try:
            open(\(String(reflecting: outside)),"w").write("x"); r.append("WRITE")
        except Exception: pass
        open("inside.txt","w").write("ok")
        print("LEAK:"+",".join(r) if r else "SEALED")
        """
        try? code.write(to: stage.appendingPathComponent("probe.py"), atomically: true, encoding: .utf8)
        let r = await run([py, "-I", "-B", "probe.py"], stage: stage, timeout: 15, handle: nil)
        if FileManager.default.fileExists(atPath: outside) { try? FileManager.default.removeItem(atPath: outside); return .probeFailed("write escaped") }
        guard r.output.contains("SEALED") else { return .probeFailed(String(r.output.suffix(200))) }
        return nil
    }
}

final class LockedData: @unchecked Sendable {
    private let l = NSLock(); private var d = Data()
    func append(_ x: Data) { l.lock(); d.append(x); if d.count > 1_000_000 { d = d.suffix(200_000) }; l.unlock() }
    var string: String { l.lock(); defer { l.unlock() }; return String(decoding: d, as: UTF8.self) }
}

final class LockedFlag: @unchecked Sendable {
    private let l = NSLock(); private var v = false
    /// Returns true only for the first caller.
    func set() -> Bool { l.lock(); defer { l.unlock() }; if v { return false }; v = true; return true }
    var value: Bool { l.lock(); defer { l.unlock() }; return v }
}

/// Serializes writers per workspace path (no two coding tasks modify one project at once).
public final class WorkspaceLocks: @unchecked Sendable {
    public static let shared = WorkspaceLocks()
    private let l = NSLock(); private var owners: [String: String] = [:]
    public func acquire(_ ws: URL, task: String) -> String? {
        let k = ws.resolvingSymlinksInPath().path
        l.lock(); defer { l.unlock() }
        if let o = owners[k], o != task { return o }
        owners[k] = task; return nil
    }
    public func release(_ ws: URL, task: String) {
        let k = ws.resolvingSymlinksInPath().path
        l.lock(); if owners[k] == task { owners[k] = nil }; l.unlock()
    }
    public func owner(_ ws: URL) -> String? { l.lock(); defer { l.unlock() }; return owners[ws.resolvingSymlinksInPath().path] }
}

/// Exclusive ownership of the user's keyboard/mouse among Thozha's own executors, so two
/// desktop objectives never interleave synthetic input. Executors may fail fast with `acquire`
/// or explicitly queue with `waitAndAcquire`; queued work remains cancellable and bounded.
public final class DesktopInputLock: @unchecked Sendable {
    public static let shared = DesktopInputLock()
    public static let busyMessage = "I couldn't start this request because another Thozha task is still using the interface. This request made no changes; try again when that task finishes."
    private let l = NSLock(); private var owner: (task: String, since: Date, beat: Date)?
    private var waiters: [String] = []
    /// Ownership never expires while the owner keeps heartbeating (an active executor);
    /// only an owner silent for `staleAfter` (crashed / leaked) can be displaced.
    public func acquire(_ task: String, staleAfter: TimeInterval = 180) -> String? {
        l.lock(); defer { l.unlock() }
        if let o = owner, o.task != task, Date().timeIntervalSince(o.beat) < staleAfter { return o.task }
        if owner?.task == task { owner!.beat = Date(); return nil }
        if let first = waiters.first, first != task { return first }
        if waiters.first == task { waiters.removeFirst() }
        owner = (task, Date(), Date()); return nil
    }
    /// Queue a Thozha action behind the active input owner. The queue is FIFO and
    /// cancellation/timeout releases the waiting position without dispatching input.
    public func waitAndAcquire(_ task: String, timeout: TimeInterval = 45,
                               isCancelled: @escaping @Sendable () -> Bool = { false }) async -> Bool {
        guard !isCancelled() else { return false }
        let deadline = ContinuousClock.now + .seconds(max(0, timeout))
        let acquiredImmediately = l.withLock { () -> Bool in
            if owner?.task == task { owner!.beat = Date(); return true }
            if let current = owner, Date().timeIntervalSince(current.beat) >= 180 { owner = nil }
            if owner == nil && waiters.isEmpty {
                owner = (task, Date(), Date()); return true
            }
            if !waiters.contains(task) { waiters.append(task) }
            return false
        }
        if acquiredImmediately { return true }

        while ContinuousClock.now < deadline {
            if isCancelled() { removeWaiter(task); return false }
            let acquired = l.withLock { () -> Bool in
                if let current = owner, Date().timeIntervalSince(current.beat) >= 180 { owner = nil }
                guard owner == nil, waiters.first == task else { return false }
                waiters.removeFirst(); owner = (task, Date(), Date())
                return true
            }
            if acquired { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        removeWaiter(task)
        return false
    }
    /// Executors call this before each input-producing step; returns false if ownership was lost.
    @discardableResult public func heartbeat(_ task: String) -> Bool {
        l.lock(); defer { l.unlock() }
        guard owner?.task == task else { return false }
        owner!.beat = Date(); return true
    }
    public func release(_ task: String) { l.lock(); if owner?.task == task { owner = nil }; l.unlock() }
    public var current: String? { l.lock(); defer { l.unlock() }; return owner?.task }

    private func removeWaiter(_ task: String) { l.lock(); waiters.removeAll { $0 == task }; l.unlock() }
}
