import Foundation

// Production self-correction for `ObjectiveEngine`: structured failure diagnosis from real
// execution evidence, task-scoped recovery memory, revised-plan validation and strict budgets.
// This is not a second engine: `ObjectiveEngine.run` calls into it at every replan boundary.

/// What went wrong, derived from dispatch errors and a fresh observation — never guessed.
public enum FailureKind: String, Codable, Sendable, CaseIterable {
    case staleReference = "stale_reference"
    case missingControl = "missing_control"
    case disabledControl = "disabled_control"
    case unexpectedDialog = "unexpected_dialog"
    case wrongApplication = "wrong_application"
    case appStateChanged = "app_state_changed"
    case provider = "provider_failure"
    case permission = "permission_failure"
    case wrongStrategy = "wrong_strategy"
    case contradicted = "contradicted_postcondition"
    case uncertainOutcome = "uncertain_outcome"
    case noProgress = "no_progress"

    /// Whether a different approach may be planned automatically after this failure.
    public var recoverable: Bool {
        switch self {
        case .permission: false
        default: true
        }
    }
}

public struct FailureDiagnosis: Codable, Equatable, Sendable {
    public var kind: FailureKind
    /// Short, content-free evidence (categories, roles, app/window names; never typed text).
    public var evidence: String
    /// True only when the evidence proves the failed action never reached the app.
    public var undelivered: Bool
    public init(kind: FailureKind, evidence: String, undelivered: Bool) {
        self.kind = kind; self.evidence = String(evidence.prefix(160)); self.undelivered = undelivered
    }
}

/// Raw failure signal recorded by the engine at the exact point a step stopped.
public enum FailureSignal: Equatable, Sendable {
    case dispatch(category: String)          // platform error category from `actionFailureCategory`
    case targetMissing
    case menuUnavailable
    case duplicateRefused
    case loopGuard
    case postconditionUnverified
    case contradicted(String)
    case planner(category: String)
}

public enum FailureDiagnoser {
    public static func diagnose(_ signal: FailureSignal, step: PlanStep?, before: Observation?, fresh: Observation?,
                                expectedApp: String?) -> FailureDiagnosis {
        // Evidence from the fresh observation outranks the raw signal: a wrong frontmost app or
        // a new dialog explains most downstream "missing control" errors.
        if let fresh {
            if fresh.appTerminated == true {
                return .init(kind: .appStateChanged, evidence: "\(fresh.app) is no longer running", undelivered: false)
            }
            if let expectedApp, !fresh.ownedByAssistant, !sameApp(fresh.app, expectedApp) {
                return .init(kind: .wrongApplication, evidence: "front app is \(fresh.app), expected \(expectedApp)",
                             undelivered: isUndelivered(signal))
            }
            if let d = fresh.dialog, before?.dialog == nil {
                return .init(kind: .unexpectedDialog, evidence: "dialog “\(d.title.prefix(60))” appeared", undelivered: isUndelivered(signal))
            }
        }
        switch signal {
        case .dispatch(let c):
            if c.contains("permission") { return .init(kind: .permission, evidence: c, undelivered: true) }
            if ["ax_reference_expired", "ax_target_changed", "browser_target_stale", "ax_observation_refresh_failed"].contains(c) {
                return .init(kind: .staleReference, evidence: c, undelivered: true)
            }
            if c == "ax_window_changed" {
                return .init(kind: .appStateChanged, evidence: c, undelivered: false)
            }
            if InteractionStrategy.isSafeToRetry(failureCategory: c) {
                return .init(kind: .wrongStrategy, evidence: c, undelivered: true)
            }
            return .init(kind: .uncertainOutcome, evidence: c, undelivered: false)
        case .targetMissing:
            if let step, let fresh,
               let el = fresh.elements.first(where: { !$0.enabled && InteractionStrategy.normalize($0.label) == InteractionStrategy.normalize(ObjectiveEngine.bareLabel(step.target)) }) {
                return .init(kind: .disabledControl, evidence: "“\(el.label.prefix(40))” is disabled", undelivered: true)
            }
            return .init(kind: .missingControl, evidence: "\(step?.action ?? "step") target not in fresh observation", undelivered: true)
        case .menuUnavailable:
            if let step, let fresh, fresh.menus[step.target] == false {
                return .init(kind: .disabledControl, evidence: "menu \(step.target.prefix(60)) is disabled", undelivered: true)
            }
            return .init(kind: .missingControl, evidence: "menu \(step?.target.prefix(60) ?? "") not present", undelivered: true)
        case .duplicateRefused, .loopGuard:
            return .init(kind: .noProgress, evidence: signal == .loopGuard ? "repeated call guard" : "duplicate action refused", undelivered: true)
        case .postconditionUnverified:
            if let before, let fresh, ScreenStateLoopDetector.fingerprint(before) == ScreenStateLoopDetector.fingerprint(fresh) {
                return .init(kind: .wrongStrategy, evidence: "action accepted but the screen did not change", undelivered: false)
            }
            return .init(kind: .uncertainOutcome, evidence: "expected result not observed", undelivered: false)
        case .contradicted(let why):
            return .init(kind: .contradicted, evidence: why, undelivered: false)
        case .planner(let c):
            return .init(kind: c.contains("permission") ? .permission : .provider, evidence: c, undelivered: true)
        }
    }

