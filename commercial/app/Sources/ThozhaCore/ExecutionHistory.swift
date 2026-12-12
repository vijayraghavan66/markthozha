import Foundation

/// Per-conversation record of what Thozha actually executed. Feeds the planner and
/// the live voice model so follow-ups ("do that again with 52", "change it back",
/// "now save it") resolve against real actions, never another conversation's work.
/// Original implementation; the independently written hybrid engine served as a
/// functional reference only.
public struct ExecutedObjective: Codable, Equatable, Sendable {
    public var objective: String
    public var app: String
    public var status: String
    public var steps: String       // compact "action target text" list, capped
    public var at: Date
    public init(objective: String, app: String, status: String, steps: String, at: Date = Date()) {
        self.objective = objective; self.app = app; self.status = status; self.steps = steps; self.at = at
    }
}

public final class ExecutionHistory: @unchecked Sendable {
    private var byConversation: [String: [ExecutedObjective]] = [:]
    private let lock = NSLock()
    public let limit: Int
    public init(limit: Int = 8) { self.limit = limit }

    public func record(_ conversation: String, objective: String, app: String, result: ObjectiveResult) {
        let steps = result.trace.filter { [.executed, .verified, .unverified].contains($0.outcome) }
            .map { e -> String in
                var s = e.step.action
                if !e.step.target.isEmpty { s += " \(e.step.target)" }
                // Typed text can be personal: keep it short and redacted.
                if let t = e.step.text, !t.isEmpty { s += " “\(Redactor.redact(String(t.prefix(60))))”" }
                return s
            }.joined(separator: "; ")
        let item = ExecutedObjective(objective: String(objective.prefix(200)), app: app,
                                     status: result.status.rawValue, steps: String(steps.prefix(400)))
        lock.lock(); defer { lock.unlock() }
        var list = byConversation[conversation, default: []]
        list.append(item)
        if list.count > limit { list.removeFirst(list.count - limit) }
        byConversation[conversation] = list
    }

    /// Direct click/show outcomes and coding tasks also count as executed work for follow-ups.
    /// Only semantic descriptions are stored — never coordinates, window IDs or pids.
    public func recordClick(_ conversation: String, objective: String, app: String, outcome: String) {
        append(conversation, ExecutedObjective(objective: String(objective.prefix(200)), app: app,
                                               status: String(outcome.prefix(160)), steps: ""))
    }

    private func append(_ conversation: String, _ item: ExecutedObjective) {
        lock.lock(); defer { lock.unlock() }
        var list = byConversation[conversation, default: []]
        list.append(item)
        if list.count > limit { list.removeFirst(list.count - limit) }
        byConversation[conversation] = list
    }

    public func recent(_ conversation: String) -> [ExecutedObjective] {
        lock.lock(); defer { lock.unlock() }; return byConversation[conversation] ?? []
    }

    public func lastApp(_ conversation: String) -> String? { recent(conversation).last?.app }

