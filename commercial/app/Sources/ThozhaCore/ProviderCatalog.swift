import Foundation

// MARK: - Failure classification

/// Why a provider call failed, in terms the user and the router can act on.
public enum ProviderFailureKind: String, Codable, Equatable, Sendable, CaseIterable, Error {
    case modelUnavailable      // 404 / "model not found"
    case rateLimited           // transient 429
    case quotaExhausted        // daily / project quota
    case missingCredentials
    case credentialRejected
    case accessDenied
    case serverError
    case network
    case notConfigured         // e.g. no local model installed
    case other

    public static func classify(_ error: Error) -> ProviderFailureKind {
        if let p = error as? ProviderError {
            switch p {
            case .missingKey: return .missingCredentials
            case .rateLimited: return .rateLimited
            case .budgetExceeded: return .quotaExhausted
            case .malformed: return .other
            case .http(let code, let detail): return classify(status: code, body: detail)
            }
        }
        if error is URLError { return .network }
        return classify(text: String(describing: error))
    }

    public static func classify(status: Int, body: String) -> ProviderFailureKind {
        let b = body.lowercased()
        switch status {
        case 404: return .modelUnavailable
        case 400 where b.contains("model") && (b.contains("not found") || b.contains("not supported")): return .modelUnavailable
        case 400 where b.contains("api key not valid"): return .credentialRejected
        case 401: return .credentialRejected
        case 403: return .accessDenied
        case 429 where b.contains("quota") || b.contains("exhausted") || b.contains("per day"): return .quotaExhausted
        case 429: return .rateLimited
        case 500...: return .serverError
        case ...0: return .network
        default: return .other
        }
    }

    /// Classifies a free-text failure summary (e.g. one returned by the shared Rust core).
    public static func classify(text: String) -> ProviderFailureKind {
        let t = text.lowercased()
        if t.contains("404") || t.contains("model_unavailable") || t.contains("not found for api version") { return .modelUnavailable }
        if t.contains("quota_exhausted") || (t.contains("429") && t.contains("quota")) { return .quotaExhausted }
        if t.contains("429") || t.contains("rate_limited") || t.contains("rate limited") { return .rateLimited }
        if t.contains("missing_credentials") || t.contains("no gemini key") || t.contains("api key not configured") || t.contains("no openai key") { return .missingCredentials }
        if t.contains("credential_rejected") || t.contains("401") { return .credentialRejected }
        if t.contains("not_configured") || t.contains("no local model") { return .notConfigured }
        if t.contains("network") || t.contains("timed out") || t.contains("connection") { return .network }
        if t.contains("server_error") || t.contains("http 5") { return .serverError }
        return .other
    }

    /// One short, truthful, user-facing sentence with the recovery path.
    public var userMessage: String {
        switch self {
        case .modelUnavailable: "The configured model isn't available to this API key; Thozha will use another discovered model."
        case .rateLimited: "The provider is rate-limiting requests; Thozha backs off and retries later."
        case .quotaExhausted: "The provider's quota is exhausted; it will be skipped until the quota resets."
        case .missingCredentials: "No API key is configured for this provider."
        case .credentialRejected: "The provider rejected the API key."
        case .accessDenied: "The API key's project doesn't have access to this API."
        case .serverError: "The provider is having server problems."
        case .network: "The provider couldn't be reached."
        case .notConfigured: "This provider isn't set up (for example, no local model is installed)."
        case .other: "The provider request failed."
        }
    }

    /// How long a capability stays marked unavailable after this failure.
    public var cooldown: TimeInterval {
        switch self {
        case .rateLimited: 30
        case .serverError, .network: 20
        case .quotaExhausted: 3600
        case .modelUnavailable: 6 * 3600
        case .missingCredentials, .credentialRejected, .accessDenied, .notConfigured: .infinity
        case .other: 10
        }
    }
}

// MARK: - Capability health

/// Independent health for each capability, so a planner 404 never makes voice look broken
/// (and a working voice session never hides a broken planner).
public enum ProviderCapability: String, Codable, CaseIterable, Sendable {
    case voice, planning, execution, localModel
    public var displayName: String {
        switch self {
        case .voice: "Conversational voice"
        case .planning: "Task planning"
        case .execution: "Computer execution"
        case .localModel: "Offline local model"
        }
    }
}

public struct CapabilityStatus: Codable, Equatable, Sendable {
    public enum State: String, Codable, Sendable { case available, degraded, unavailable, unknown }
    public var state: State = .unknown
    public var provider: String?
    public var model: String?
    public var failure: ProviderFailureKind?
    public var detail: String = "Not checked yet."
    public var updatedAt: Date?
    public var unavailableUntil: Date?
    public init() {}
}