    static func isUndelivered(_ s: FailureSignal) -> Bool {
        switch s {
        case .targetMissing, .menuUnavailable, .duplicateRefused, .loopGuard, .planner: true
        case .dispatch(let c): InteractionStrategy.isSafeToRetry(failureCategory: c)
        default: false
        }
    }

    public static func sameApp(_ a: String, _ b: String) -> Bool {
        let x = a.lowercased(), y = b.lowercased()
        return !x.isEmpty && !y.isEmpty && (x.contains(y) || y.contains(x))
    }
}

/// Five-way outcome classification. Dispatch, planner confidence and OCR are never evidence.
public enum VerifiedOutcome: String, Codable, Sendable {
    case verifiedSuccess = "verified_success"
    case verifiedFailure = "verified_failure"
    case contradicted
    case unknown
    case blocked
}

public enum OutcomeAssessor {
    static let failureWords = ["error", "couldn’t", "couldn't", "could not", "failed", "can’t", "can't", "unable", "not allowed", "denied"]

    /// UI-level assessment of one step from a before/after pair of observations.
    public static func assess(step: PlanStep, before: Observation, after: Observation, policyBlocked: Bool = false) -> VerifiedOutcome {
        if policyBlocked { return .blocked }
        switch OutcomeVerifier.verify(step: step, before: before, after: after) {
        case .contradicted: return .contradicted
        case .verified:
            // A brand-new error dialog contradicts an apparent structural change.
            if newErrorDialog(before: before, after: after) { return .verifiedFailure }
            return .verifiedSuccess
        case .noEvidence:
            return newErrorDialog(before: before, after: after) ? .verifiedFailure : .unknown
        }
    }

    static func newErrorDialog(before: Observation, after: Observation) -> Bool {
        guard let d = after.dialog, before.dialog != d else { return false }
        let t = d.title.lowercased()
        return failureWords.contains { t.contains($0) }
    }

    /// File-backed assessment: modification time strictly after `since`, bytes changed from the
    /// pre-run snapshot and (optionally) required text present. Reads at most 2 MB.
    public static func assessFile(path: String, since: Date, before: Data?, mustContain: String? = nil) -> VerifiedOutcome {
        let p = NSString(string: path).expandingTildeInPath
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: p) else {
            return before == nil ? .unknown : .verifiedFailure   // existed before, now gone
        }
        guard let m = attrs[.modificationDate] as? Date, m > since else { return .unknown }
        let size = (attrs[.size] as? Int) ?? 0
        guard size <= 2_000_000, let data = try? Data(contentsOf: URL(fileURLWithPath: p)) else { return .unknown }
        if let before, before == data { return .contradicted }   // saved, but nothing changed
        if let want = mustContain, !want.isEmpty {
            guard let text = String(data: data, encoding: .utf8) else { return .unknown }
            return text.contains(want) ? .verifiedSuccess : .verifiedFailure
        }
        return .verifiedSuccess
    }
}

