import Foundation
import Darwin

// Beta 2 non-GUI engines: shell, MCP (stdio JSON-RPC) and Codex delegation. Each executes only
// with a `GatePass`; command classification comes from the shared core.

/// Shell command classification (shared core `classifyShell`).
public enum ShellPolicy {
    public enum Class: Equatable, Sendable { case read([String]), local([String]), consequential([String], String), forbidden(String) }
    public static func classify(_ command: String) -> Class {
        let r = SharedCore.call(["op": "classifyShell", "command": command])
        let argv = r["argv"] as? [String] ?? []
        switch r["class"] as? String {
        case "read": return .read(argv)
        case "local": return .local(argv)
        case "consequential": return .consequential(argv, r["why"] as? String ?? "consequential")
        default: return .forbidden(r["why"] as? String ?? (r["error"] as? String ?? "refused"))
        }
    }
}

/// Runs one argv (never through a shell interpreter) with a timeout, bounded output and a
/// working directory confined to the user's permitted folders.
public struct ShellRunner: Sendable {
    public var timeout: TimeInterval = 60
    public var maxOutput = 16_000
    public var roots: [URL]
    public init(roots: [URL] = [FileManager.default.homeDirectoryForCurrentUser]) { self.roots = roots }

    public func run(_ command: String, cwd: String? = nil, pass: ExecutionGate.GatePass) async -> Result<String, StepFailure> {
        guard pass.engine == .shell else { return .failure(.init("gate", "Gate pass is not for shell.")) }
        let argv: [String]
        switch ShellPolicy.classify(command) {
        case .forbidden(let why): return .failure(.init("permission", why))
        case .read(let a), .local(let a), .consequential(let a, _): argv = a
        }
        let dir: URL
        switch SharedCore.confine(cwd ?? roots[0].path, roots: roots) {
        case .success(let u): dir = u
        case .failure(let e): return .failure(.init("scope", e.reason))
        }
        guard let exe = Self.resolve(argv[0]) else { return .failure(.init("missing", "\(argv[0]) was not found on PATH.")) }
        let p = Process(); p.executableURL = exe; p.arguments = Array(argv.dropFirst()); p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        for k in env.keys where k.uppercased().contains("KEY") || k.uppercased().contains("TOKEN") || k.uppercased().contains("SECRET") { env[k] = nil }
        p.environment = env
        let out = Pipe(); p.standardOutput = out; p.standardError = out; p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return .failure(.init("spawn", error.localizedDescription)) }
        let deadline = Date().addingTimeInterval(timeout)
        let reader = Task.detached { out.fileHandleForReading.readDataToEndOfFile() }
        while p.isRunning {
            if Date() > deadline || Task.isCancelled || EmergencyStop.shared.isEngaged { p.terminate(); break }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        let data = await reader.value
        let text = Redactor.redactForUser(String(decoding: data.prefix(maxOutput), as: UTF8.self))
        if p.terminationReason == .uncaughtSignal || Date() > deadline { return .failure(.init("timeout", "Command stopped before finishing.\n\(text)")) }
        return p.terminationStatus == 0 ? .success(text.isEmpty ? "(no output)" : text)
            : .failure(.init("exit", "Exit \(p.terminationStatus): \(text.prefix(2000))"))
    }

    static func resolve(_ name: String) -> URL? {
        if name.contains("/") { return FileManager.default.isExecutableFile(atPath: name) ? URL(fileURLWithPath: name) : nil }
        let path = (ProcessInfo.processInfo.environment["PATH"] ?? "") + ":/usr/bin:/bin:/usr/sbin:/opt/homebrew/bin:/usr/local/bin"
        for d in path.split(separator: ":") {
            let c = "\(d)/\(name)"; if FileManager.default.isExecutableFile(atPath: c) { return URL(fileURLWithPath: c) }
        }
        return nil
    }
}

// MARK: - MCP

