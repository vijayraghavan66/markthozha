import Foundation

/// Truthful wording for tasks that stop after some steps already took effect.
/// A cancel or blocker never undoes completed steps, so the user must be told what ran.
public enum PartialExecution {
    private static func list(_ targets: [String]) -> String {
        let named = targets.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let shown = named.suffix(3).map { "“\(String($0.prefix(60)))”" }.joined(separator: ", ")
        let n = targets.count
        return "\(n) step\(n == 1 ? "" : "s") had already run" + (shown.isEmpty ? "" : " (last: \(shown))")
    }

    /// Nil when nothing ran (a clean cancel). Otherwise an explicit partial-execution message.
    public static func cancelled(_ executed: [String]) -> String? {
        guard !executed.isEmpty else { return nil }
        return "Cancelled, but \(list(executed)); those changes were not undone. Check the result before retrying."
    }

    /// Appends partial-execution context to a blocker reason when steps already ran.
    public static func annotate(_ reason: String, executed: [String]) -> String {
        guard !executed.isEmpty else { return reason }
        return "\(reason) Note: \(list(executed)) before this, and their changes remain."
    }
}
