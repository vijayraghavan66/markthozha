import Foundation

/// Adapts one Beta 2 `PlannedStep` to the existing paired browser companion
/// (`BrowserExtensionEnvironment`): fresh tab-scoped observation → semantic element match →
/// companion action. Site permissions, sensitive-site exclusion and stale-token checks stay in
/// the companion path; this adapter only translates the step.
public struct BrowserStepAdapter: Sendable {
    let env: BrowserExtensionEnvironment
    public init(env: BrowserExtensionEnvironment) { self.env = env }

    public func observeSummary() async -> WorldState? {
        guard let obs = try? await env.observe(app: nil) else { return nil }
        let lines = obs.elements.prefix(120).map { "\($0.role) “\($0.label)”\($0.value.map { " = \($0.prefix(60))" } ?? "")" }
        return WorldState(frontApp: obs.app, windowTitle: obs.window, summary: lines.joined(separator: "\n"),
                          signature: lines.joined().hashValue)
    }

    static func score(_ e: UIElement, _ target: String) -> Int {
        let l = e.label.lowercased(), t = target.lowercased().trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, e.enabled else { return 0 }
        if l == t { return 100 }
        if l.hasPrefix(t) { return 80 }
        if l.contains(t) { return 60 }
        let words = t.split(separator: " ").filter { $0.count > 2 }
        let hits = words.filter { l.contains($0) }.count
        return words.isEmpty ? 0 : 40 * hits / words.count
    }

    public func run(_ step: PlannedStep) async -> Result<String, StepFailure> {
        guard let kind = StepIntent.Kind(rawValue: step.intent) else { return .failure(.init("plan", "Unknown intent.")) }
        do {
            let obs = try await env.observe(app: nil)
            let plan: PlanStep
            var element: UIElement?
            switch kind {
            case .navigateWeb:
                plan = PlanStep(action: obs.elements.isEmpty ? "open_tab" : "navigate", target: step.target)
            case .scroll:
                plan = PlanStep(action: "scroll", target: "", text: step.target.lowercased().contains("up") ? "up" : "down")
            case .keyboardShortcut:
                plan = PlanStep(action: "key", target: step.target)
            case .locateAndActivate, .enterText:
                let best = obs.elements.map { ($0, Self.score($0, step.target)) }.filter { $0.1 >= 40 }.max { $0.1 < $1.1 }
                guard let hit = best?.0 else { return .failure(.init("not_found", "No page element matches “\(step.target)”.")) }
                element = hit
                if hit.role == "browser-tab" { plan = PlanStep(action: "activate_tab", target: hit.label) }
                else if kind == .enterText { plan = PlanStep(action: "type", target: hit.label, text: step.text ?? "") }
                else { plan = PlanStep(action: "press", target: hit.label) }
            case .readState:
                return .success(obs.elements.prefix(60).map { "\($0.role) \($0.label)" }.joined(separator: "\n"))
            default:
                return .failure(.init("unsupported", "The browser companion cannot do \(kind.rawValue)."))
            }
            return try await env.perform(plan, on: element, in: obs)
                ? .success("Browser \(plan.action) “\(plan.target)”")
                : .failure(.init("browser", "The companion did not confirm \(plan.action)."))
        } catch {
            return .failure(.init("browser", "\(error)"))
        }
    }
}