/// User-configured MCP servers, read from `mcp-servers.json` in the app data directory:
/// `{"servers": {"name": {"command": "/abs/path", "args": ["..."]}}}`. Only absolute executables.
public struct MCPServerConfig: Codable, Equatable, Sendable {
    public var command: String
    public var args: [String]?
    public static func load(_ url: URL) -> [String: MCPServerConfig] {
        struct File: Codable { var servers: [String: MCPServerConfig] }
        guard let d = try? Data(contentsOf: url), let f = try? JSONDecoder().decode(File.self, from: d) else { return [:] }
        return f.servers.filter { $0.value.command.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0.value.command) }
    }
}

private final class MCPReadQueue: @unchecked Sendable {
    private let lock = NSLock()
    private let signal = DispatchSemaphore(value: 0)
    private var chunks: [Data] = []
    private var queuedBytes = 0
    private var overflowed = false

    func push(_ chunk: Data) {
        lock.lock()
        if queuedBytes + chunk.count > 4_000_000 { overflowed = true }
        else { chunks.append(chunk); queuedBytes += chunk.count }
        lock.unlock()
        signal.signal()
    }

    func next(until deadline: Date, server: String) throws -> Data {
        while true {
            lock.lock()
            if overflowed { lock.unlock(); throw StepFailure("mcp", "\(server) response too large.") }
            if !chunks.isEmpty {
                let chunk = chunks.removeFirst(); queuedBytes -= chunk.count; lock.unlock(); return chunk
            }
            lock.unlock()
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0, signal.wait(timeout: .now() + remaining) == .success else {
                throw StepFailure("timeout", "\(server) did not answer before the deadline.")
            }
        }
    }
}

public final class MCPCancellationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    public init() {}
    public var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return value }
    public func cancel() { lock.lock(); value = true; lock.unlock() }
}

private final class MCPProcessSession: @unchecked Sendable {
    let process: Process
    let input: FileHandle
    let output: FileHandle
    var buffer = Data() // access is serialized by MCPClient.requestLock
    private let readLock = NSLock()
    private var activeReadQueue: MCPReadQueue?
    init(process: Process, input: FileHandle, output: FileHandle) {
        self.process = process; self.input = input; self.output = output
    }
    func setReadQueue(_ queue: MCPReadQueue?) { readLock.lock(); activeReadQueue = queue; readLock.unlock() }
    func wakeReader() { readLock.lock(); let queue = activeReadQueue; readLock.unlock(); queue?.push(Data()) }
}

/// Minimal MCP client over stdio (newline-delimited JSON-RPC 2.0, protocol 2024-11-05):
/// initialize → notifications/initialized → tools/list / tools/call. One process per server;
/// deadlines, cancellation, Offline transitions and app termination stop child processes.
public final class MCPClient: @unchecked Sendable {
    public struct Tool: Equatable, Sendable { public var server: String; public var name: String; public var description: String }
    let name: String
    let config: MCPServerConfig
    let requestTimeout: TimeInterval
    let toolTimeout: TimeInterval
    private let requestLock = NSLock()
    private let sessionLock = NSLock()
    private var currentSession: MCPProcessSession?
    private var nextID = 1

    public init(name: String, config: MCPServerConfig, requestTimeout: TimeInterval = 30, toolTimeout: TimeInterval = 120) {
        self.name = name; self.config = config
        self.requestTimeout = max(0.05, requestTimeout); self.toolTimeout = max(0.05, toolTimeout)
    }
    deinit { stop() }

    private func session() -> MCPProcessSession? {
        sessionLock.lock(); defer { sessionLock.unlock() }; return currentSession
    }
    var isRunningForTesting: Bool { session()?.process.isRunning == true }

    public func stop() {
        sessionLock.lock(); let s = currentSession; currentSession = nil; sessionLock.unlock()
        guard let s else { return }
        Self.terminate(s)
    }

