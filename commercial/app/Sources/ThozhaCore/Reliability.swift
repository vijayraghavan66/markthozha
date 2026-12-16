import Foundation

/// FIFO-bounded identifiers for suppressing duplicate asynchronous tool events.
/// Evicting the oldest ID keeps long-lived voice sessions bounded without the
/// duplicate window disappearing wholesale at an arbitrary set size.
public struct BoundedIdentifierCache: Sendable {
    private var order: [String] = []
    private var identifiers: Set<String> = []
    private let capacity: Int

    public init(capacity: Int = 512) {
        self.capacity = max(1, capacity)
    }

    public var count: Int { identifiers.count }
    public func contains(_ identifier: String) -> Bool { identifiers.contains(identifier) }

    @discardableResult
    public mutating func insert(_ identifier: String) -> Bool {
        guard !identifier.isEmpty, identifiers.insert(identifier).inserted else { return false }
        order.append(identifier)
        if order.count > capacity {
            let evicted = order.removeFirst()
            identifiers.remove(evicted)
        }
        return true
    }

    public mutating func removeAll() {
        order.removeAll(keepingCapacity: true)
        identifiers.removeAll(keepingCapacity: true)
    }
}

public enum RateLimitKind: String, Codable, Equatable, Sendable {
    case rpm, tpm, daily, unknown
}

/// Spec F-REL. Provider rate-limit handling, circuit breaking and diagnostics.
/// Shared by every HTTP provider so retry behaviour is uniform and observable.
public final class ProviderHealth: @unchecked Sendable {
    public typealias Availability = (available: Bool, healthyModel: String?, retryAfterSeconds: Int?, kind: RateLimitKind?)
    public struct Snapshot: Codable, Equatable, Sendable {
        public var calls = 0, successes = 0, rateLimited = 0, serverErrors = 0, clientErrors = 0, retries = 0
        public var lastStatus = 0
        public var openUntil: Date?
        public var lastLatencyMs = 0
        public var lastRateLimitKind: RateLimitKind?
        public var lastRateLimitDetail: String?
    }
    private var snaps: [String: Snapshot] = [:]
    private let lock = NSLock()
    private var persistence: JSONStore<[String: Snapshot]>?
    public var failureThreshold = 4          // consecutive 429/5xx before opening the circuit
    public var cooldown: TimeInterval = 30
    private var consecutive: [String: Int] = [:]
    public static let shared = ProviderHealth()
    public init() {}

    /// Restores quota/circuit cooldowns for the normal Preview process. Only
    /// redacted per-provider/model health snapshots are persisted, never keys or
    /// request payloads. Offline fixtures can use an unconfigured instance.
    public func configurePersistence(url: URL) {
        lock.lock(); defer { lock.unlock() }
        let store = JSONStore<[String: Snapshot]>(url: url)
        snaps = store.load(default: [:])
        persistence = store
    }

    private func persistLocked() { try? persistence?.save(snaps) }

    public func snapshot(_ p: String) -> Snapshot { lock.lock(); defer { lock.unlock() }; return snaps[p] ?? Snapshot() }
    public var all: [String: Snapshot] { lock.lock(); defer { lock.unlock() }; return snaps }

    /// Non-nil while the circuit is open: callers must not hit the provider.
    public func blockedUntil(_ p: String, now: Date = Date()) -> Date? {
        lock.lock(); defer { lock.unlock() }
        guard let u = snaps[p]?.openUntil, u > now else { return nil }
        return u
    }

    public func record(_ p: String, status: Int, latencyMs: Int, retry: Bool, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var s = snaps[p] ?? Snapshot()
        let hadCooldown = s.openUntil != nil
        s.calls += 1; s.lastStatus = status; s.lastLatencyMs = latencyMs
        if retry { s.retries += 1 }
        switch status {
        case 200..<300: s.successes += 1; consecutive[p] = 0; s.openUntil = nil
        case 429: s.rateLimited += 1; consecutive[p, default: 0] += 1
        case 500...: s.serverErrors += 1; consecutive[p, default: 0] += 1
        default: s.clientErrors += 1
        }
        if consecutive[p, default: 0] >= failureThreshold { s.openUntil = now.addingTimeInterval(cooldown); consecutive[p] = 0 }
        snaps[p] = s
        if status == 429 || status >= 500 || (200..<300).contains(status) && hadCooldown { persistLocked() }
    }

    public static func healthKey(provider: String, model: String?) -> String {
        guard let model = model?.trimmingCharacters(in: .whitespacesAndNewlines), !model.isEmpty else { return provider }
        return "\(provider):\(model)"
    }

    public func availability(provider: String, models: [String], now: Date = Date()) -> Availability {
        lock.lock(); defer { lock.unlock() }
        let candidates = models.isEmpty ? [provider] : models.map { Self.healthKey(provider: provider, model: $0) }
        var earliestRetry: Date?
        var lastKind: RateLimitKind?
        for (idx, key) in candidates.enumerated() {
            let snap = snaps[key]
            if let open = snap?.openUntil, open > now {
                if earliestRetry == nil || open < earliestRetry! {
                    earliestRetry = open
                    lastKind = snap?.lastRateLimitKind
                }
                continue
            }
            return (true, models.isEmpty ? nil : models[idx], nil, nil)
        }
        let secs = earliestRetry.map { max(1, Int(ceil($0.timeIntervalSince(now)))) }
        return (false, nil, secs, lastKind)
    }

