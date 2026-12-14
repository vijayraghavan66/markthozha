import Foundation

/// Conservative semantic guard for the no-side-effect answer path. It recognizes
/// informational questions while refusing requests that explicitly ask to act.
/// Unknown or mixed instructions continue through the normal action verifier.
public enum ReadOnlyObjectiveClassifier {
    private static let informational = #"\b(?:what|which|who|when|where|why|how|is|are|was|were|do|does|did|tell\s+me|report|describe|summari[sz]e|explain|read|observe|inspect|check|look\s+at|show\s+me|what's|whats|enna|yenn|epdi|eppadi|enga|engae|irukka|irukku|sollu|solunga)\b|(?:என்ன|எது|எங்கே|எப்படி|யார்|எப்போது)"#
    private static let actionVerb = #"(?:open|launch|click|press|tap|type|enter|fill|save|create|write|delete|close|quit|navigate|go\s+to|visit|search|scroll|select|switch|send|submit|download|upload|export|move|rename|copy|paste|calculate|multiply|run|start|stop|cancel)"#
    private static let explicitAction = #"(?:^|\b(?:please|can\s+you|could\s+you|would\s+you|will\s+you|i\s+want\s+you\s+to|then|and|and\s+then|if\s+i|when\s+i)\s+|[:,;]\s*)"#
    private static let tanglishOrTamilAction = #"\b(?:pannu|pannunga|panni|pannidu|seiyu|seiyunga|seyyu|seyyunga)\b|(?:திறந்து|திறக்கவும்|அழுத்தவும்|எழுதவும்|உள்ளிடவும்|சேமி|சேமிக்கவும்|நீக்கு|நீக்கவும்|மூடு|மூடவும்|அனுப்பு|அனுப்பவும்|உருவாக்கு|கணக்கிடு)"#

    public static func isReadOnly(_ objective: String) -> Bool {
        let text = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 1200,
              text.range(of: informational, options: [.regularExpression, .caseInsensitive]) != nil else { return false }
        let withoutNegatedActions = text.replacingOccurrences(
            of: #"\b(?:do\s+not|don't|dont|never|without|avoid)\b[^.?!]{0,160}"#,
            with: " ", options: [.regularExpression, .caseInsensitive])
        let actionAtRequestBoundary = explicitAction + actionVerb + #"\b"#
        guard withoutNegatedActions.range(of: actionAtRequestBoundary,
                                           options: [.regularExpression, .caseInsensitive]) == nil,
              withoutNegatedActions.range(of: tanglishOrTamilAction,
                                           options: [.regularExpression, .caseInsensitive]) == nil else { return false }
        return true
    }
}
