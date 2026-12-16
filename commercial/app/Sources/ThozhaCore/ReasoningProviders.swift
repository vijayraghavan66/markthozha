import Foundation

/// Anthropic Messages API (official REST API, customer's own key).
/// Original implementation from Anthropic's public API reference.
public struct AnthropicProvider: ReasoningProvider {
    public let name = "Anthropic"
    public var modelIdentifier: String { model }
    let secrets: SecretStore
    let model: String
    let session: URLSession
    public static var defaultModel: String {
        UserDefaults.standard.string(forKey: "anthropicModel") ?? "claude-sonnet-4-5"
    }
    public init(secrets: SecretStore, model: String = AnthropicProvider.defaultModel, session: URLSession = .shared) {
        self.secrets = secrets; self.model = model; self.session = session
    }
    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard let key = secrets.get("anthropic"), !key.isEmpty else { throw ProviderError.missingKey("Anthropic") }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "max_tokens": effort == "high" ? 8192 : 4096, "system": system,
                                   "messages": [["role": "user", "content": user]]]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try Self.parse(try await ProviderHTTP.send(req, provider: name, session: session))
    }
    static func parse(_ data: Data) throws -> ModelReply {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = o["content"] as? [[String: Any]] else { throw ProviderError.malformed }
        let text = content.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        let u = o["usage"] as? [String: Any]
        return ModelReply(text: text, tokensIn: u?["input_tokens"] as? Int ?? 0, tokensOut: u?["output_tokens"] as? Int ?? 0)
    }
}

public func validateAnthropicKey(_ key: String, session: URLSession = .shared) async -> String? {
    var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1")!)
    req.setValue(key, forHTTPHeaderField: "x-api-key")
    req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version"); req.timeoutInterval = 15
    if (try? EgressGuard.check(req.url)) == nil { return "Offline mode: not checked" }
    guard let (_, resp) = try? await session.data(for: req) else { return "Network unavailable" }
    let c = (resp as? HTTPURLResponse)?.statusCode ?? 0
    return c == 200 ? nil : (c == 401 ? "Key rejected by Anthropic" : "Anthropic returned HTTP \(c)")
}

/// Explains common provider failures in plain language (no secrets).
public func explainProviderError(_ e: Error) -> String {
    switch e {
    case ProviderError.rateLimited: return "The provider is rate-limiting this key (HTTP 429). Free-tier quotas are small; wait a minute or enable billing on the provider's console."
    case ProviderError.budgetExceeded: return "Your monthly spending limit in Thozha was reached. Raise it in Settings → Usage."
    case ProviderError.missingKey(let p): return "\(p) is not configured."
    case ProviderError.http(401, _), ProviderError.http(403, _): return "The provider rejected the credential. Check that the key is correct and enabled."
    case ProviderError.http(let c, let m): return "Provider error \(c): \(Redactor.redact(m))"
    default: return Redactor.redact("\(e)")
    }
}

// MARK: - CLI (personal / development use only)

/// Drives an officially installed CLI through its documented non-interactive
/// mode. Thozha never reads the CLI's credential files: authentication is
/// owned entirely by the CLI's own login flow. Subscription-backed CLI usage is
/// for the signed-in person only and is excluded from commercial builds.
public enum CLITool: String, Codable, Sendable, CaseIterable {
    case codex, claude
    public var executable: String { rawValue }
    public var installHint: String {
        switch self {
        case .codex: "Install with `npm install -g @openai/codex` or `brew install codex`, then sign in."
        case .claude: "Install with `npm install -g @anthropic-ai/claude-code` (see docs.anthropic.com/claude-code), then sign in."
        }
    }
    public var loginArgs: [String] { self == .codex ? ["login"] : [] }   // claude: interactive `/login` inside the CLI
    public var logoutArgs: [String] { self == .codex ? ["logout"] : ["/logout"] }
    public var statusArgs: [String]? { self == .codex ? ["login", "status"] : nil }
}

public struct CLIStatus: Sendable, Equatable {
    public var path: String?
    public var version: String?
    public var signedIn: Bool?        // nil = the CLI offers no status command; verified only by a real request
    public var detail: String
}

private final class ProcessTimeoutCancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var item: DispatchWorkItem?

    func install(_ item: DispatchWorkItem) {
        lock.lock(); self.item = item; lock.unlock()
    }

    func cancel() {
        lock.lock(); let item = self.item; lock.unlock()
        item?.cancel()
    }
}

public enum CLIRunner {
    static let searchPaths = ["/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin",
                              "\(NSHomeDirectory())/.npm-global/bin", "/usr/bin"]