public final class CapabilityHealth: @unchecked Sendable {
    public static let shared = CapabilityHealth()
    private let lock = NSLock()
    private var statuses: [ProviderCapability: CapabilityStatus] = [:]
    /// Called on any change (from any thread); the app hops to the main actor itself.
    public var onChange: (@Sendable () -> Void)?
    public init() {}

    public func status(_ c: ProviderCapability, now: Date = Date()) -> CapabilityStatus {
        lock.lock(); defer { lock.unlock() }
        var s = statuses[c] ?? CapabilityStatus()
        // A cooled-down failure becomes "unknown" again rather than staying red forever.
        if s.state == .unavailable, let until = s.unavailableUntil, until <= now { s.state = .unknown; s.detail = "Retrying after earlier failure." }
        return s
    }
    public var all: [ProviderCapability: CapabilityStatus] {
        Dictionary(uniqueKeysWithValues: ProviderCapability.allCases.map { ($0, status($0)) })
    }
    public func isUsable(_ c: ProviderCapability, now: Date = Date()) -> Bool { status(c, now: now).state != .unavailable }

    public func success(_ c: ProviderCapability, provider: String?, model: String?, detail: String? = nil, now: Date = Date()) {
        update(c) { s in
            s.state = .available; s.provider = provider; s.model = model; s.failure = nil
            s.detail = detail ?? "Working."; s.updatedAt = now; s.unavailableUntil = nil
        }
    }
    public func degraded(_ c: ProviderCapability, provider: String?, model: String?, detail: String, now: Date = Date()) {
        update(c) { s in
            s.state = .degraded; s.provider = provider; s.model = model; s.detail = detail; s.updatedAt = now
        }
    }
    public func failure(_ c: ProviderCapability, kind: ProviderFailureKind, provider: String?, model: String? = nil,
                        detail: String? = nil, now: Date = Date()) {
        update(c) { s in
            s.state = .unavailable; s.provider = provider; s.model = model; s.failure = kind
            s.detail = detail ?? kind.userMessage; s.updatedAt = now
            s.unavailableUntil = kind.cooldown.isFinite ? now.addingTimeInterval(kind.cooldown) : nil
        }
    }
    public func reset() { lock.lock(); statuses = [:]; lock.unlock(); onChange?() }

    private func update(_ c: ProviderCapability, _ f: (inout CapabilityStatus) -> Void) {
        lock.lock(); var s = statuses[c] ?? CapabilityStatus(); f(&s); statuses[c] = s; let cb = onChange; lock.unlock()
        cb?()
    }
}

// MARK: - Gemini model discovery

/// Discovers which Gemini models this API key can actually use, via the free `models.list`
/// endpoint (metadata only; no inference, no charge). Replaces trusting hard-coded identifiers.
public struct GeminiModelInfo: Codable, Equatable, Sendable {
    public var id: String               // without the "models/" prefix
    public var displayName: String
    public var methods: [String]
    public var supportsGenerate: Bool { methods.contains("generateContent") }
    public var supportsLive: Bool { methods.contains("bidiGenerateContent") }
}

public final class GeminiModelCatalog: @unchecked Sendable {
    public static let shared = GeminiModelCatalog()
    private let lock = NSLock()
    private var models: [GeminiModelInfo] = []
    private var unavailable: Set<String> = []
    public private(set) var discoveredAt: Date?
    public init() {}

    public var all: [GeminiModelInfo] { lock.lock(); defer { lock.unlock() }; return models }
    public var hasDiscovery: Bool { lock.lock(); defer { lock.unlock() }; return !models.isEmpty }

    public func set(_ m: [GeminiModelInfo], now: Date = Date()) {
        lock.lock(); models = m; unavailable = []; discoveredAt = now; lock.unlock()
    }
    /// Marks a model as unusable for this key after a 404 so it isn't retried every request.
    public func markUnavailable(_ id: String) { lock.lock(); unavailable.insert(Self.strip(id)); lock.unlock() }

    /// True when discovery ran and did not list `id`, or the model 404'd this session.
    public func isKnownUnavailable(_ id: String) -> Bool {
        let id = Self.strip(id)
        lock.lock(); defer { lock.unlock() }
        if unavailable.contains(id) { return true }
        return !models.isEmpty && !models.contains { $0.id == id && $0.supportsGenerate }
    }

    /// Text-planning models ranked fast/cheap first. Excludes audio, live, image, TTS and embedding models.
    public var planningModels: [String] {
        lock.lock(); let snapshot = models; let bad = unavailable; lock.unlock()
        return Self.rankPlanning(snapshot).filter { !bad.contains($0) }
    }
    public var liveModels: [String] {
        lock.lock(); defer { lock.unlock() }
        return models.filter(\.supportsLive).map(\.id)
    }