/// Bounded, task-scoped, sanitized memory of what has been tried. Persisted in the task checkpoint
/// so an interrupted run resumes without repeating verified work or failed strategies.
/// Never contains typed text, field values or screen content — only actions, control labels
/// (truncated, redacted), app/window names and failure categories.
public struct RecoveryMemory: Codable, Equatable, Sendable {
    public struct Approach: Codable, Equatable, Sendable {
        public var signature: String       // action|target (no typed text)
        public var kind: FailureKind
        public var method: String
        public var stateFingerprint: UInt64 // screen state the approach failed on
    }
    public var failedApproaches: [Approach] = []
    public var attemptedMethods: [String] = []
    public var diagnoses: [FailureDiagnosis] = []
    public var verified: [CheckpointStep] = []
    /// Steps that were dispatched but not independently verified; never replayed blindly on resume.
    public var uncertain: [CheckpointStep] = []
    public var remaining: [String] = []
    public var appState: String = ""
    public var replans: Int = 0
    public var stopReason: String?

    static let approachKinds: Set<FailureKind> = [.missingControl, .disabledControl, .wrongStrategy, .contradicted, .uncertainOutcome, .noProgress]
    public static let maxApproaches = 24, maxDiagnoses = 16, maxVerified = 40, maxRemaining = 8

    public init() {}

    static func clip(_ s: String, _ n: Int = 80) -> String { String(Redactor.redact(s).prefix(n)) }

    public static func signature(_ s: PlanStep) -> String { "\(s.action)|\(clip(s.target).lowercased())" }

    public mutating func recordFailure(step: PlanStep?, diagnosis: FailureDiagnosis, method: String = "accessibility", state: Observation?) {
        diagnoses.append(diagnosis)
        if diagnoses.count > Self.maxDiagnoses { diagnoses.removeFirst(diagnoses.count - Self.maxDiagnoses) }
        // Only failures that say something about the approach itself are blacklisted; environmental
        // causes (focus moved, dialog, stale ref, provider) do not make the approach wrong.
        if let step, !["done", "fail", "wait"].contains(step.action), Self.approachKinds.contains(diagnosis.kind) {
            failedApproaches.append(.init(signature: Self.signature(step), kind: diagnosis.kind, method: method,
                                          stateFingerprint: state.map(ScreenStateLoopDetector.fingerprint) ?? 0))
            if failedApproaches.count > Self.maxApproaches { failedApproaches.removeFirst(failedApproaches.count - Self.maxApproaches) }
        }
        if let state { noteState(state) }
    }

    public mutating func noteMethod(_ m: String) {
        attemptedMethods.append(m)
        if attemptedMethods.count > Self.maxApproaches { attemptedMethods.removeFirst(attemptedMethods.count - Self.maxApproaches) }
    }

    public mutating func noteState(_ o: Observation) {
        appState = Self.clip("\(o.app) — \(o.window)\(o.dialog != nil ? " (dialog open)" : "")", 120)
    }

    /// Every step that ran, for resume decisions: verified ones are skipped, uncertain ones gate resume.
    public var checkpointSteps: [CheckpointStep] { verified + uncertain }

    public mutating func noteUncertain(_ e: TraceEntry) {
        guard [.executed, .unverified, .dispatched].contains(e.outcome), !["done", "fail", "wait"].contains(e.step.action) else { return }
        let c = CheckpointStep(action: e.step.action, target: Self.clip(e.step.target, 120),
                               expect: e.step.expect.map { Self.clip($0, 200) }, outcome: e.outcome)
        uncertain.append(c)
        if uncertain.count > Self.maxVerified { uncertain.removeFirst(uncertain.count - Self.maxVerified) }
    }

    public mutating func noteVerified(_ e: TraceEntry) {
        guard e.outcome == .verified else { return }
        let c = CheckpointStep(action: e.step.action, target: Self.clip(e.step.target, 120),
                               expect: e.step.expect.map { Self.clip($0, 200) }, outcome: .verified)
        if !verified.contains(c) { verified.append(c) }
        if verified.count > Self.maxVerified { verified.removeFirst(verified.count - Self.maxVerified) }
    }