    public static func locate(_ tool: CLITool) -> String? {
        searchPaths.map { "\($0)/\(tool.executable)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Runs with a minimal environment; stdout/stderr returned redacted.
    public static func run(_ path: String, _ args: [String], stdin: String? = nil, timeout: TimeInterval = 30,
                           cwd: URL? = nil) async -> (code: Int32, out: String, err: String) {
        await withCheckedContinuation { cont in
            let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = (searchPaths + [env["PATH"] ?? ""]).joined(separator: ":")
            p.environment = env
            if let cwd { p.currentDirectoryURL = cwd }
            let o = Pipe(), e = Pipe(), i = Pipe()
            p.standardOutput = o; p.standardError = e; p.standardInput = i
            let group = DispatchGroup(); var od = Data(), ed = Data()
            group.enter(); DispatchQueue.global().async { od = o.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            group.enter(); DispatchQueue.global().async { ed = e.fileHandleForReading.readDataToEndOfFile(); group.leave() }
            do { try p.run() } catch { cont.resume(returning: (-1, "", "\(error.localizedDescription)")); return }
            // Resume exactly once. The timeout is armed BEFORE stdin is written: a large prompt can
            // fill the pipe buffer, and a synchronous write used to block with no timeout at all.
            let once = NSLock(); var resumed = false
            func finish(_ r: (Int32, String, String)) {
                once.lock(); defer { once.unlock() }
                guard !resumed else { return }; resumed = true; cont.resume(returning: r)
            }
            let timeoutCancellation = ProcessTimeoutCancellation()
            let timer = DispatchWorkItem {
                if p.isRunning { p.terminate() }
                // Grandchildren can keep the output pipes open; give them a moment, then report.
                DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                    if p.isRunning { kill(p.processIdentifier, SIGKILL) }
                    finish((-2, "", "timed out after \(Int(timeout)) s"))
                }
            }
            timeoutCancellation.install(timer)
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: timer)
            DispatchQueue.global().async {
                if let s = stdin { try? i.fileHandleForWriting.write(contentsOf: Data(s.utf8)) }
                try? i.fileHandleForWriting.close()
            }
            DispatchQueue.global().async {
                p.waitUntilExit(); group.wait(); timeoutCancellation.cancel()
                finish((p.terminationStatus, Redactor.redact(String(decoding: od, as: UTF8.self)),
                        Redactor.redact(String(decoding: ed, as: UTF8.self))))
            }
        }
    }

    public static func status(_ tool: CLITool) async -> CLIStatus {
        guard let path = locate(tool) else { return CLIStatus(path: nil, version: nil, signedIn: false, detail: "Not installed. \(tool.installHint)") }
        let v = await run(path, ["--version"], timeout: 10)
        let version = v.out.trimmingCharacters(in: .whitespacesAndNewlines).split(separator: "\n").first.map(String.init)
        guard let sa = tool.statusArgs else {
            return CLIStatus(path: path, version: version, signedIn: nil, detail: "Installed. Run a test request to confirm sign-in.")
        }
        let s = await run(path, sa, timeout: 10)
        let txt = (s.out + s.err).lowercased()
        let ok = s.code == 0 && txt.contains("logged in") && !txt.contains("not logged in")
        return CLIStatus(path: path, version: version, signedIn: ok, detail: ok ? "Signed in with the CLI's own login." : "Not signed in.")
    }
}

public struct CLIReasoningProvider: ReasoningProvider {
    public let tool: CLITool
    public var name: String { tool == .codex ? "Codex CLI" : "Claude Code CLI" }
    public init(tool: CLITool) { self.tool = tool }
    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard let path = CLIRunner.locate(tool) else { throw ProviderError.missingKey(name) }
        let prompt = "\(system)\n\n\(user)"
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-cli-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }
        let r: (code: Int32, out: String, err: String)
        switch tool {
        case .codex:
            let outFile = tmp.appendingPathComponent("last.txt")
            r = await CLIRunner.run(path, Self.codexArgs(effort: effort, out: outFile.path), stdin: prompt, timeout: 300, cwd: tmp)
            if r.code == 0, let t = try? String(contentsOf: outFile, encoding: .utf8), !t.isEmpty {
                return ModelReply(text: t, tokensIn: 0, tokensOut: 0)
            }
        case .claude:
            r = await CLIRunner.run(path, ["-p", "--output-format", "text"], stdin: prompt, timeout: 300, cwd: tmp)
            if r.code == 0, !r.out.isEmpty { return ModelReply(text: r.out, tokensIn: 0, tokensOut: 0) }
        }
        throw ProviderError.http(Int(r.code), String((r.err.isEmpty ? r.out : r.err).suffix(300)))
    }

    /// Fast path for short structured calls (planner, routing): skip the user's plugins, MCP servers
    /// and hooks (measured ~12.5 s → ~6 s per call) and use low reasoning effort, while keeping the
    /// user's chosen model. Long agent work (effort medium/high) keeps the full user configuration.
    /// Only the `model = "…"` line of config.toml is read — never auth files.
    static func codexArgs(effort: String, out: String) -> [String] {
        var a = ["exec", "--skip-git-repo-check", "-s", "read-only", "--color", "never", "--ephemeral"]
        if effort == "low" || effort == "medium" {
            a += ["--ignore-user-config", "-c", "model_reasoning_effort=\"low\""]
            if let m = userModel() { a += ["-m", m] }
        }
        return a + ["-o", out, "-"]
    }
    static func userModel(environment: [String: String] = ProcessInfo.processInfo.environment,
                          home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let configured = environment["CODEX_HOME"].flatMap { $0.isEmpty ? nil : NSString(string: $0).expandingTildeInPath }
        // The child runs in a temporary directory. A relative override cannot
        // safely identify the same configuration from the parent process.
        guard configured == nil || configured?.hasPrefix("/") == true else { return nil }
        let root = configured.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? home.appendingPathComponent(".codex", isDirectory: true)
        guard let t = try? String(contentsOf: root.appendingPathComponent("config.toml"), encoding: .utf8) else { return nil }
        for line in t.split(separator: "\n") where line.hasPrefix("model ") || line.hasPrefix("model=") {
            let v = line.split(separator: "=", maxSplits: 1).last?.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if let v, !v.isEmpty { return v }
        }
        return nil
    }
}
