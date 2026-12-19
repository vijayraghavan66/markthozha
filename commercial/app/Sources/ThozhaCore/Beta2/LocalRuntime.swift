import Foundation

/// Reasoning through a local Ollama runtime. Refuses any non-loopback URL so Offline mode
/// can never silently reach a cloud service.
public struct OllamaReasoningProvider: ReasoningProvider {
    public let model: String
    public let baseURL: URL
    let session: URLSession
    public var name: String { "Local (\(model))" }
    public var modelIdentifier: String { model }

    public init(model: String = "qwen3.5:4b", baseURL: URL = URL(string: "http://127.0.0.1:11434")!, session: URLSession = .shared) {
        self.model = model; self.baseURL = baseURL; self.session = session
    }

    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard PrivacyBoundary.destination(for: baseURL) == .localhostRuntime else {
            throw ProviderError.http(0, "Local runtime must be on this Mac (loopback address).")
        }
        var req = URLRequest(url: baseURL.appendingPathComponent("api/chat"), timeoutInterval: effort == "high" ? 180 : 90)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "stream": false, "keep_alive": "5m", "think": false,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
            "options": ["temperature": 0.2],
        ] as [String: Any])
        let (data, resp) = try await session.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw ProviderError.malformed }
        guard http.statusCode == 200 else { throw ProviderError.http(http.statusCode, String(data: data.prefix(300), encoding: .utf8) ?? "") }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let msg = obj["message"] as? [String: Any], let text = msg["content"] as? String else { throw ProviderError.malformed }
        return ModelReply(text: text, tokensIn: obj["prompt_eval_count"] as? Int ?? 0, tokensOut: obj["eval_count"] as? Int ?? 0)
    }
}

/// Discovers what the local runtime can do. Pattern adapted from localdive `providers/ollama.py`
/// (Apache-2.0) — `/api/tags` listing; Swift reimplementation.
public struct LocalRuntimeProbe: Sendable {
    public struct Status: Equatable, Sendable {
        public var reachable: Bool
        public var models: [String]
        public var reasoningModel: String?
        public var groundingModel: String?
        public var detail: String
    }
    public let baseURL: URL
    let session: URLSession
    public init(baseURL: URL = URL(string: "http://127.0.0.1:11434")!, session: URLSession = .shared) {
        self.baseURL = baseURL; self.session = session
    }

    /// Recommended models for a 16 GB Apple Silicon Mac (from localdive's `balanced` profile).
    public static let preferredReasoning = ["qwen3.5:4b", "qwen3:4b", "qwen2.5:7b", "llama3.2:3b"]
    /// Qwen3.5 (Apache-2.0 weights, vision-capable) is the commercially-clear default; Deixis
    /// is used only if the user installs it themselves (weight licence unverified).
    public static let preferredGrounding = ["qwen3.5:4b", "qwen2.5vl:3b", "mertkayacs/deixis-4b:q4_k_m", "mertkayacs/deixis-0.8b:q4_k_m"]

    /// Installed models that can hold a chat (embedding-only models excluded), for user selection.
    public static func chatModels(_ installed: [String]) -> [String] {
        installed.filter { n in !["embed", "bge-", "nomic-embed", "mxbai", "all-minilm"].contains { n.lowercased().contains($0) } }
    }

    /// The user's selection wins only while it is still installed; otherwise the probe's pick.
    public static func effectiveModel(selected: String?, status: Status?) -> String? {
        guard let status, status.reachable else { return nil }
        if let s = selected, status.models.contains(s) { return s }
        return status.reasoningModel
    }

    public static func pick(_ preferred: [String], from installed: [String]) -> String? {
        preferred.first { p in installed.contains { $0 == p || $0.hasPrefix(p.split(separator: ":").first.map(String.init) ?? p) && $0.contains(p.split(separator: ":").last ?? "") } }
    }

    public func probe() async -> Status {
        var req = URLRequest(url: baseURL.appendingPathComponent("api/tags"), timeoutInterval: 2)
        req.httpMethod = "GET"
        do {
            let (data, resp) = try await session.data(for: req)
            guard (resp as? HTTPURLResponse)?.statusCode == 200,
                  let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return .init(reachable: false, models: [], reasoningModel: nil, groundingModel: nil, detail: "Local runtime responded unexpectedly.")
            }
            let names = (obj["models"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            // Any installed chat model is usable for offline fallback; preferred ones rank first.
            let r = Self.pick(Self.preferredReasoning, from: names) ?? Self.chatModels(names).first
            let g = Self.pick(Self.preferredGrounding, from: names)
            var detail = "Ollama is running with \(names.count) model(s)."
            if r == nil { detail += " Install a reasoning model: `ollama pull qwen3.5:4b`." }
            if g == nil { detail += " Install a grounding model: `ollama pull mertkayacs/deixis-4b:q4_k_m`." }
            return .init(reachable: true, models: names, reasoningModel: r, groundingModel: g, detail: detail)
        } catch {
            return .init(reachable: false, models: [], reasoningModel: nil, groundingModel: nil,
                         detail: "Ollama is not running at \(baseURL.absoluteString). Install it from ollama.com and start it.")
        }
    }
}

/// Local inference is optional: Cloud mode never contacts a local runtime on its own.
public enum LocalRuntimePolicy {
    public static func shouldAutoProbe(mode: OperatingMode) -> Bool { mode != .cloud }
    public static let cloudModeDetail = "Not needed in Cloud mode. Thozha uses Gemini and works without Ollama. Switch to Hybrid or Offline to use a local model."
}

/// Chooses the reasoning provider for the selected mode. Offline never returns a cloud provider.
public enum ModeProviderPolicy {
    public static func reasoning(mode: OperatingMode, cloud: ReasoningProvider?, local: ReasoningProvider?) -> ReasoningProvider? {
        switch mode {
        case .offline: return local
        case .hybrid, .cloud: return cloud ?? local
        }
    }
}
