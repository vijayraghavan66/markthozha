import Foundation

/// Contextual recovery for the voice surface: maps the real failure to one concrete user action.
public enum VoiceRecoveryAction: String, Sendable, Equatable {
    case openMicrophoneSettings, retryConnection, switchProvider, checkNetwork, none
}

public struct VoiceRecoveryPlan: Sendable, Equatable {
    public var action: VoiceRecoveryAction
    public var message: String
    public var autoRetry: Bool
    public var retryDelay: TimeInterval

    public init(action: VoiceRecoveryAction, message: String, autoRetry: Bool, retryDelay: TimeInterval) {
        self.action = action; self.message = message; self.autoRetry = autoRetry; self.retryDelay = retryDelay
    }

    /// `attempt` counts automatic reconnects already made; automatic retry is bounded and
    /// never applies to permission failures (the user must grant access).
    public static func plan(error: String?, status: String, attempt: Int, maxAttempts: Int = 3) -> VoiceRecoveryPlan {
        let text = ((error ?? "") + " " + status).lowercased()
        if text.contains("microphone") || text.contains("permission") || text.contains("not authorized") {
            return .init(action: .openMicrophoneSettings,
                         message: "Microphone access is off. Allow it in System Settings, then tap Retry.",
                         autoRetry: false, retryDelay: 0)
        }
        if text.contains("quota") || text.contains("rate") || text.contains("429") || text.contains("api key") || text.contains("unauthorized") {
            return .init(action: .switchProvider,
                         message: "The voice provider is unavailable. Try another provider in Settings.",
                         autoRetry: false, retryDelay: 0)
        }
        if text.contains("network") || text.contains("offline") || text.contains("timed out") || text.contains("connection") || text.contains("reconnecting") || text.contains("unavailable") {
            let can = attempt < maxAttempts
            return .init(action: can ? .retryConnection : .checkNetwork,
                         message: can ? "Connection dropped. Reconnecting…" : "Still offline. Check your connection, then tap Retry.",
                         autoRetry: can, retryDelay: min(8, pow(2, Double(attempt))))
        }
        if error == nil && !text.contains("error") { return .init(action: .none, message: "", autoRetry: false, retryDelay: 0) }
        return .init(action: .retryConnection, message: "Voice stopped unexpectedly. Tap Retry.", autoRetry: false, retryDelay: 0)
    }
}

/// Real execution progress shared by the main window and the floating island.
public struct VoiceTaskProgress: Sendable, Equatable {
    public var taskID: String
    public var title: String
    public var stepsDone: Int
    public var stepsPlanned: Int?
    public var paused: Bool
    public var needsApproval: Bool

    public init(taskID: String, title: String, stepsDone: Int, stepsPlanned: Int? = nil, paused: Bool = false, needsApproval: Bool = false) {
        self.taskID = taskID; self.title = String(title.prefix(80)); self.stepsDone = max(0, stepsDone)
        self.stepsPlanned = stepsPlanned; self.paused = paused; self.needsApproval = needsApproval
    }

    /// nil when the total is unknown (indeterminate, never a fabricated percentage).
    public var fraction: Double? {
        guard let p = stepsPlanned, p > 0 else { return nil }
        return min(1, Double(stepsDone) / Double(p))
    }

    public var summary: String {
        if needsApproval { return "Waiting for your approval" }
        if paused { return "Paused after \(stepsDone) step\(stepsDone == 1 ? "" : "s")" }
        if let p = stepsPlanned { return "Step \(min(stepsDone + 1, p)) of \(p)" }
        return "\(stepsDone) step\(stepsDone == 1 ? "" : "s") done"
    }

    /// Event kinds that record an action actually performed (never planned or skipped ones).
    /// Native engine steps log their outcome as the event kind (see AppModel.makeEngine onStep).
    public static let performedKinds: Set<String> = ["executed", "browser-step", "verified", "dispatched", "unverified"]

    /// Progress derived only from the persisted task record; the planned total stays unknown
    /// because objectives are replanned, so no percentage is invented.
    public static func from(_ t: TaskRecord) -> VoiceTaskProgress? {
        guard !t.state.isTerminal else { return nil }
        let done = t.events.filter { performedKinds.contains($0.kind) }.count
        return VoiceTaskProgress(taskID: t.id, title: t.objective, stepsDone: done,
                                 paused: t.state == .paused, needsApproval: t.state == .awaitingApproval)
    }

    /// The most relevant active task (approval first, then most recently updated).
    public static func primary(_ tasks: [TaskRecord]) -> VoiceTaskProgress? {
        let active = tasks.filter { !$0.state.isTerminal }
        let pick = active.first { $0.state == .awaitingApproval } ?? active.max { $0.updated < $1.updated }
        return pick.flatMap(from)
    }

    /// Controls offered for the current state.
    public var controls: [String] {
        if needsApproval { return ["approve", "deny", "stop"] }
        return paused ? ["resume", "stop"] : ["pause", "stop"]
    }
}
