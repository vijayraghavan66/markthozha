import Foundation

/// Spec F-LEARN. Reviewed, parameterised, semantic skills. A demonstration is
/// captured as semantic events (role + label + menu path), never coordinates.
public struct DemoEvent: Codable, Equatable, Sendable {
    public var app: String; public var action: String; public var target: String; public var typed: String?; public var secure: Bool
    public init(app: String, action: String, target: String, typed: String? = nil, secure: Bool = false) {
        self.app = app; self.action = action; self.target = target; self.typed = typed; self.secure = secure
    }
}

public struct Skill: Codable, Equatable, Sendable, Identifiable {
    public enum Status: String, Codable, Sendable { case proposed, active, disabled }
    public var id: String
    public var name: String
    public var app: String
    public var parameters: [String]
    public var steps: [PlanStep]       // text may contain {param}
    public var status: Status
    public var version: Int
    public var history: [[PlanStep]]
    public var runs: Int
    public var verifiedRuns: Int
}

public enum SkillError: Error, Equatable { case notActive, missingParameter(String), invalidImport(String) }

public final class SkillStore: @unchecked Sendable {
    private let store: JSONStore<[Skill]>; private var skills: [Skill]; private let lock = NSLock()
    public init(paths: AppPaths) { store = JSONStore(url: paths.file("skills.json")); skills = store.load(default: []) }
    private func mutate<T>(_ b: (inout [Skill]) -> T) -> T { lock.lock(); defer { lock.unlock() }; let r = b(&skills); try? store.save(skills); return r }
    public var all: [Skill] { lock.lock(); defer { lock.unlock() }; return skills }