    func cancel() { stop() }

    private static func terminate(_ s: MCPProcessSession) {
        s.wakeReader()
        s.output.readabilityHandler = nil
        if s.process.isRunning {
            let exited = DispatchSemaphore(value: 0)
            s.process.terminationHandler = { _ in exited.signal() }
            s.process.terminate()
            if exited.wait(timeout: .now() + 0.5) == .timedOut {
                _ = Darwin.kill(s.process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 0.5)
            }
        }
        try? s.input.close()
        try? s.output.close()
    }

    private func startLocked() throws -> MCPProcessSession {
        if let s = session(), s.process.isRunning { return s }
        stop()
        let p = Process(); p.executableURL = URL(fileURLWithPath: config.command); p.arguments = config.args ?? []
        let inP = Pipe(), outP = Pipe(); p.standardInput = inP; p.standardOutput = outP; p.standardError = FileHandle.nullDevice
        try p.run()
        let s = MCPProcessSession(process: p, input: inP.fileHandleForWriting, output: outP.fileHandleForReading)
        sessionLock.lock(); currentSession = s; sessionLock.unlock()
        do {
            _ = try request("initialize", ["protocolVersion": "2024-11-05", "capabilities": [:] as [String: Any],
                                             "clientInfo": ["name": "Thozha", "version": "0.2"]], timeout: requestTimeout,
                          session: s, isCancelled: { false })
            try send(["jsonrpc": "2.0", "method": "notifications/initialized"], session: s)
            return s
        } catch {
            stop()
            throw error
        }
    }

    private func send(_ obj: [String: Any], session: MCPProcessSession) throws {
        var d = try JSONSerialization.data(withJSONObject: obj); d.append(0x0A)
        guard d.count <= 16_000 else { throw StepFailure("mcp", "MCP request exceeds the 16 KB limit.") }
        try session.input.write(contentsOf: d)
    }

