import Foundation

/// Spec F-REL. Provider rate-limit handling, circuit breaking and diagnostics.
/// Shared by every HTTP provider so retry behaviour is uniform and observable.
public final class ProviderHealth: @unchecked Sendable {
    public struct Snapshot: Codable, Equatable, Sendable {
        public var calls = 0, successes = 0, rateLimited = 0, serverErrors = 0, clientErrors = 0, retries = 0
        public var lastStatus = 0
        public var openUntil: Date?
        public var lastLatencyMs = 0
    }
    private var snaps: [String: Snapshot] = [:]
    private let lock = NSLock()
    public var failureThreshold = 4          // consecutive 429/5xx before opening the circuit
    public var cooldown: TimeInterval = 30
    private var consecutive: [String: Int] = [:]
    public static let shared = ProviderHealth()
    public init() {}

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
            health.record(provider, status: code, latencyMs: ms, retry: attempt > 0)
            if code == 429 || code >= 500 {
                if attempt == maxAttempts - 1 || health.blockedUntil(provider) != nil {
                    throw code == 429 ? ProviderError.rateLimited : ProviderError.http(code, "server")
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
