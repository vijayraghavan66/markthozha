import Foundation

/// Teach Once: an explicitly started, bounded demonstration session that turns *semantic*
/// observation changes into an editable, parameterised workflow draft.
///
/// Privacy rules enforced here (not by callers):
/// - Nothing is recorded unless `start` was called and the session is active; `stop` ends it.
/// - Only apps named at start are recorded; anything else is dropped as unrelated activity.
/// - Secure fields and credential-like text are never stored; password-manager apps are refused.
/// - No coordinates, pixels or keystroke streams: events are (app, action, control label, menu path).
/// - Sessions auto-expire so a forgotten session cannot record indefinitely.
public final class DemonstrationSession: @unchecked Sendable {
    public enum State: Equatable, Sendable { case idle, recording, finished }
    public struct Step: Equatable, Sendable {
        public var app: String
        public var action: String     // press | menu | type | open_app
        public var target: String
        public var text: String?
        public var expect: String?
    }

    public static let blockedApps = ["1Password", "Keychain Access", "Bitwarden", "LastPass", "Passwords"]
    public static let maxSteps = 40
    public static let maxDuration: TimeInterval = 15 * 60

    private let lock = NSLock()
    public private(set) var state: State = .idle
    private var apps: [String] = []
    private var startedAt = Date.distantPast
    private var steps: [Step] = []
    public private(set) var dropped = 0

    public init() {}

    public func start(apps: [String], now: Date = Date()) throws {
        let clean = apps.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard !clean.isEmpty else { throw SkillError.invalidImport("Name the app(s) you will demonstrate in.") }
        if let bad = clean.first(where: { a in Self.blockedApps.contains { FailureDiagnoser.sameApp($0, a) } }) {
            throw SkillError.invalidImport("\(bad) can't be used in a demonstration.")
        }
        lock.withLock { state = .recording; self.apps = clean; startedAt = now; steps = []; dropped = 0 }
    }

    public var isRecording: Bool { lock.withLock { state == .recording } }
    public var recorded: [Step] { lock.withLock { steps } }

    private func accept(app: String, now: Date) -> Bool {
        guard state == .recording else { return false }
        if now.timeIntervalSince(startedAt) > Self.maxDuration { state = .finished; return false }
        guard apps.contains(where: { FailureDiagnoser.sameApp($0, app) }) else { dropped += 1; return false }
        guard steps.count < Self.maxSteps else { dropped += 1; return false }
        return true
    }

    /// Derive the semantic step the user performed from two consecutive observations of a
    /// demonstrated app. Only explicit user-visible changes become steps.
    public func observe(before: Observation, after: Observation, now: Date = Date()) {
        lock.withLock {
            guard accept(app: after.app, now: now) else { return }
            if !FailureDiagnoser.sameApp(before.app, after.app) {
                steps.append(.init(app: after.app, action: "open_app", target: after.app, text: nil, expect: "app:\(after.app.lowercased())"))
                return
            }
            // Edited text fields → a type step; text becomes a parameter in the draft. Secure fields never appear.
            let beforeVals = Dictionary(before.elements.map { ($0.id, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
            for e in after.elements where ["textfield", "textarea", "textbox", "searchfield", "combobox"].contains(e.role.lowercased()) {
                guard e.role.lowercased() != "securetextfield", let v = e.value, v != beforeVals[e.id] ?? "", !v.isEmpty else { continue }
                if Redactor.redact(v) != v || MemoryStore.looksSecret(v) { dropped += 1; continue }
                let target = e.label.isEmpty ? (e.context ?? e.role) : e.label
                if let last = steps.last, last.action == "type", last.target == target { steps.removeLast() }
                steps.append(.init(app: after.app, action: "type", target: target, text: String(v.prefix(500)), expect: nil))
            }
            // A newly checked menu item or new window/dialog after a press is recorded by the caller via `recordCommand`.
            if before.window != after.window, let last = steps.indices.last, steps[last].expect == nil, steps[last].action != "type" {
                steps[last].expect = "window:\(after.window.lowercased())"
            }
        }
    }

    /// The command the user invoked (from an AX notification or menu tracking), as a semantic label.
    public func recordCommand(app: String, action: String, target: String, now: Date = Date()) {
        guard ["press", "menu"].contains(action), !target.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        lock.withLock {
            guard accept(app: app, now: now) else { return }
            if Redactor.redact(target) != target { dropped += 1; return }
            steps.append(.init(app: app, action: action, target: String(target.prefix(120)), text: nil, expect: nil))
        }
    }

    public func stop() -> [Step] { lock.withLock { state = .finished; return steps } }

    /// Convert to an editable skill draft. Typed values become `{param}` inputs; values equal to
    /// a filename stem are generalized too, so the workflow adapts to new filenames.
    public static func draft(name: String, steps: [Step], into store: SkillStore) throws -> Skill {
        guard !steps.isEmpty else { throw SkillError.invalidImport("Nothing was demonstrated.") }
        let apps = Array(Set(steps.map(\.app)))
        guard apps.count == 1, let app = apps.first else {
            // Multi-app demonstrations become one draft per app would lose ordering; refuse honestly.
            throw SkillError.invalidImport("This demonstration spans \(apps.count) apps. Teach each app's part separately for now.")
        }
        var n = 0
        let planSteps: [PlanStep] = steps.filter { $0.action != "open_app" }.map { s in
            if s.action == "type" {
                n += 1
                let key = parameterName(for: s.target, index: n)
                return PlanStep(action: "type", target: s.target, text: "{\(key)}", expect: nil)
            }
            return PlanStep(action: s.action, target: s.target, text: nil, expect: s.expect)
        }
        return try store.createDraftAllowingExpectations(name: name, app: app, steps: planSteps)
    }

    static func parameterName(for label: String, index: Int) -> String {
        let words = label.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(2)
        let base = words.joined(separator: "_")
        guard let f = base.first, f.isLetter else { return "input\(index)" }
        return String(base.prefix(24)) + (index > 1 ? "\(index)" : "")
    }
}

extension SkillStore {
    /// Draft creation keeping per-step expectations (verification criteria) from a demonstration.
    public func createDraftAllowingExpectations(name: String, app: String, steps: [PlanStep]) throws -> Skill {
        let stripped = steps.map { PlanStep(action: $0.action, target: $0.target, text: $0.text) }
        let s = try createDraft(name: name, app: app, steps: stripped)
        guard steps.contains(where: { $0.expect != nil }) else { return s }
        try saveDraft(s, name: s.name, steps: steps)
        return all.first { $0.id == s.id } ?? s
    }
}