    static let followUpPattern = try! NSRegularExpression(
        pattern: #"\b(that|this|it|the other|second|third|next|previous|again|back|continue|same|instead|different (approach|way)|another way|what happened|there|adhu|athu|innoru|marupadiyum|thirumba|again)\b"#,
        options: [.caseInsensitive])
    static let repeatPattern = try! NSRegularExpression(pattern: #"\b(again|once more|repeat|one more|marupadiyum|thirumba)\b"#, options: [.caseInsensitive])

    /// Personal 5.5.1 follow-up contract (`actions/desktop_agent.py`): a short contextual request
    /// binds to THIS conversation's most recent objective — not a list for the planner to guess
    /// from — and "again" means perform it exactly once more, with new evidence. Returns the
    /// rewritten objective and the app to reuse (revalidated by observation; never a stale pid).
    public func resolveFollowUp(_ goal: String, conversation: String) -> (objective: String, app: String?, isRepeat: Bool)? {
        let g = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let r = NSRange(g.startIndex..., in: g)
        guard g.split(separator: " ").count <= 14, Self.followUpPattern.firstMatch(in: g, range: r) != nil,
              let last = recent(conversation).last else { return nil }
        var out = "\(g)\n(Follow-up. Previous objective: \(last.objective.prefix(300)); last result: \(last.status.prefix(160))"
            + (last.steps.isEmpty ? ")" : "; its steps: \(last.steps.prefix(240)))")
        let rep = Self.repeatPattern.firstMatch(in: g, range: r) != nil
        if rep {
            out += "\n(The user wants the previous objective performed exactly ONCE more now. The window already showing its earlier result is not completion; perform it one time, then answer done citing the new evidence. Do not repeat it more than once.)"
        }
        return (out, last.app.isEmpty ? nil : last.app, rep)
    }

    /// Planner/voice context block. Empty when nothing ran in this conversation.
    public func contextBlock(_ conversation: String, max: Int = 4) -> String {
        let items = recent(conversation).suffix(max)
        guard !items.isEmpty else { return "" }
        return "Earlier objectives executed in THIS conversation (use them to resolve “again”, “change it back”, “now save it”, changed operands):\n"
            + items.map { "- \($0.objective) → \($0.status) in \($0.app)" + ($0.steps.isEmpty ? "" : " (steps: \($0.steps))") }.joined(separator: "\n")
    }
}

/// Honest description of what Thozha can perceive, computed from live permission state.
public struct ScreenCapabilities: Codable, Equatable, Sendable {
    public var accessibility: Bool
    public var screenRecording: Bool
    public var frontmostApp: String?
    public var visionAvailable: Bool       // a key/provider exists to interpret a capture
    public init(accessibility: Bool, screenRecording: Bool, frontmostApp: String?, visionAvailable: Bool) {
        self.accessibility = accessibility; self.screenRecording = screenRecording
        self.frontmostApp = frontmostApp; self.visionAvailable = visionAvailable
    }
    public var summary: String {
        let see = screenRecording && visionAvailable
        switch (accessibility, see) {
        case (true, true):
            return "Yes, when you ask. I can read the controls and text of the app in front through Accessibility, and take a one-off screenshot to look at the screen. I don't watch continuously."
        case (true, false):
            return screenRecording
                ? "Partly. I can read the controls and text of the app in front, and Screen Recording is allowed, but no vision-capable key is configured, so I can't interpret images."
                : "Partly. I can read the controls and text of the app in front through Accessibility, but Screen Recording permission is off, so I can't see images, video or pixels."
        case (false, true):
            return "Partly. I can take a screenshot when you ask, but Accessibility is off, so I can't read or operate controls."
        case (false, false):
            return "No. Accessibility and Screen Recording are both off for Thozha, so I can't see or operate your screen."
        }
    }
    public var toolResult: [String: Any] {
        ["accessibility": accessibility, "screen_recording": screenRecording, "frontmost_app": frontmostApp ?? "",
         "can_read_controls": accessibility, "can_capture_and_understand_pixels": screenRecording && visionAvailable,
         "continuous_watching": false, "summary": summary]
    }
}

/// Local recognition of questions about Thozha's own screen perception, so they are
/// answered from real state instead of a model guessing. Deliberately narrow; anything
/// else goes through normal routing.
public enum ScreenQuestion: Equatable, Sendable {
    case capability, describe
    public static func classify(_ text: String) -> ScreenQuestion? {
        let t = text.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let capability = [#"^(can|do|are) you (able to )?(see|view|look at|watch) (my |the )?(screen|display|desktop)$"#,
                          #"^(can|do) you have (access to|permission (to|for)) (see |view )?(my |the )?(screen|display)"#,
                          #"^(en|enoda|ennoda) screen(-?a| ah)? (paaka|paakka|paarka) mudiyuma$"#]
        if capability.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return .capability }
        let describe = [#"^what('s| is) (on|in) (my |the )?(screen|display)"#,
                        #"^(look at|describe|check) (my |the )?(screen|display)"#,
                        #"^what (am i|do you see) (looking at|on (my |the )?screen)"#,
                        #"screen(-?la| la| il)? (enna|ennaa) (irukku|iruku)"#]
        if describe.contains(where: { t.range(of: $0, options: .regularExpression) != nil }) { return .describe }
        return nil
    }
}
