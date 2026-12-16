import Foundation

/// Spec F-PROV. Provider-independent reasoning interface, BYOK, usage accounting.
public struct ModelReply: Sendable { public var text: String; public var tokensIn: Int; public var tokensOut: Int
    public init(text: String, tokensIn: Int, tokensOut: Int) { self.text = text; self.tokensIn = tokensIn; self.tokensOut = tokensOut } }

public protocol ReasoningProvider: Sendable {
    var name: String { get }
    var modelIdentifier: String { get }
    func complete(system: String, user: String, effort: String) async throws -> ModelReply
}

public extension ReasoningProvider {
    var modelIdentifier: String { "unspecified" }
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
    public var modelIdentifier: String { model }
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
        return try Self.parse(try await ProviderHTTP.send(req, provider: name, session: session))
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
    if (try? EgressGuard.check(req.url)) == nil { return "Offline mode: not checked" }
    guard let (_, resp) = try? await session.data(for: req) else { return "Network unavailable" }
    let c = (resp as? HTTPURLResponse)?.statusCode ?? 0
    return c == 200 ? nil : (c == 401 ? "Key rejected by OpenAI" : "OpenAI returned HTTP \(c)")
}

/// Usage ledger with spending limit, persisted per month.
public final class UsageLedger: @unchecked Sendable {
    /// `measuredCalls` and `estimatedCalls` are optional so ledgers written before
    /// Live metering still decode. A legacy call without a source is treated as
    /// measured, because token counts came from the provider's usage metadata.
    public struct Month: Codable, Equatable {
        public var key: String; public var tokensIn: Int; public var tokensOut: Int; public var calls: Int
        public var measuredCalls: Int?; public var estimatedCalls: Int?; public var liveCalls: Int?
        public var measured: Int { measuredCalls ?? calls }
        public var estimated: Int { estimatedCalls ?? 0 }
        public var live: Int { liveCalls ?? 0 }
    }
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
            if doc.months[i].measuredCalls == nil { doc.months[i].measuredCalls = doc.months[i].calls }
            if doc.months[i].estimatedCalls == nil { doc.months[i].estimatedCalls = 0 }
            doc.months[i].tokensIn += max(0, r.tokensIn); doc.months[i].tokensOut += max(0, r.tokensOut)
            doc.months[i].calls += 1
            if r.tokensIn + r.tokensOut > 0 { doc.months[i].measuredCalls? += 1 }
            else { doc.months[i].estimatedCalls? += 1 }
        } else {
            doc.months.append(Month(key: k, tokensIn: max(0, r.tokensIn), tokensOut: max(0, r.tokensOut), calls: 1,
                                    measuredCalls: r.tokensIn + r.tokensOut > 0 ? 1 : 0,
                                    estimatedCalls: r.tokensIn + r.tokensOut > 0 ? 0 : 1, liveCalls: 0))
        }
        try? store.save(doc)
    }

    /// Records provider-reported Live usage. Never treated as an estimate.
    public func recordLiveMeasured(tokensIn: Int, tokensOut: Int, at: Date = Date()) {
        recordLive(tokensIn: tokensIn, tokensOut: tokensOut, estimated: false, at: at)
    }

    /// Records an estimate only when the provider sent no usable usage metadata.
    /// The source is persisted so the UI and exports can distinguish it.
    public func recordLiveEstimated(tokensIn: Int, tokensOut: Int, at: Date = Date()) {
        recordLive(tokensIn: tokensIn, tokensOut: tokensOut, estimated: true, at: at)
    }

    private func recordLive(tokensIn: Int, tokensOut: Int, estimated: Bool, at: Date) {
        lock.lock(); defer { lock.unlock() }
        let k = Self.monthKey(at)
        let i = doc.months.firstIndex(where: { $0.key == k }) ?? {
            doc.months.append(Month(key: k, tokensIn: 0, tokensOut: 0, calls: 0,
                                    measuredCalls: 0, estimatedCalls: 0, liveCalls: 0))
            return doc.months.count - 1
        }()
        if doc.months[i].measuredCalls == nil { doc.months[i].measuredCalls = doc.months[i].calls }
        if doc.months[i].estimatedCalls == nil { doc.months[i].estimatedCalls = 0 }
        if doc.months[i].liveCalls == nil { doc.months[i].liveCalls = 0 }
        doc.months[i].tokensIn += max(0, tokensIn); doc.months[i].tokensOut += max(0, tokensOut)
        doc.months[i].calls += 1
        doc.months[i].liveCalls? += 1
        if estimated { doc.months[i].estimatedCalls? += 1 } else { doc.months[i].measuredCalls? += 1 }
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
    public var modelIdentifier: String { inner.modelIdentifier }
    public init(inner: ReasoningProvider, ledger: UsageLedger) { self.inner = inner; self.ledger = ledger }
    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        guard ledger.allows() else { throw ProviderError.budgetExceeded }
        let r = try await inner.complete(system: system, user: user, effort: effort)
        ledger.record(r); return r
    }
}


/// Tracks provider-reported Live usage across turns. Gemini may report a running
/// session total or reset counters for a new turn; both are handled without
/// dropping the second variant or double-counting the first.
public struct LiveUsageAccumulator: Sendable {
    public private(set) var reportedIn = 0
    public private(set) var reportedOut = 0
    public private(set) var measuredIn = 0
    public private(set) var measuredOut = 0
    public init() {}

    /// Returns the new tokens to record, or nil when the report adds nothing.
    public mutating func consume(_ usage: LiveSession.Usage) -> (tokensIn: Int, tokensOut: Int)? {
        let input = max(0, usage.promptTokens)
        let output = max(0, usage.responseTokens)
        guard input + output > 0 else { return nil }
        let reset = input < reportedIn || output < reportedOut
        let dIn = reset ? input : input - reportedIn
        let dOut = reset ? output : output - reportedOut
        reportedIn = input; reportedOut = output
        guard dIn + dOut > 0 else { return nil }
        measuredIn += dIn; measuredOut += dOut
        return (dIn, dOut)
    }
}

/// Token estimate used only when a Live session ends without any provider
/// usage metadata. Audio is counted at 25 tokens/second and text at 4 chars/token.
public enum LiveUsageEstimate {
    public static func tokens(inputAudioSeconds: Double, inputCharacters: Int,
                              outputAudioSeconds: Double, outputCharacters: Int) -> (tokensIn: Int, tokensOut: Int) {
        func value(_ seconds: Double, _ chars: Int) -> Int {
            let audio = max(0, seconds) * 25
            let text = Double(max(0, chars)) / 4
            return max(0, Int((audio + text).rounded(.up)))
        }
        return (value(inputAudioSeconds, inputCharacters), value(outputAudioSeconds, outputCharacters))
    }
}
