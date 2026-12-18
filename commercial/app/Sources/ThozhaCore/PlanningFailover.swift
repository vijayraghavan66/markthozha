import Foundation

/// Provider-independent planning: a Gemini 429/outage must not make computer
/// tasks unusable when the user has another *supported, already-authenticated*
/// engine (e.g. their own Codex CLI login, driven only through `codex exec`).
///
/// Rules:
/// - Bounded: each `complete` call tries the chain in order, at most once each.
/// - Only transient/availability failures fall through (429, 5xx, network,
///   timeouts, unavailable model, missing key). Budget caps and malformed
///   replies never silently switch engines.
/// - Cancellation propagates immediately.
/// - The engine that actually served the reply is recorded so diagnostics and
///   the UI report it truthfully.
public final class PlanningFailoverProvider: ReasoningProvider, @unchecked Sendable {
    public enum Disposition: Equatable, Sendable { case failover, stop }

    public let chain: [ReasoningProvider]
    private let lock = NSLock()
    private var _servedBy: String?
    private var _notes: [String] = []

    public init(chain: [ReasoningProvider]) { precondition(!chain.isEmpty); self.chain = chain }

    public var name: String { chain[0].name }
    public var modelIdentifier: String { chain[0].modelIdentifier }
    public var servedBy: String? { lock.lock(); defer { lock.unlock() }; return _servedBy }
    public var notes: [String] { lock.lock(); defer { lock.unlock() }; return _notes }

    public static func classify(_ error: Error) -> Disposition {
        if error is CancellationError { return .stop }
        if let p = error as? ProviderError {
            switch p {
            case .rateLimited, .missingKey: return .failover
            case .budgetExceeded, .malformed: return .stop
            case .http(let code, _):
                // 0/negative: transport or CLI failure; 404: model unavailable.
                return (code == 429 || code >= 500 || code <= 0 || code == 404 || code == 408) ? .failover : .stop
            }
        }
        if let u = error as? URLError {
            return u.code == .cancelled ? .stop : .failover
        }
        return .stop
    }

    public func complete(system: String, user: String, effort: String) async throws -> ModelReply {
        var lastError: Error = ProviderError.missingKey("planning engine")
        for (i, p) in chain.enumerated() {
            try Task.checkCancellation()
            do {
                let r = try await p.complete(system: system, user: user, effort: effort)
                lock.lock(); _servedBy = p.name; lock.unlock()
                return r
            } catch {
                lastError = error
                let disposition = Self.classify(error)
                lock.lock(); _notes.append("\(p.name): \(Redactor.redact(String(describing: error)).prefix(160))"); lock.unlock()
                guard disposition == .failover, i < chain.count - 1 else { throw error }
            }
        }
        throw lastError
    }
}

/// Builds the planning chain from what the user actually has configured.
public enum PlanningRoute {
    /// - gemini: nil when Gemini is not allowed/configured.
    /// - codex: nil unless the Codex CLI is installed *and* its own status
    ///   command confirmed sign-in this session, and the edition permits CLIs.
    /// - apiFallback: an explicitly enabled API secondary.
    public static func chain(gemini: ReasoningProvider?, codex: ReasoningProvider?,
                             apiFallback: ReasoningProvider?) -> [ReasoningProvider] {
        [gemini, apiFallback, codex].compactMap { $0 }
    }
}
