import Foundation

/// Checkpoint preservation and postcondition-gated retry for native objectives.
///
/// Rules (never relaxed):
/// - a step that was dispatched and not independently verified is *uncertain* and is never replayed
///   unless its postcondition is observed absent AND the action is idempotent;
/// - an uncertain step whose postcondition is observed present is treated as completed;
/// - anything else requires user review.
public struct CheckpointStep: Codable, Equatable, Sendable {
    public var action: String
    public var target: String
    public var expect: String?
    public var outcome: StepOutcome
    public init(action: String, target: String, expect: String? = nil, outcome: StepOutcome) {
        self.action = action; self.target = target; self.expect = expect; self.outcome = outcome
    }
}

public enum ObjectiveRecoveryPolicy {
    /// Actions whose repetition cannot duplicate a consequential effect.
    public static let idempotentActions: Set<String> = ["navigate", "activate_tab", "open_app", "wait", "scroll_absolute"]

    public enum Decision: Equatable, Sendable {
        /// Continue with a fresh plan; the listed verified steps must not be repeated.
        case continueFresh(skip: [CheckpointStep])
        /// Uncertain steps are proven complete by the fresh observation; continue after them.
        case continueAfterProven(skip: [CheckpointStep])
        /// Safe to re-dispatch the uncertain idempotent step (its postcondition is absent).
        case retryIdempotent(CheckpointStep)
        case requireReview(String)
    }

    /// Reduces a run trace to the durable, content-free checkpoint steps (typed text is never stored).
    public static func checkpointSteps(from trace: [TraceEntry]) -> [CheckpointStep] {
        trace.suffix(40).map { CheckpointStep(action: $0.step.action, target: String($0.step.target.prefix(120)),
                                              expect: $0.step.expect.map { String($0.prefix(200)) }, outcome: $0.outcome) }
    }

    /// A step is *certain* when we know whether it took effect.
    static func isCertain(_ s: CheckpointStep) -> Bool {
        switch s.outcome {
        case .verified, .refused, .cancelled, .planned, .awaitingApproval: return true
        case .failed: return true            // rejected by the platform; never dispatched
        case .dispatched, .executed, .unverified: return false
        }
    }

    /// True only when every recorded step is certain, so a resumed run cannot duplicate an effect.
    public static func isSafeToContinue(_ steps: [CheckpointStep]) -> Bool { steps.allSatisfy(isCertain) }

    /// True when every uncertain step carries a postcondition a fresh observation can check.
    public static func isCheckable(_ steps: [CheckpointStep]) -> Bool {
        steps.allSatisfy { isCertain($0) || !($0.expect ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public static func decide(steps: [CheckpointStep], observation: Observation?) -> Decision {
        let uncertain = steps.filter { !isCertain($0) }
        let done = steps.filter { $0.outcome == .verified }
        if uncertain.isEmpty { return .continueFresh(skip: done) }
        guard let observation else { return .requireReview("The current app state could not be observed, so earlier uncertain steps cannot be checked.") }
        if observation.ownedByAssistant { return .requireReview("Thozha's own window is in front of the target app.") }
        var proven: [CheckpointStep] = []
        var absentIdempotent: [CheckpointStep] = []
        for step in uncertain {
            guard let expect = step.expect, !expect.isEmpty else {
                return .requireReview("A step (\(step.action)) ran without a checkable result, so it was not repeated. Review the app and start a fresh request.")
            }
            if observation.has(expect) { proven.append(step); continue }
            if idempotentActions.contains(step.action) { absentIdempotent.append(step); continue }
            return .requireReview("A \(step.action) step may have taken effect but its result is not visible. It was not repeated; review the app first.")
        }
        // Only a single, final idempotent uncertain step may be re-dispatched.
        if absentIdempotent.count == 1, let last = absentIdempotent.first, steps.last == last { return .retryIdempotent(last) }
        if absentIdempotent.isEmpty { return .continueAfterProven(skip: done + proven) }
        return .requireReview("More than one earlier step is unconfirmed; nothing was repeated.")
    }

    /// Human-readable context handed to the planner so completed steps are not repeated.
    public static func planningContext(skip: [CheckpointStep]) -> String {
        guard !skip.isEmpty else { return "" }
        return "Already completed before recovery (do not repeat):\n" + skip.suffix(12)
            .map { "- \($0.action) \($0.target)" }.joined(separator: "\n")
    }
}

/// Detects planning rounds that keep returning to an identical screen state without any new
/// verified progress, even when the planner varies its actions (A→B→A cycles). Complements
/// `AgentToolCallGuard`, which only catches identical repeated calls.
public struct ScreenStateLoopDetector: Sendable {
    public let maxRepeats: Int
    private var seen: [String: Int] = [:]
    public init(maxRepeats: Int = 3) { self.maxRepeats = max(2, maxRepeats) }

    /// Stable fingerprint of what the user would see; ignores per-observation element ids.
    public static func fingerprint(_ o: Observation) -> UInt64 {
        var parts = [o.app, o.window, o.dialog.map { String(describing: $0) } ?? "-"]
        parts.append(o.checkedMenus.sorted().joined(separator: ","))
        for e in o.elements.prefix(200) {
            parts.append("\(e.role)|\(e.label)|\(e.value ?? "")|\(e.enabled)|\(e.selected)")
        }
        return AgentToolCallGuard.digest(parts.joined(separator: "\u{1F}"))
    }

    /// Records the state observed at the start of a planning round. Returns true when the same
    /// state has now been seen `maxRepeats` times with no additional verified steps.
    public mutating func isStuck(_ o: Observation, verifiedSteps: Int) -> Bool {
        record(o, verifiedSteps: verifiedSteps) >= maxRepeats
    }

    /// Records the state and returns how many times it has now been seen without new verified progress.
    @discardableResult
    public mutating func record(_ o: Observation, verifiedSteps: Int) -> Int {
        let key = "\(Self.fingerprint(o))#\(verifiedSteps)"
        let n = seen[key, default: 0] + 1
        seen[key] = n
        return n
    }

    /// Self-correction guidance given to the planner once a state repeats (before the hard stop).
    public static let noProgressHint = "The screen is identical to an earlier round and no new step was verified. Your previous approach did not work: do NOT repeat the same steps. Choose a different control, menu path, or keyboard route, or return fail if the objective is not achievable."
}

/// Bounded retry for transient observation failures (Accessibility timeouts, a window
/// mid-transition). Never retries after cancellation.
public enum ObservationRetry {
    public static let delaysNs: [UInt64] = [250_000_000, 700_000_000]

    public static func observe(attempts delays: [UInt64] = delaysNs, isCancelled: () -> Bool,
                               onRetry: (Int, Error) -> Void = { _, _ in },
                               _ body: () async throws -> Observation) async throws -> Observation {
        var lastError: Error?
        for i in 0...delays.count {
            do { return try await body() } catch {
                lastError = error
                // A missing OS permission cannot heal by waiting; retrying only delays the explanation.
                if let e = error as? ObservationError, e == .accessibilityDenied { break }
                if i == delays.count || isCancelled() { break }
                onRetry(i + 1, error)
                try? await Task.sleep(nanoseconds: delays[i])
            }
        }
        throw lastError ?? CancellationError()
    }
}