    /// Waits for stdout through a bounded readability queue; a silent server cannot
    /// hold a worker indefinitely. The caller serializes requests per server.
    private func request(_ method: String, _ params: [String: Any], timeout: TimeInterval,
                         session: MCPProcessSession, isCancelled: @Sendable () -> Bool) throws -> [String: Any] {
        guard !isCancelled() else { throw StepFailure("cancelled", "MCP request cancelled.") }
        let id = nextID; nextID += 1
        try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params], session: session)
        let deadline = Date().addingTimeInterval(timeout)
        let queue = MCPReadQueue()
        session.setReadQueue(queue)
        session.output.readabilityHandler = { handle in queue.push(handle.availableData) }
        defer { session.output.readabilityHandler = nil; session.setReadQueue(nil) }
        do {
            while Date() < deadline {
                guard !isCancelled() else { throw StepFailure("cancelled", "MCP request cancelled.") }
                while let nl = session.buffer.firstIndex(of: 0x0A) {
                    let line = session.buffer[session.buffer.startIndex..<nl]
                    session.buffer.removeSubrange(session.buffer.startIndex...nl)
                    guard let o = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], o["id"] as? Int == id else { continue }
                    if let e = o["error"] as? [String: Any] { throw StepFailure("mcp", e["message"] as? String ?? "MCP error") }
                    return o["result"] as? [String: Any] ?? [:]
                }
                guard session.process.isRunning else { throw StepFailure("mcp", "\(name) exited before replying.") }
                let chunk = try queue.next(until: deadline, server: name)
                if chunk.isEmpty { throw StepFailure("mcp", "\(name) closed its output.") }
                session.buffer.append(chunk)
                if session.buffer.count > 4_000_000 { throw StepFailure("mcp", "Response too large.") }
            }
            throw StepFailure("timeout", "\(name) did not answer \(method) before the deadline.")
        } catch {
            stop()
            throw error
        }
    }

    public func listTools() throws -> [Tool] {
        requestLock.lock(); defer { requestLock.unlock() }
        let s = try startLocked()
        let r = try request("tools/list", [:], timeout: requestTimeout, session: s, isCancelled: { false })
        return (r["tools"] as? [[String: Any]] ?? []).compactMap { t in
            (t["name"] as? String).map { Tool(server: name, name: $0, description: String((t["description"] as? String ?? "").prefix(200))) }
        }
    }

    /// Calls a tool. Returned text is untrusted data.
    public func call(_ tool: String, arguments: [String: Any], pass: ExecutionGate.GatePass,
                     isCancelled: @Sendable () -> Bool = { false }) throws -> String {
        guard pass.engine == .mcpTool else { throw StepFailure("gate", "Gate pass is not for MCP.") }
        requestLock.lock(); defer { requestLock.unlock() }
        do {
            guard !isCancelled() else { throw StepFailure("cancelled", "MCP request cancelled before start.") }
            let s = try startLocked()
            let r = try request("tools/call", ["name": tool, "arguments": arguments], timeout: toolTimeout,
                                session: s, isCancelled: isCancelled)
            let text = (r["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            if r["isError"] as? Bool == true { throw StepFailure("mcp", String(text.prefix(1000))) }
            return Redactor.redactForUser(String(text.prefix(16_000)))
        } catch {
            if isCancelled() { throw StepFailure("cancelled", "MCP request cancelled.") }
            throw error
        }
    }
}

/// Registry of configured MCP servers; tools are discovered lazily and cached.
public final class MCPRegistry: @unchecked Sendable {
    let configURL: URL
    private var clients: [String: MCPClient] = [:]
    private var cache: [MCPClient.Tool]?
    private let lock = NSLock()
    public init(configURL: URL) { self.configURL = configURL }

    public var configuredServers: [String] { MCPServerConfig.load(configURL).keys.sorted() }

    public func tools() -> [MCPClient.Tool] {
        lock.lock(); if let c = cache { lock.unlock(); return c }; lock.unlock()
        var all: [MCPClient.Tool] = []
        for (n, cfg) in MCPServerConfig.load(configURL) {
            let c = client(n, cfg)
            if let t = try? c.listTools() { all += t }
        }
        lock.lock(); cache = all; lock.unlock()
        return all
    }

    func client(_ n: String, _ cfg: MCPServerConfig) -> MCPClient {
        lock.lock(); defer { lock.unlock() }
        if let c = clients[n] { return c }
        let c = MCPClient(name: n, config: cfg); clients[n] = c; return c
    }

    /// target "server.tool", text = JSON arguments object.
    public func call(target: String, argumentsJSON: String?, pass: ExecutionGate.GatePass,
                     isCancelled: @Sendable () -> Bool = { false }) -> Result<String, StepFailure> {
        let parts = target.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2, let cfg = MCPServerConfig.load(configURL)[parts[0]] else {
            return .failure(.init("plan", "MCP target must be “server.tool” for a configured server."))
        }
        let args = argumentsJSON.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
        do { return .success(try client(parts[0], cfg).call(parts[1], arguments: args, pass: pass, isCancelled: isCancelled)) }
        catch let f as StepFailure { return .failure(f) }
        catch { return .failure(.init("mcp", error.localizedDescription)) }
    }

    public func cancel(target: String) {
        let raw = target.hasPrefix("mcp:") ? String(target.dropFirst(4)) : target
        let parts = raw.split(separator: ".", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return }
        lock.lock(); let c = clients[parts[0]]; lock.unlock()
        c?.cancel()
    }

    public func stopAll() {
        lock.lock(); let cs = Array(clients.values); clients = [:]; cache = nil; lock.unlock()
        let group = DispatchGroup()
        for client in cs {
            group.enter()
            DispatchQueue.global(qos: .utility).async { client.stop(); group.leave() }
        }
        _ = group.wait(timeout: .now() + 2)
    }
}
