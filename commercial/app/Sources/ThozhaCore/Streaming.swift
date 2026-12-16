import Foundation

/// Spec F-STREAM. Incremental token delivery from official provider streaming
/// APIs (Server-Sent Events). Original implementation from public REST docs.
public protocol StreamingProvider: ReasoningProvider {
    /// Calls `onDelta` with each text fragment as it arrives; returns the full reply.
    func stream(system: String, user: String, effort: String,
                onDelta: @escaping @Sendable (String) -> Void) async throws -> ModelReply
}

/// Parses one SSE `data:` payload into a text delta and optional usage.
public enum SSEParse {
    public struct Event { public var delta = ""; public var tokensIn: Int?; public var tokensOut: Int? }

    public static func openAI(_ json: [String: Any]) -> Event {
        var e = Event()
        switch json["type"] as? String {
        case "response.output_text.delta": e.delta = json["delta"] as? String ?? ""
        case "response.completed":
            let u = (json["response"] as? [String: Any])?["usage"] as? [String: Any]
            e.tokensIn = u?["input_tokens"] as? Int; e.tokensOut = u?["output_tokens"] as? Int
        default: break
        }
        return e
    }

    public static func gemini(_ json: [String: Any]) -> Event {
        var e = Event()
        if let parts = ((json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] {
            e.delta = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        }
        if let u = json["usageMetadata"] as? [String: Any] {
            e.tokensIn = u["promptTokenCount"] as? Int
            e.tokensOut = (u["candidatesTokenCount"] as? Int ?? 0) + (u["thoughtsTokenCount"] as? Int ?? 0)
        }
        return e
    }

    public static func anthropic(_ json: [String: Any]) -> Event {
        var e = Event()
        switch json["type"] as? String {
        case "content_block_delta":
            let d = json["delta"] as? [String: Any]
            if d?["type"] as? String == "text_delta" { e.delta = d?["text"] as? String ?? "" }
        case "message_start":
            e.tokensIn = ((json["message"] as? [String: Any])?["usage"] as? [String: Any])?["input_tokens"] as? Int
        case "message_delta":
            e.tokensOut = (json["usage"] as? [String: Any])?["output_tokens"] as? Int
        default: break
        }
        return e
    }
}

enum SSEClient {
    /// Opens the request, validates status (shared health accounting), then
    /// feeds each `data:` JSON object to `handle`.
    static func run(_ req: URLRequest, provider: String, session: URLSession, health: ProviderHealth = .shared,
                    maxAttempts: Int = 2,
                    parse: ([String: Any]) -> SSEParse.Event,
                    onDelta: @Sendable (String) -> Void) async throws -> ModelReply {
        if let until = health.blockedUntil(provider) {
            let remaining = until.timeIntervalSinceNow
            if remaining > 0 && remaining <= 10.0 {
                try await Task.sleep(nanoseconds: UInt64((remaining + 0.1) * 1_000_000_000))
            } else if remaining > 10.0 {
                throw ProviderError.rateLimited
            }
        }
        let attempts = max(1, maxAttempts)
        for attempt in 0..<attempts {
            let t0 = Date()
            let req = req
            let (bytes, resp) = try await session.bytes(for: req)
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            guard code == 200 else {
                var body = Data()
                for try await b in bytes { body.append(b); if body.count > 1024 { break } }
                if code == 429 {
                    let info = ProviderHealth.classify429(headers: http?.allHeaderFields ?? [:], body: body)
                    health.recordRateLimit(provider, kind: info.kind, retryAfter: info.retryAfter, detail: info.detail, latencyMs: ms, retry: attempt > 0)
                    throw ProviderError.rateLimited
                }
                health.record(provider, status: code, latencyMs: ms, retry: attempt > 0)
                if code >= 500, attempt < attempts - 1 {
                    // Retry the same model once before letting the caller fall back.
                    try await Task.sleep(nanoseconds: UInt64(ProviderHealth.retryDelay(attempt: attempt, retryAfter: http?.value(forHTTPHeaderField: "Retry-After")) * 1_000_000_000))
                    continue
                }
                throw ProviderError.http(code, String(decoding: body.prefix(300), as: UTF8.self))
            }
            health.record(provider, status: code, latencyMs: ms, retry: attempt > 0)
            var text = "", tin = 0, tout = 0
            for try await line in bytes.lines {
                try Task.checkCancellation()
                guard line.hasPrefix("data:") else { continue }
                let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                if payload == "[DONE]" { break }
                guard let obj = try? JSONSerialization.jsonObject(with: Data(payload.utf8)) as? [String: Any] else { continue }
                let e = parse(obj)
                if !e.delta.isEmpty { text += e.delta; onDelta(e.delta) }
                if let v = e.tokensIn { tin = v }
                if let v = e.tokensOut { tout = v }
            }
            guard !text.isEmpty else { throw ProviderError.malformed }
            return ModelReply(text: text, tokensIn: tin, tokensOut: tout)
        }
        throw ProviderError.malformed
    }
}

extension OpenAIProvider: StreamingProvider {
    public func stream(system: String, user: String, effort: String,
                       onDelta: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        guard let key = secrets.get("openai"), !key.isEmpty else { throw ProviderError.missingKey("OpenAI") }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "instructions": system, "input": user, "stream": true, "reasoning": ["effort": effort]])
        return try await SSEClient.run(req, provider: name, session: session, parse: SSEParse.openAI, onDelta: onDelta)
    }
}

