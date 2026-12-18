import Foundation

/// Decision core for one background browser agent's step, shared by the production loop
/// (`BrowserAI.runAgent`) and tests. Pure: no WebKit, no timers.
///
/// Invariants:
/// - A decision produced while the run was paused or cancelled is never executed.
/// - A consequential action recorded in the checkpoint is never performed again after a
///   resume or restart (it is recorded *before* dispatch, so a crash mid-click cannot repeat it).
/// - The run stops on repeated identical page states instead of looping.
public enum BrowserAgentRecovery {
    public enum Decision: Equatable, Sendable { case execute, discardPaused, stopCancelled, skipAlreadyDone, stopStalled }

    public static func key(host: String, label: String) -> String { host.lowercased() + "|" + label.lowercased() }

    public static func decide(paused: Bool, cancelled: Bool, consequential: Bool,
                              done: [String], host: String, label: String) -> Decision {
        if cancelled { return .stopCancelled }
        if paused { return .discardPaused }
        if consequential, done.contains(key(host: host, label: label)) { return .skipAlreadyDone }
        return .execute
    }

    /// Stall tracker over page signatures (URL|text length|element count).
    public struct StallTracker: Sendable, Equatable {
        public private(set) var last = ""
        public private(set) var stalls = 0
        public let limit: Int
        public init(limit: Int = 3) { self.limit = limit }
        /// Returns `.stopStalled` once the same signature repeats `limit` times.
        public mutating func record(_ signature: String) -> Decision {
            stalls = signature == last ? stalls + 1 : 0; last = signature
            return stalls >= limit ? .stopStalled : .execute
        }
        /// A pause/resume re-observes from scratch: an unchanged page while paused is not a stall.
        public mutating func resetAfterResume() { stalls = 0; last = "" }
    }
}
