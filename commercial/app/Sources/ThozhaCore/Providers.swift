import Foundation

/// Spec F-PROV. Provider-independent reasoning interface, BYOK, usage accounting.
public struct ModelReply: Sendable { public var text: String; public var tokensIn: Int; public var tokensOut: Int }

public protocol ReasoningProvider: Sendable {
    var name: String { get }
    func complete(system: String, user: String, effort: String) async throws -> ModelReply
}

public enum ProviderError: Error, Equatable, CustomStringConvertible {
    case missingKey(String), http(Int, String), rateLimited, budgetExceeded, malformed
    public var description: String {
        switch self {
        case .missingKey(let p): return "No \(p) API key configured"
        case .http(let c, let m): return "HTTP \(c): \(Redactor.redact(m))"
        case .rateLimited: return "Rate limited by provider"
        case .budgetExceeded: return "Monthly spending limit reached"
        case .malformed: return "Unexpected provider response"
        }
    }
}

/// OpenAI Responses API over URLSession (official API, customer's own key).
public struct OpenAIProvider: ReasoningProvider {
    public let name = "OpenAI"
    let secrets: SecretStore
    let model: String
    let session: URLSession
    public init(secrets: SecretStore, model: String = "gpt-5-mini", session: URLSession = .shared) {
        self.secrets = secrets; self.model = model; self.session = session
    }

    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard let key = secrets.get("openai") , !key.isEmpty else { throw ProviderError.missingKey("OpenAI") }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 90
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["model": model, "instructions": system, "input": user,
                                   "reasoning": ["effort": effort]]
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
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProviderError.malformed }
        var text = obj["output_text"] as? String ?? ""
        if text.isEmpty, let out = obj["output"] as? [[String: Any]] {
            for item in out { for c in (item["content"] as? [[String: Any]] ?? []) { text += c["text"] as? String ?? "" } }
        }
        let u = obj["usage"] as? [String: Any]
        return ModelReply(text: text, tokensIn: u?["input_tokens"] as? Int ?? 0, tokensOut: u?["output_tokens"] as? Int ?? 0)
    }
}

/// Validates a key with a cheap authenticated call; returns nil on success.
public func validateOpenAIKey(_ key: String, session: URLSession = .shared) async -> String? {
    var req = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
    req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    req.timeoutInterval = 15
    guard let (_, resp) = try? await session.data(for: req) else { return "Network unavailable" }
    let c = (resp as? HTTPURLResponse)?.statusCode ?? 0
    return c == 200 ? nil : (c == 401 ? "Key rejected by OpenAI" : "OpenAI returned HTTP \(c)")
}

/// Usage ledger with spending limit, persisted per month.
public final class UsageLedger: @unchecked Sendable {
    public struct Month: Codable, Equatable { public var key: String; public var tokensIn: Int; public var tokensOut: Int; public var calls: Int }
    public struct Doc: Codable { var months: [Month] = []; var limitUSD: Double = 10 }
    /// USD per 1M tokens (in, out). Estimates; shown to the user as estimates.
    public static let price: [String: (Double, Double)] = ["gpt-5-mini": (0.25, 2.0), "gpt-5": (1.25, 10.0)]
    private let store: JSONStore<Doc>; private var doc: Doc; private let lock = NSLock()
    public init(paths: AppPaths) { store = JSONStore(url: paths.file("usage.json")); doc = store.load(default: Doc()) }

    static func monthKey(_ d: Date) -> String { let f = DateFormatter(); f.dateFormat = "yyyy-MM"; return f.string(from: d) }

    public var limitUSD: Double { get { lock.lock(); defer { lock.unlock() }; return doc.limitUSD }
        set { lock.lock(); doc.limitUSD = newValue; try? store.save(doc); lock.unlock() } }

    public func record(_ r: ModelReply, at: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        let k = Self.monthKey(at)
        if let i = doc.months.firstIndex(where: { $0.key == k }) {
            doc.months[i].tokensIn += r.tokensIn; doc.months[i].tokensOut += r.tokensOut; doc.months[i].calls += 1
        } else { doc.months.append(Month(key: k, tokensIn: r.tokensIn, tokensOut: r.tokensOut, calls: 1)) }
        try? store.save(doc)
    }

    public func current(at: Date = Date()) -> Month {
        lock.lock(); defer { lock.unlock() }
        return doc.months.first { $0.key == Self.monthKey(at) } ?? Month(key: Self.monthKey(at), tokensIn: 0, tokensOut: 0, calls: 0)
    }

    public func estimatedUSD(model: String = "gpt-5-mini", at: Date = Date()) -> Double {
        let m = current(at: at); let p = Self.price[model] ?? (1.25, 10.0)
        return Double(m.tokensIn) / 1e6 * p.0 + Double(m.tokensOut) / 1e6 * p.1
    }

    public func allows(model: String = "gpt-5-mini", at: Date = Date()) -> Bool { estimatedUSD(model: model, at: at) < limitUSD }
}

/// Wraps a provider with budget enforcement and accounting.
public struct MeteredProvider: ReasoningProvider {
    public let inner: ReasoningProvider; public let ledger: UsageLedger
    public var name: String { inner.name }
    public init(inner: ReasoningProvider, ledger: UsageLedger) { self.inner = inner; self.ledger = ledger }
    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard ledger.allows() else { throw ProviderError.budgetExceeded }
        let r = try await inner.complete(system: system, user: user, effort: effort)
        ledger.record(r); return r
    }
}
