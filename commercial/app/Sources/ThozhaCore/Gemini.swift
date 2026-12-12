import Foundation

/// Spec F-PROV (Gemini). Official Gemini API `generateContent` over URLSession,
/// customer's own key (BYOK). Original implementation from the public REST docs.
public struct GeminiProvider: ReasoningProvider {
    public let name = "Gemini"
    let secrets: SecretStore
    let model: String
    let session: URLSession
    public static var defaultModel: String {
        ProcessInfo.processInfo.environment["THOZHA_GEMINI_MODEL"]
            ?? UserDefaults.standard.string(forKey: "geminiModel") ?? "gemini-3.5-flash-lite"
    }
    public init(secrets: SecretStore, model: String = GeminiProvider.defaultModel, session: URLSession = .shared) {
        self.secrets = secrets; self.model = model; self.session = session
    }

    static func budget(_ effort: String) -> Int {
        switch effort { case "minimal": 0; case "low": 512; case "high": 8192; default: 2048 }
    }

    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard let key = secrets.get("gemini"), !key.isEmpty else { throw ProviderError.missingKey("Gemini") }
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent")!)
        req.httpMethod = "POST"; req.timeoutInterval = 90
        req.setValue(key, forHTTPHeaderField: "x-goog-api-key")   // header, never in the URL/logs
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": user]]]],
            "generationConfig": ["thinkingConfig": ["thinkingBudget": Self.budget(effort)]],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        var delay: UInt64 = 800_000_000
        for attempt in 0..<3 {
            let (data, resp) = try await session.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 429 || code >= 500 {
                if attempt == 2 { throw code == 429 ? ProviderError.rateLimited : ProviderError.http(code, "server") }
                try await Task.sleep(nanoseconds: delay); delay *= 2; continue
            }
            guard code == 200 else { throw ProviderError.http(code, String(data: data.prefix(200), encoding: .utf8) ?? "") }
            return try Self.parse(data)
        }
        throw ProviderError.malformed
    }

    static func parse(_ data: Data) throws -> ModelReply {
        guard let o = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let c = (o["candidates"] as? [[String: Any]])?.first,
              let parts = (c["content"] as? [String: Any])?["parts"] as? [[String: Any]] else { throw ProviderError.malformed }
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        let u = o["usageMetadata"] as? [String: Any]
        let out = (u?["candidatesTokenCount"] as? Int ?? 0) + (u?["thoughtsTokenCount"] as? Int ?? 0)
        return ModelReply(text: text, tokensIn: u?["promptTokenCount"] as? Int ?? 0, tokensOut: out)
    }
}

public func validateGeminiKey(_ key: String, session: URLSession = .shared) async -> String? {
    var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=1")!)
    req.setValue(key, forHTTPHeaderField: "x-goog-api-key"); req.timeoutInterval = 15
    guard let (_, resp) = try? await session.data(for: req) else { return "Network unavailable" }
    let c = (resp as? HTTPURLResponse)?.statusCode ?? 0
    return c == 200 ? nil : (c == 400 || c == 403 ? "Key rejected by Google" : "Gemini returned HTTP \(c)")
}

/// Picks the reasoning provider from configured keys: OpenAI preferred for
/// delegated reasoning, Gemini as the BYOK alternative. Never silently falls back
/// to anything else.
public func preferredProvider(secrets: SecretStore) -> ReasoningProvider? {
    if let k = secrets.get("openai"), !k.isEmpty { return OpenAIProvider(secrets: secrets) }
    if let k = secrets.get("gemini"), !k.isEmpty { return GeminiProvider(secrets: secrets) }
    return nil
}