    public func recordRateLimit(_ p: String, kind: RateLimitKind, retryAfter: TimeInterval?, detail: String, latencyMs: Int, retry: Bool, now: Date = Date()) {
        lock.lock(); defer { lock.unlock() }
        var s = snaps[p] ?? Snapshot()
        s.calls += 1; s.lastStatus = 429; s.lastLatencyMs = latencyMs
        if retry { s.retries += 1 }
        s.rateLimited += 1
        s.lastRateLimitKind = kind
        s.lastRateLimitDetail = String(detail.prefix(200))
        consecutive[p, default: 0] += 1
        if kind == .daily {
            s.openUntil = now.addingTimeInterval(max(retryAfter ?? 3600, 3600))
            consecutive[p] = 0
        } else if let ra = retryAfter, ra > 10 {
            s.openUntil = now.addingTimeInterval(min(ra, 180))
            consecutive[p] = 0
        } else if consecutive[p, default: 0] >= failureThreshold {
            let backoff = retryAfter.map { min(max($0, cooldown), 120) } ?? cooldown
            s.openUntil = now.addingTimeInterval(backoff)
            consecutive[p] = 0
        }
        snaps[p] = s
        persistLocked()
    }

    public static func classify429(headers: [AnyHashable: Any], body: Data, now: Date = Date()) -> (kind: RateLimitKind, retryAfter: TimeInterval?, detail: String) {
        var retrySecs: TimeInterval?
        var headerMap: [String: String] = [:]
        for (k, v) in headers {
            headerMap[String(describing: k).lowercased()] = String(describing: v)
        }
        if let msStr = headerMap["retry-after-ms"], let ms = Double(msStr.trimmingCharacters(in: .whitespaces)) {
            retrySecs = min(max(ms / 1000.0, 0), 3600)
        } else if let ra = headerMap["retry-after"]?.trimmingCharacters(in: .whitespaces), !ra.isEmpty {
            if let secs = Double(ra) { retrySecs = min(max(secs, 0), 3600) }
            else {
                let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
                if let d = f.date(from: ra) { retrySecs = min(max(d.timeIntervalSince(now), 0), 3600) }
            }
        }
        let bodyText = String(data: body.prefix(1500), encoding: .utf8) ?? ""
        let lower = bodyText.lowercased()
        let kind: RateLimitKind
        if lower.contains("per_day") || lower.contains("per day") || lower.contains("daily") || lower.contains("rpd") || lower.contains("tpd") {
            kind = .daily
        } else if lower.contains("tokens per minute") || lower.contains("tpm") || lower.contains("token") || headerMap["x-ratelimit-remaining-tokens"] == "0" {
            kind = .tpm
        } else if lower.contains("requests per minute") || lower.contains("rpm") || lower.contains("resource_exhausted") || headerMap["x-ratelimit-remaining-requests"] == "0" {
            kind = .rpm
        } else {
            kind = .unknown
        }
        return (kind, retrySecs, Redactor.redact(bodyText))
    }

    /// Delay before retry `attempt` (0-based). Honours Retry-After (seconds or
    /// HTTP date), else exponential backoff with jitter, capped.
    public static func retryDelay(attempt: Int, retryAfter: String?, now: Date = Date(), jitter: Double = Double.random(in: 0...0.25)) -> TimeInterval {
        if let ra = retryAfter?.trimmingCharacters(in: .whitespaces), !ra.isEmpty {
            if let secs = Double(ra) { return min(max(secs, 0), 60) }
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
            if let d = f.date(from: ra) { return min(max(d.timeIntervalSince(now), 0), 60) }
        }
        let base = 0.8 * pow(2, Double(attempt))
        return min(base * (1 + jitter), 20)
    }
}

/// Executes a provider HTTP request with uniform retry, circuit breaker and
/// health accounting. Never logs request bodies or credentials.
public enum ProviderHTTP {
    public static func send(_ req: URLRequest, provider: String, session: URLSession,
                            health: ProviderHealth = .shared, maxAttempts: Int = 3,
                            sleep: @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) async throws -> Data {
        try EgressGuard.check(req.url)
        if let until = health.blockedUntil(provider) {
            let remaining = until.timeIntervalSinceNow
            if remaining > 0 && remaining <= 10.0 {
                try await sleep(remaining + 0.1)
            } else if remaining > 10.0 {
                throw ProviderError.rateLimited
            }
        }
        for attempt in 0..<maxAttempts {
            let t0 = Date()
            let (data, resp) = try await session.data(for: req)
            let http = resp as? HTTPURLResponse
            let code = http?.statusCode ?? 0
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if code == 429 {
                let info = ProviderHealth.classify429(headers: http?.allHeaderFields ?? [:], body: data)
                health.recordRateLimit(provider, kind: info.kind, retryAfter: info.retryAfter, detail: info.detail, latencyMs: ms, retry: attempt > 0)
                if info.kind == .daily || attempt == maxAttempts - 1 || health.blockedUntil(provider) != nil {
                    throw ProviderError.rateLimited
                }
                let waitSecs = info.retryAfter.map { min(max($0, 0), 20) } ?? ProviderHealth.retryDelay(attempt: attempt, retryAfter: nil)
                try await sleep(waitSecs)
                continue
            }
            health.record(provider, status: code, latencyMs: ms, retry: attempt > 0)
            if code >= 500 {
                if attempt == maxAttempts - 1 || health.blockedUntil(provider) != nil {
                    throw ProviderError.http(code, "server")
                }
                try await sleep(ProviderHealth.retryDelay(attempt: attempt, retryAfter: http?.value(forHTTPHeaderField: "Retry-After")))
                continue
            }
            guard code == 200 else { throw ProviderError.http(code, String(data: data.prefix(200), encoding: .utf8) ?? "") }
            return data
        }
        throw ProviderError.malformed
    }
}
