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
        let s = Skill(id: newID("skill"), name: name, app: events.first?.app ?? "", parameters: params,
                      steps: steps, status: .proposed, version: 1, history: [], runs: 0, verifiedRuns: 0)
        mutate { $0.append(s) }; return s
    }

    public func approve(_ id: String) { mutate { s in if let i = s.firstIndex(where: { $0.id == id }) { s[i].status = .active } } }
    public func disable(_ id: String) { mutate { s in if let i = s.firstIndex(where: { $0.id == id }) { s[i].status = .disabled } } }
    public func delete(_ id: String) { mutate { $0.removeAll { $0.id == id } } }

    public func edit(_ id: String, steps: [PlanStep]) {
        mutate { s in if let i = s.firstIndex(where: { $0.id == id }) {
            s[i].history.append(s[i].steps); s[i].steps = steps; s[i].version += 1; s[i].status = .proposed } }
    }

    public func recordRun(_ id: String, verified: Bool) {
        mutate { s in if let i = s.firstIndex(where: { $0.id == id }) { s[i].runs += 1; if verified { s[i].verifiedRuns += 1 } } }
    }

    /// Concrete steps for execution; only active skills may run.
    public func instantiate(_ skill: Skill, _ args: [String: String]) throws -> [PlanStep] {
        guard skill.status == .active else { throw SkillError.notActive }
        return try skill.steps.map { st in
            var c = st
            if var t = c.text {
                for p in skill.parameters where t.contains("{\(p)}") {
                    guard let v = args[p] else { throw SkillError.missingParameter(p) }
                    t = t.replacingOccurrences(of: "{\(p)}", with: v)
                }
                c.text = t
            }
            return c
        }
    }

    public func match(_ request: String) -> Skill? {
        let l = request.lowercased()
        return all.filter { $0.status == .active }.first { l.contains($0.name.lowercased()) }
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