    /// Creates an explicitly authored draft. Inputs are supplied in the Skills
    /// UI; this path observes no global mouse, keyboard or application events.
    @discardableResult
    public func createDraft(name: String, app: String, steps: [PlanStep]) throws -> Skill {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let app = app.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 80, !app.isEmpty, app.count <= 120,
              (1...40).contains(steps.count),
              steps.allSatisfy({ ["press", "menu", "type"].contains($0.action) }) else {
            throw SkillError.invalidImport("Provide a name, one application and 1–40 supported steps.")
        }
        try PlanValidator.validate(Plan(steps: steps))
        let pattern = try NSRegularExpression(pattern: #"\{([A-Za-z][A-Za-z0-9_]*)\}"#)
        var parameters: [String] = []
        for step in steps {
            let text = step.text ?? ""
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) {
                    let key = String(text[range]); if !parameters.contains(key) { parameters.append(key) }
                }
            }
        }
        let skill = Skill(id: newID("skill"), name: name, app: app, parameters: parameters, steps: steps,
                          status: .proposed, version: 1, history: [], runs: 0, verifiedRuns: 0)
        mutate { $0.append(skill) }
        return skill
    }

    /// Builds a proposed skill. Secure-field input is dropped; typed text becomes a parameter.
    @discardableResult
    public func propose(name: String, from events: [DemoEvent]) -> Skill {
        var params: [String] = []
        let steps: [PlanStep] = events.compactMap { e in
            if e.secure { return nil }
            if e.action == "type" {
                let p = "text\(params.count + 1)"; params.append(p)
                return PlanStep(action: "type", target: e.target, text: "{\(p)}")
            }
            return PlanStep(action: e.action, target: e.target)
        }
        let apps = Set(events.filter { !$0.secure }.map(\.app))
        let s = Skill(id: newID("skill"), name: name, app: apps.count == 1 ? (apps.first ?? "") : "", parameters: params,
                      steps: steps, status: .proposed, version: 1, history: [], runs: 0, verifiedRuns: 0)
        mutate { $0.append(s) }; return s
    }

    /// Proposes a skill from a *verified* objective run so the next identical
    /// request can replay locally without a planner call. Only executed/verified
    /// steps are kept; typed text becomes a parameter. Lands as `proposed`.
    @discardableResult
    public func proposeFromTrace(name: String, app: String, trace: [TraceEntry]) -> Skill? {
        let ok: Set<StepOutcome> = [.executed, .verified]
        let events = trace.filter { ok.contains($0.outcome) }.map {
            DemoEvent(app: app, action: $0.step.action, target: $0.step.target, typed: $0.step.text)
        }
        // Key events can contain literal text or shortcuts; replaying them with
        // the text omitted would silently produce a different workflow.
        guard !events.isEmpty, events.allSatisfy({ ["press", "menu", "type", "open_app"].contains($0.action) }) else { return nil }
        var s = propose(name: name, from: events)
        // Keep expectations from the verified run so replay can check each step.
        let expects = trace.filter { ok.contains($0.outcome) }.map { $0.step.expect }
        mutate { all in if let i = all.firstIndex(where: { $0.id == s.id }) {
            for j in all[i].steps.indices where j < expects.count { all[i].steps[j].expect = expects[j] }
            s = all[i] } }
        return s
    }

    public func approve(_ id: String) { mutate { s in if let i = s.firstIndex(where: { $0.id == id }),
        !s[i].app.isEmpty, !s[i].name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        s[i].steps.count <= 40, s[i].steps.allSatisfy({ ["press", "menu", "type", "open_app"].contains($0.action) }),
        (try? PlanValidator.validate(Plan(steps: s[i].steps))) != nil { s[i].status = .active } } }
    public func disable(_ id: String) { mutate { s in if let i = s.firstIndex(where: { $0.id == id }) { s[i].status = .disabled } } }
    public func delete(_ id: String) { mutate { $0.removeAll { $0.id == id } } }

    public func edit(_ id: String, steps: [PlanStep]) {
        mutate { s in if let i = s.firstIndex(where: { $0.id == id }) {
            s[i].history.append(s[i].steps); s[i].steps = steps; s[i].version += 1; s[i].status = .proposed } }
    }

    /// Update a reviewed draft atomically without accepting a stale editor.
    public func saveDraft(_ original: Skill, name: String, steps: [PlanStep]) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !original.app.isEmpty, (1...40).contains(steps.count),
              steps.allSatisfy({ ["press", "menu", "type", "open_app"].contains($0.action) }) else {
            throw SkillError.invalidImport("Name the workflow and keep 1–40 supported steps for one application.")
        }
        try PlanValidator.validate(Plan(steps: steps))
        var parameters: [String] = []
        let braces = try NSRegularExpression(pattern: #"\{([A-Za-z][A-Za-z0-9_]*)\}"#)
        for step in steps where step.action == "type" {
            // Parameters are substituted into text only, never into action or target strings.
            let text = step.text ?? ""
            for match in braces.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                if let range = Range(match.range(at: 1), in: text) {
                    let parameter = String(text[range]); if !parameters.contains(parameter) { parameters.append(parameter) }
                }
            }
        }
        lock.lock(); defer { lock.unlock() }
        guard let i = skills.firstIndex(where: { $0.id == original.id }), skills[i] == original,
              original.version < Int.max else { throw SkillError.invalidImport("The workflow changed. Reopen it before editing.") }
        var next = skills
        next[i].history.append(original.steps)
        next[i].steps = steps; next[i].name = name; next[i].parameters = parameters
        next[i].version += 1; next[i].status = .proposed
        try store.save(next); skills = next
    }

    public func recordRun(_ id: String, verified: Bool) {
        mutate { s in if let i = s.firstIndex(where: { $0.id == id }) { s[i].runs += 1; if verified { s[i].verifiedRuns += 1 } } }
    }

    /// Concrete steps for execution; only active skills may run.
    public func instantiate(_ skill: Skill, _ args: [String: String]) throws -> [PlanStep] {
        guard skill.status == .active else { throw SkillError.notActive }
        // The caller may hold a snapshot from before disable, edit or deletion.
        guard let current = all.first(where: { $0.id == skill.id }), current.status == .active,
              current.version == skill.version else { throw SkillError.notActive }
        let steps = try current.steps.map { st in
            var c = st
            if let template = c.text {
                let pattern = try NSRegularExpression(pattern: #"\{([A-Za-z][A-Za-z0-9_]*)\}"#)
                var cursor = template.startIndex
                var rendered = ""
                for match in pattern.matches(in: template, range: NSRange(template.startIndex..., in: template)) {
                    guard let full = Range(match.range, in: template), let name = Range(match.range(at: 1), in: template) else {
                        throw SkillError.invalidImport("invalid parameter range")
                    }
                    let key = String(template[name])
                    guard current.parameters.contains(key) else { throw SkillError.invalidImport("unknown parameter") }
                    guard let value = args[key] else { throw SkillError.missingParameter(key) }
                    rendered += template[cursor..<full.lowerBound] + value
                    cursor = full.upperBound
                }
                c.text = rendered + template[cursor...]
            }
            return c
        }
        do { try PlanValidator.validate(Plan(steps: steps)) } catch { throw SkillError.invalidImport("invalid steps") }
        return steps
    }

    public func match(_ request: String) -> Skill? { matchWithArgs(request)?.skill }

    /// Local (no model call) match of a request to an active skill. The skill
    /// name must appear as a whole phrase; for a single-parameter skill, text
    /// after the name (optionally after ":" or "with"/"saying") becomes the
    /// argument. Ambiguous matches (two skills equally long) return nil so the
    /// request falls through to normal routing rather than guessing.
    public func matchWithArgs(_ request: String) -> (skill: Skill, args: [String: String])? {
        var best: [(Skill, Range<String.Index>)] = []
        for s in all where s.status == .active {
            let n = NSRegularExpression.escapedPattern(for: s.name)
            guard !n.isEmpty, let r = request.range(of: "(?<![\\p{L}\\p{N}])\(n)(?![\\p{L}\\p{N}])", options: [.regularExpression, .caseInsensitive]) else { continue }
            let prefix = request[..<r.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard ["", "please", "thozha", "please thozha", "run", "run my", "please run", "please run my"].contains(prefix) else { continue }
            if s.parameters.isEmpty {
                let suffix = request[r.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                guard ["", "please", ".", "!"].contains(suffix) else { continue }
            }
            if let b = best.first, s.name.count < b.0.name.count { continue }
            if let b = best.first, s.name.count > b.0.name.count { best = [] }
            best.append((s, r))
        }
        guard best.count == 1, let (skill, range) = best.first else { return nil }
        if skill.parameters.isEmpty { return (skill, [:]) }
        guard skill.parameters.count == 1 else { return nil }
        var rest = String(request[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        rest = rest.replacingOccurrences(of: #"^(:|-|with|saying|that says)\s*"#, with: "", options: [.regularExpression, .caseInsensitive])
        rest = rest.trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' ").union(.whitespaces))
        guard !rest.isEmpty else { return nil }
        return (skill, [skill.parameters[0]: rest])
    }

    public func export(_ id: String) throws -> Data {
        guard let s = all.first(where: { $0.id == id }) else { throw SkillError.invalidImport("unknown") }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]; return try e.encode(s)
    }

    /// Imports always land as `proposed` (must be reviewed) and are validated.
    @discardableResult
    public func importSkill(_ data: Data) throws -> Skill {
        guard var s = try? JSONDecoder().decode(Skill.self, from: data) else { throw SkillError.invalidImport("not a skill") }
        let allowed: Set<String> = ["press", "menu", "type", "open_app"]
        guard s.steps.count <= 40, s.steps.allSatisfy({ allowed.contains($0.action) }) else { throw SkillError.invalidImport("disallowed step") }
        s.id = newID("skill"); s.status = .proposed; s.runs = 0; s.verifiedRuns = 0
        mutate { $0.append(s) }; return s
    }
}
