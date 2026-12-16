import Foundation

/// Keeps ordinary conversation in the active turn. Background agents are for
/// sustained research or explicit deliverables, not short spoken answers.
public enum BackgroundObjectivePolicy {
    private static let substantialPatterns = [
        #"(?:^|[.!?]\s*)(?:please\s+)?(?:research|investigate|compare|audit|evaluate|analy[sz]e|survey|benchmark|compile)\b|\b(?:can|could|would)\s+you\s+(?:research|investigate|compare|audit|evaluate|analy[sz]e|survey|benchmark|compile)\b|\b(?:help me|i need you to)\s+(?:research|investigate|compare|audit|evaluate|analy[sz]e|survey|benchmark|compile)\b"#,
        #"\b(?:write|create|prepare|draft|compile|generate)\s+(?:(?:a|an|the|my|your)\s+)?(?:[\p{L}\p{N}-]+\s+){0,3}(?:report|document|spreadsheet|presentation|slide deck|memo|brief|comparison|analysis|survey)\b"#,
        #"\b(?:in[- ]depth|comprehensive)\s+(?:research|comparison|analysis|report)\b|\b(?:multiple|several|various)\s+sources\b"#,
    ]

    public static func requiresBackgroundWork(_ objective: String, originatingRequest: String = "") -> Bool {
        let text = originatingRequest.isEmpty ? objective : "\(originatingRequest)\n\(objective)"
        return substantialPatterns.contains { text.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }
}