    public mutating func setRemaining(_ items: [String]) { remaining = items.prefix(Self.maxRemaining).map { Self.clip($0, 160) } }

    /// True when `step` is an approach that already failed on this exact screen state.
    public func isFailedApproach(_ step: PlanStep, on state: Observation) -> Bool {
        let sig = Self.signature(step), fp = ScreenStateLoopDetector.fingerprint(state)
        return failedApproaches.contains { $0.signature == sig && $0.stateFingerprint == fp }
    }

    public func failures(of kind: FailureKind) -> Int { diagnoses.filter { $0.kind == kind }.count }

    /// Evidence handed to the planner so the next plan is genuinely different and resumes after verified work.
    public func plannerContext() -> String {
        guard !diagnoses.isEmpty || !verified.isEmpty else { return "" }
        var lines = ["Self-correction state (from real execution evidence):"]
        if !appState.isEmpty { lines.append("Current app state: \(appState)") }
        if !verified.isEmpty {
            lines.append("Verified completed steps (do NOT repeat): " + verified.suffix(10).map { "\($0.action) \($0.target)" }.joined(separator: "; "))
        }
        if !remaining.isEmpty { lines.append("Remaining objectives: " + remaining.joined(separator: "; ")) }
        if !failedApproaches.isEmpty {
            lines.append("Approaches that failed (choose a different control, menu path, keyboard shortcut or app capability): "
                         + failedApproaches.suffix(8).map { "\($0.signature.replacingOccurrences(of: "|", with: " ")) → \($0.kind.rawValue)" }.joined(separator: "; "))
        }
        if let d = diagnoses.last { lines.append("Latest diagnosis: \(d.kind.rawValue) — \(d.evidence)") }
        return lines.joined(separator: "\n")
    }
}

/// Strict limits on autonomous recovery. Exceeding any limit stops with an explanation.
public struct RecoveryBudget: Equatable, Sendable {
    public var maxReplans = 5
    public var maxSameKind = 3
    public var maxRejectedRevisions = 2
    public init() {}

    /// nil while recovery may continue; otherwise the user-facing reason it stopped.
    public func stopReason(_ m: RecoveryMemory) -> String? {
        if let d = m.diagnoses.last, !d.kind.recoverable {
            return "Recovery stopped: \(d.kind.rawValue.replacingOccurrences(of: "_", with: " ")) (\(d.evidence)). This needs your action; nothing further was attempted."
        }
        if m.replans > maxReplans {
            return "Recovery stopped after \(maxReplans) revised plans without verified completion. Verified steps were kept; nothing uncertain was repeated."
        }
        if let d = m.diagnoses.last, m.failures(of: d.kind) >= maxSameKind {
            return "Recovery stopped: the same failure (\(d.kind.rawValue.replacingOccurrences(of: "_", with: " "))) happened \(maxSameKind) times with different approaches. Last evidence: \(d.evidence)."
        }
        return nil
    }
}

public enum PlanRevisionCheck {
    /// Rejects a revised plan that would retry an approach that already failed on the current screen
    /// state, or redo a verified consequential step. Returns feedback for the planner, or nil if acceptable.
    public static func problem(_ plan: Plan, memory: RecoveryMemory, state: Observation, requestedRepeats: Int) -> String? {
        guard requestedRepeats <= 1 else { return nil }
        for s in plan.steps where !["done", "fail", "wait", "key", "type"].contains(s.action) {
            if memory.isFailedApproach(s, on: state) {
                return "step “\(s.action) \(RecoveryMemory.clip(s.target, 60))” already failed on this exact screen; propose a genuinely different approach"
            }
            if !ObjectiveRecoveryPolicy.idempotentActions.contains(s.action),
               memory.verified.contains(where: { $0.action == s.action && $0.target.lowercased() == RecoveryMemory.clip(s.target, 120).lowercased() }) {
                return "step “\(s.action) \(RecoveryMemory.clip(s.target, 60))” was already completed and verified; continue from the remaining objectives"
            }
            break   // only the leading actionable step decides whether this is the same approach
        }
        return nil
    }
}