extension GeminiProvider: StreamingProvider {
    public func stream(system: String, user: String, effort: String,
                       onDelta: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        guard let key = secrets.get("gemini"), !key.isEmpty else { throw ProviderError.missingKey("Gemini") }
        let candidates = Self.modelCandidates(primary: model, allowFallback: allowModelFallback)
        var lastError: Error = ProviderError.rateLimited
        for candidate in candidates {
            let healthKey = ProviderHealth.healthKey(provider: name, model: candidate)
            if let until = ProviderHealth.shared.blockedUntil(healthKey), until.timeIntervalSinceNow > 2.0 {
                lastError = ProviderError.rateLimited
                continue
            }
            var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(candidate):streamGenerateContent?alt=sse")!)
            req.httpMethod = "POST"; req.timeoutInterval = 120
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: [
                "systemInstruction": ["parts": [["text": system]]],
                "contents": [["role": "user", "parts": [["text": user]]]],
                "generationConfig": ["thinkingConfig": Self.thinkingConfig(model: candidate, effort: effort)]])
            do {
                return try await SSEClient.run(req, provider: healthKey, session: session, maxAttempts: candidates.count > 1 ? 2 : 3,
                                              parse: SSEParse.gemini, onDelta: onDelta)
            } catch ProviderError.rateLimited {
                lastError = ProviderError.rateLimited
                continue
            } catch ProviderError.http(let code, let detail) where code >= 500 {
                lastError = ProviderError.http(code, detail)
                continue
            } catch let e as URLError where Self.transientNetworkCodes.contains(e.code) {
                lastError = e
                continue
            }
        }
        throw lastError
    }
}

extension AnthropicProvider: StreamingProvider {
    public func stream(system: String, user: String, effort: String,
                       onDelta: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        guard let key = secrets.get("anthropic"), !key.isEmpty else { throw ProviderError.missingKey("Anthropic") }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"; req.timeoutInterval = 120
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "max_tokens": effort == "high" ? 8192 : 4096, "system": system, "stream": true,
            "messages": [["role": "user", "content": user]]])
        return try await SSEClient.run(req, provider: name, session: session, parse: SSEParse.anthropic, onDelta: onDelta)
    }
}

extension MeteredProvider: StreamingProvider {
    /// Streams when the wrapped provider supports it; otherwise delivers the
    /// complete reply as one delta (CLI providers have no streaming mode).
    public func stream(system: String, user: String, effort: String,
                       onDelta: @escaping @Sendable (String) -> Void) async throws -> ModelReply {
        guard ledger.allows() else { throw ProviderError.budgetExceeded }
        let r: ModelReply
        if let s = inner as? StreamingProvider { r = try await s.stream(system: system, user: user, effort: effort, onDelta: onDelta) }
        else { r = try await inner.complete(system: system, user: user, effort: effort); onDelta(r.text) }
        ledger.record(r); return r
    }
    public var streams: Bool { inner is StreamingProvider }
}

public final class StreamBuffer: @unchecked Sendable {
    private var s = ""; private let lock = NSLock()
    public init() {}
    public func append(_ d: String) -> String { lock.lock(); defer { lock.unlock() }; s += d; return s }
}

/// Extracts the `"reply"` string from a partially received router JSON object,
/// so a chat answer can be shown while the routing call is still streaming.
/// Returns nil until the route is known to be `chat` and the reply has begun.
public enum PartialReply {
    public static func extract(_ partial: String) -> String? {
        guard let rr = partial.range(of: #""route"\s*:\s*"chat""#, options: .regularExpression),
              let kr = partial.range(of: #""reply"\s*:\s*""#, options: .regularExpression, range: rr.upperBound..<partial.endIndex)
        else { return nil }
        var out = "", i = kr.upperBound, escaped = false
        while i < partial.endIndex {
            let c = partial[i]
            if escaped {
                switch c {
                case "n": out.append("\n"); case "t": out.append("\t"); case "\"": out.append("\""); case "\\": out.append("\\")
                case "u":
                    let s = partial.index(after: i)
                    guard let e = partial.index(s, offsetBy: 4, limitedBy: partial.endIndex),
                          let v = UInt32(partial[s..<e], radix: 16), let sc = Unicode.Scalar(v) else { return out }
                    out.unicodeScalars.append(sc); i = partial.index(before: e)
                default: out.append(c)
                }
                escaped = false
            } else if c == "\\" { escaped = true }
            else if c == "\"" { return out }
            else { out.append(c) }
            i = partial.index(after: i)
        }
        return out
    }
}
