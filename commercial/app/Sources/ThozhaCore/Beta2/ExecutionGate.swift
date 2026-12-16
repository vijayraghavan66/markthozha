import Foundation

/// Activity-log entry written for every gated action, allowed or not. Contains no field values.
public struct ActivityEntry: Codable, Equatable, Sendable {
    public var at: Date
    public var taskID: String?
    public var engine: ExecutionEngine
    public var verb: String
    public var target: String
    public var app: String
    public var outcome: String
    public init(at: Date, taskID: String?, engine: ExecutionEngine, verb: String, target: String, app: String, outcome: String) {
        self.at = at; self.taskID = taskID; self.engine = engine; self.verb = verb; self.target = target; self.app = app; self.outcome = outcome
    }
}

/// Thread-safe bounded activity log, persisted as JSON lines under the app data directory.
public final class ActivityLog: @unchecked Sendable {
    private let url: URL?
    private let lock = NSLock()
    private var entries: [ActivityEntry] = []
    private let limit: Int
    public init(url: URL?, limit: Int = 2_000) {
        self.url = url; self.limit = limit
        if let url, let text = try? String(contentsOf: url, encoding: .utf8) {
            let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
            entries = text.split(separator: "\n").compactMap { try? dec.decode(ActivityEntry.self, from: Data($0.utf8)) }
            entries = Array(entries.suffix(limit))
        }
    }
    public var all: [ActivityEntry] { lock.lock(); defer { lock.unlock() }; return entries }
    public func append(_ e: ActivityEntry) {
        var safe = e
        safe.target = Redactor.redact(String(e.target.prefix(120)))
        lock.lock(); defer { lock.unlock() }
        entries.append(safe)
        if entries.count > limit { entries.removeFirst(entries.count - limit) }
        guard let url else { return }
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601
        let text = entries.compactMap { try? enc.encode($0) }.compactMap { String(data: $0, encoding: .utf8) }.joined(separator: "\n")
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: url, options: [.atomic, .completeFileProtection])
    }
    public func clear() { lock.lock(); entries = []; lock.unlock(); if let url { try? FileManager.default.removeItem(at: url) } }
}

/// Global emergency stop. Once engaged, every gate denies until the user explicitly releases it.
public final class EmergencyStop: @unchecked Sendable {
    public static let shared = EmergencyStop()
    private let lock = NSLock()
    private var engaged = false
    private var generation = 0
    public init() {}
    public var isEngaged: Bool { lock.lock(); defer { lock.unlock() }; return engaged }
    /// Incremented on every engage so long-running loops can detect a stop that happened mid-step.
    public var stopGeneration: Int { lock.lock(); defer { lock.unlock() }; return generation }
    public func engage() { lock.lock(); engaged = true; generation += 1; lock.unlock() }
    public func release() { lock.lock(); engaged = false; lock.unlock() }
}

/// The single authorization + logging point every engine must pass through before acting.
/// Imported engines receive only a `GatePass`, which can be obtained only from here.
public final class ExecutionGate: @unchecked Sendable {
    public struct GatePass: Sendable, Equatable { public let id: String; public let engine: ExecutionEngine; fileprivate init(engine: ExecutionEngine) { id = newID("pass"); self.engine = engine } }

    public enum Verdict: Equatable, Sendable {
        case proceed(GatePass)
        case needsApproval(String)
        case denied(String)
    }

    private let policy = AuthorizationPolicy()
    private let log: ActivityLog
    private let stop: EmergencyStop
    private let lock = NSLock()
    private var approvals: Set<String> = []
    public var boundary: PrivacyBoundary

    public init(log: ActivityLog, stop: EmergencyStop = .shared, mode: OperatingMode) {
        self.log = log; self.stop = stop; self.boundary = PrivacyBoundary(mode: mode)
    }

    static func approvalKey(_ a: ActionDescriptor) -> String { "\(a.app.lowercased())|\(a.verb)|\(a.targetLabel.lowercased())" }

    /// Records a one-time user approval for exactly this action (from the UI or the Android approver).
    public func approveOnce(_ a: ActionDescriptor) { lock.lock(); approvals.insert(Self.approvalKey(a)); lock.unlock() }

    public func authorize(_ action: ActionDescriptor, engine: ExecutionEngine, payload: PayloadKind = .text,
                          taskID: String? = nil) -> Verdict {
        func record(_ outcome: String) {
            log.append(.init(at: Date(), taskID: taskID, engine: engine, verb: action.verb, target: action.targetLabel,
                             app: action.app, outcome: outcome))
        }
        if stop.isEngaged { record("denied: emergency stop"); return .denied("Emergency stop is engaged.") }
        if !boundary.permits(engine.destination, payload: payload) {
            record("denied: privacy boundary")
            return .denied("\(boundary.mode.displayName) mode does not allow \(engine.rawValue) to receive \(payload.rawValue).")
        }
        if SensitiveContentFilter.isCredentialTarget(action.targetLabel) && action.verb == "type" {
            record("needs approval: credential field")
            return .needsApproval("Typing into “\(action.targetLabel)” looks like a credential field. Thozha will not enter credentials without your approval.")
        }
        lock.lock()
        let key = Self.approvalKey(action)
        let approved = approvals.contains(key)
        lock.unlock()
        switch policy.decide(action, approvedOnce: approved) {
        case .allow:
            if approved { lock.lock(); approvals.remove(key); lock.unlock() }
            record("allowed")
            return .proceed(GatePass(engine: engine))
        case .needsApproval(let why): record("needs approval"); return .needsApproval(why)
        case .deny(let why): record("denied"); return .denied(why)
        }
    }
}

/// Filters screen text before it is stored, logged or sent anywhere.
public enum SensitiveContentFilter {
    static let credentialWords = ["password", "passcode", "passwd", "pin", "otp", "one-time code", "2fa", "secret",
                                  "api key", "token", "cvv", "cvc", "card number", "security code", "ssn"]
    public static func isCredentialTarget(_ label: String) -> Bool {
        let l = label.lowercased()
        return credentialWords.contains { AuthorizationPolicy.containsWord(l, $0) }
    }
    /// Removes credential-like strings and drops lines labelled as secrets.
    public static func scrub(_ text: String) -> String {
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            isCredentialTarget(String(line)) && line.contains(":") ? "[sensitive line removed]" : String(line)
        }
        return Redactor.redact(lines.joined(separator: "\n"))
    }
}