    static func strip(_ id: String) -> String { id.hasPrefix("models/") ? String(id.dropFirst(7)) : id }

    public static func rankPlanning(_ models: [GeminiModelInfo]) -> [String] {
        let excluded = ["audio", "live", "tts", "image", "embedding", "aqa", "vision", "learnlm", "gemma", "robotics", "computer-use"]
        let usable = models.filter { m in
            m.supportsGenerate && m.id.hasPrefix("gemini") && !excluded.contains { m.id.contains($0) }
        }
        func score(_ id: String) -> Int {
            var s = 0
            if id.contains("flash-lite") { s += 300 } else if id.contains("flash") { s += 200 } else if id.contains("pro") { s += 50 }
            if id.hasSuffix("-latest") { s += 40 }
            if id.contains("preview") || id.contains("exp") { s -= 60 }
            // Prefer newer generations: parse "gemini-<major>.<minor>".
            if let r = id.range(of: #"gemini-(\d+)(?:\.(\d+))?"#, options: .regularExpression) {
                let nums = id[r].dropFirst(7).split(separator: ".").compactMap { Int($0.prefix { $0.isNumber }) }
                s += (nums.first ?? 0) * 10 + (nums.dropFirst().first ?? 0)
            }
            return s
        }
        return usable.map(\.id).sorted { score($0) == score($1) ? $0 < $1 : score($0) > score($1) }
    }

    public static func parse(_ data: Data) -> (models: [GeminiModelInfo], nextPage: String?) {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ([], nil) }
        let list = (obj["models"] as? [[String: Any]] ?? []).compactMap { m -> GeminiModelInfo? in
            guard let name = m["name"] as? String else { return nil }
            return GeminiModelInfo(id: strip(name), displayName: m["displayName"] as? String ?? strip(name),
                                   methods: m["supportedGenerationMethods"] as? [String] ?? [])
        }
        return (list, obj["nextPageToken"] as? String)
    }

    /// Lists models for this key. Returns nil when discovery couldn't run (offline, rejected key).
    @discardableResult
    public func discover(key rawKey: String?, session: URLSession = .shared) async -> Result<[GeminiModelInfo], ProviderFailureKind> {
        guard let key = rawKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty else { return .failure(.missingCredentials) }
        var all: [GeminiModelInfo] = []
        var token: String?
        for _ in 0..<5 {
            var comps = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            comps.queryItems = [URLQueryItem(name: "pageSize", value: "200")] + (token.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            var req = URLRequest(url: comps.url!, timeoutInterval: 15)
            req.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            if (try? EgressGuard.check(req.url)) == nil { return .failure(.network) }
            guard let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse else { return .failure(.network) }
            guard http.statusCode == 200 else {
                return .failure(ProviderFailureKind.classify(status: http.statusCode, body: String(data: data.prefix(400), encoding: .utf8) ?? ""))
            }
            let page = Self.parse(data)
            all += page.models
            guard let next = page.nextPage, !next.isEmpty else { break }
            token = next
        }
        guard !all.isEmpty else { return .failure(.other) }
        set(all)
        return .success(all)
    }
}

// MARK: - Local deterministic answers

/// Answers that never need a cloud planner: plain arithmetic is computed locally and exactly.
public enum LocalDeterministicAnswer {
    /// "what is 24 × 17", "calculate 10+5*3", "15% of 80". Nil when not a pure calculation request
    /// (e.g. "calculate … in Calculator and save it" stays an objective).
    public static func answer(_ text: String) -> String? {
        let t = text.lowercased()
        if t.range(of: #"\b(?:in|using|on)\s+(?:the\s+)?calculator\b"#, options: .regularExpression) != nil { return nil }
        if let pct = percentOf(t) { return pct }
        guard ArithmeticObjective.isStandaloneRequest(text), let a = ArithmeticObjective.parse(text) else { return nil }
        let v = a.expected
        guard v.isFinite else { return nil }
        return format(v)
    }

    static func percentOf(_ t: String) -> String? {
        let pattern = #"(\d+(?:\.\d+)?)\s*(?:%|percent)\s*of\s*(\d+(?:\.\d+)?)"#
        guard let r = t.range(of: pattern, options: .regularExpression) else { return nil }
        let nums = t[r].split(whereSeparator: { !"0123456789.".contains($0) }).compactMap { Double($0) }
        guard nums.count == 2 else { return nil }
        return format(nums[0] / 100 * nums[1])
    }

    public static func format(_ v: Double) -> String {
        if v == v.rounded(), abs(v) < 1e15 { return String(Int64(v)) }
        return String(format: "%.10g", v)
    }
}
