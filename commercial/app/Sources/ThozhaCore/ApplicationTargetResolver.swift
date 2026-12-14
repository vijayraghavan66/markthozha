import Foundation

/// Semantic app-role guard for model supplied desktop targets. It never changes
/// an app name on the user's behalf; uncertain or incompatible targets require
/// a short clarification before any task is created.
public enum ApplicationTargetResolver {
    public enum Capability: String, Sendable {
        case arithmetic, notes, textEditing, browsing, imageCapture
        fileprivate var label: String {
            switch self {
            case .arithmetic: "calculation"
            case .notes: "note-taking"
            case .textEditing: "text editing"
            case .browsing: "web browsing"
            case .imageCapture: "camera or media capture"
            }
        }
    }

    public struct InstalledApp: Equatable, Sendable {
        public var name: String
        public var capability: Capability?
        public init(name: String, capability: Capability?) { self.name = name; self.capability = capability }
    }

    /// Known application roles are metadata used for compatibility checks and
    /// capability selection, not canned phrase-to-command mappings.
    public static func capability(for application: String) -> Capability? {
        switch fold(application) {
        case "calculator", "calc", "comapplecalculator": .arithmetic
        case "notes", "comapplenotes", "notion", "obsidian": .notes
        case "textedit", "comappletextedit", "texteditor", "pages", "microsoftword", "word": .textEditing
        case "safari", "comapplesafari", "googlechrome", "comgooglechrome", "chrome", "dia", "companythebrowserdia", "arc", "bravebrowser", "firefox": .browsing
        case "photos", "comapplephotos", "photobooth", "comapplephotobooth", "camera": .imageCapture
        default: nil
        }
    }

    /// Extracts an app explicitly named as an app in a model objective when the
    /// structured `app` field was omitted. Other objective words are untouched.
    public static func explicitApp(in objective: String) -> String? {
        let pattern = #"^\s*(?:please\s+)?(?:open|launch|start)\s+(?:the\s+)?(.{1,60}?)\s+app\b"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
           let match = regex.firstMatch(in: objective, range: NSRange(objective.startIndex..., in: objective)),
           let range = Range(match.range(at: 1), in: objective) {
            let name = objective[range].trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { return name }
        }
        // Some English/Tanglish users place the app before the verb: "Calculator
        // open panni...". Accept this form while excluding common sentence starts.
        // Only the clause after the last sentence break is the command: "Thanks. Calculator open…"
        // must yield "Calculator", never "Thanks. Calculator". Punctuation is not part of a name.
        let clause = objective.replacingOccurrences(of: #"^(?:.*[.!?;,])\s+"#, with: "", options: .regularExpression)
        let reversed = #"^\s*([\p{L}\p{N}][\p{L}\p{N} '-]{0,38}?)\s+open\b"#
        guard let regex = try? NSRegularExpression(pattern: reversed, options: .caseInsensitive),
              let match = regex.firstMatch(in: clause, range: NSRange(clause.startIndex..., in: clause)),
              let range = Range(match.range(at: 1), in: clause) else { return nil }
        let name = clause[range].trimmingCharacters(in: .whitespacesAndNewlines)
        let ignored = Set(["please", "can you", "could you", "hey thozha", "thozha"])
        guard !name.isEmpty, !ignored.contains(name.lowercased()) else { return nil }
        return name
    }

    public static func clarification(requested: String, objective: String,
                                     installed: [InstalledApp]) -> String? {
        let name = requested.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        let required = taskCapability(objective)
        let app = installed.first { fold($0.name) == fold(name) }
        guard let app else {
            guard let required else { return "I couldn't find an installed app named \(quoted(name)). Which app did you mean? I haven't started the task." }
            let candidates = installed.filter { $0.capability == required }
            if candidates.count == 1, let candidate = candidates.first {
                return "I heard \(quoted(name)), but it isn't installed. This task appears to need \(required.label); did you mean \(quoted(candidate.name))? I haven't started it."
            }
            return "I couldn't find an installed app named \(quoted(name)) for this \(required.label) task. Which app did you mean? I haven't started it."
        }
        guard let required, let appCapability = app.capability, appCapability != required else { return nil }
        let candidates = installed.filter { $0.capability == required && fold($0.name) != fold(name) }
        if candidates.count == 1, let candidate = candidates.first {
            return "You named \(quoted(app.name)), but this task needs \(required.label). Did you mean \(quoted(candidate.name))? I haven't started it."
        }
        return "You named \(quoted(app.name)), but this task appears to need \(required.label). Which app should I use? I haven't started it."
    }

    private static func taskCapability(_ objective: String) -> Capability? {
        let text = objective.lowercased()
        if text.range(of: #"\d+\s*(?:times?|x|×|\*|into)\s*\d+"#, options: .regularExpression) != nil
            || text.range(of: #"\b(calculate|compute|multiply|multiplication|divide|division|add|subtract|product)\b"#, options: .regularExpression) != nil {
            return .arithmetic
        }
        if text.range(of: #"\b(create|write|add|save)\b.{0,50}\b(notes?|memo)\b|\b(notes?|memo)\b.{0,50}\b(create|write|add|save)\b"#, options: .regularExpression) != nil {
            return .notes
        }
        if text.range(of: #"\b(type|edit|write)\b.{0,50}\b(text|sentence|document)\b"#, options: .regularExpression) != nil {
            return .textEditing
        }
        if text.range(of: #"\b(website|webpage|web page|url|browser|tab|search the web)\b"#, options: .regularExpression) != nil {
            return .browsing
        }
        if text.range(of: #"\b(take|capture|record)\b.{0,30}\b(photo|picture|image|video)\b|\b(camera|webcam)\b"#, options: .regularExpression) != nil {
            return .imageCapture
        }
        return nil
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func quoted(_ text: String) -> String { "“\(String(text.prefix(80)))”" }

}
