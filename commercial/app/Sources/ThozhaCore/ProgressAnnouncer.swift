import Foundation

/// Decides which real task-state transitions are worth speaking mid-conversation.
/// Only transitions persisted in task records are announced (never invented progress),
/// each at most once, and only the ones a user must act on or would want to know:
/// approval needed, paused, and resumed. Final results are announced elsewhere
/// (announceToVoice after verification), so terminal states are deliberately excluded.
public struct ProgressAnnouncer: Sendable {
    private var lastState: [String: TaskRecord.State] = [:]
    private var primed = false
    public init() {}

    public mutating func announcements(for tasks: [TaskRecord]) -> [(taskID: String, text: String)] {
        var out: [(String, String)] = []
        var next: [String: TaskRecord.State] = [:]
        for t in tasks where !t.state.isTerminal {
            next[t.id] = t.state
            // The first snapshot only establishes a baseline: no announcement storm on launch/reconnect.
            guard primed, let before = lastState[t.id], before != t.state else { continue }
            let title = String(t.objective.prefix(60))
            switch t.state {
            case .awaitingApproval: out.append((t.id, "“\(title)” needs your approval before it continues."))
            case .paused: out.append((t.id, "“\(title)” is paused."))
            case .running where before == .paused || before == .awaitingApproval:
                out.append((t.id, "“\(title)” is running again."))
            default: break
            }
        }
        lastState = next; primed = true
        return out
    }
}
