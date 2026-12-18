import Foundation

/// Dynamic interaction-method selection and safe self-correction for native computer control.
///
/// The engine plans semantic steps ("press Save"). When delivering one fails, this decides
/// whether a *different method* may be tried and which one, using only facts that prove the
/// first attempt never reached the app (so nothing consequential can run twice):
///
/// - Accessibility action on a live reference (default)
/// - The app's own menu command with the same title (menus are enabled-checked by AX)
/// - A re-bound Accessibility reference from a fresh observation (stale reference)
/// - Visual grounding (handled by the engine's existing visual-recovery path)
///
/// OCR text is never a target for Accessibility and never evidence of success.
public enum InteractionMethod: String, Sendable, Equatable {
    case accessibility, menu, rebind, visual, none
}

public enum InteractionStrategy {
    /// Failure categories that prove the action was *not delivered* to the target, so an
    /// alternative method cannot duplicate an effect.
    public static let undeliveredCategories: Set<String> = [
        "ax_target_unavailable", "ax_activation_timeout", "ax_observation_refresh_failed",
        "ax_target_changed", "ax_reference_expired", "browser_target_stale", "action_rejected_by_target",
    ]

    /// Categories where the UI itself moved (window/target changed) — a fresh observation is required first.
    public static let staleCategories: Set<String> = ["ax_target_changed", "ax_reference_expired", "browser_target_stale", "ax_observation_refresh_failed"]

    public static func isSafeToRetry(failureCategory: String?) -> Bool {
        guard let c = failureCategory else { return false }
        return undeliveredCategories.contains(c)
    }

    /// Enabled menu path whose last component names the same command as the target.
    /// Unique match only; never guesses between several menus.
    public static func menuEquivalent(for target: String, in obs: Observation) -> String? {
        let want = normalize(ObjectiveEngine.bareLabel(target))
        guard want.count >= 2 else { return nil }
        let hits = obs.menus.filter { $0.value }.keys.filter { path in
            let last = path.components(separatedBy: ">").last.map { normalize($0) } ?? ""
            return last == want
        }
        return hits.count == 1 ? hits.first : nil
    }

    /// Chooses the next method after `failedMethods` for this step. Pure and deterministic.
    public static func next(after failedMethods: [InteractionMethod], step: PlanStep, failureCategory: String?,
                            fresh: Observation, element: UIElement?) -> InteractionMethod {
        guard ["press", "click"].contains(step.action), isSafeToRetry(failureCategory: failureCategory) else { return .none }
        let tried = Set(failedMethods)
        if staleCategories.contains(failureCategory ?? ""), !tried.contains(.rebind),
           let element, element.role != OCRAugmentedEnvironment.role { return .rebind }
        if !tried.contains(.menu), menuEquivalent(for: step.target, in: fresh) != nil { return .menu }
        if !tried.contains(.visual), ObjectiveEngine.allowsVisualRecovery(in: fresh) { return .visual }
        return .none
    }

    static func normalize(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "")
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: "\"“”")))
    }
}

/// Independent outcome verification: decides whether a step's claimed success is backed by
/// evidence from a fresh observation that the planner did not author. OCR-only changes never count.
public enum OutcomeVerifier {
    public enum Verdict: Equatable, Sendable { case verified(String), noEvidence, contradicted(String) }

    public static func verify(step: PlanStep, before: Observation, after: Observation) -> Verdict {
        if after.ownedByAssistant { return .contradicted("Thozha's own window is in front") }
        if before.appTerminated != true, after.appTerminated == true, step.action != "menu" || !step.target.lowercased().contains("quit") {
            return .contradicted("application \(after.app) quit unexpectedly")
        }
        if let exp = step.expect?.lowercased(), !exp.isEmpty, after.newlyHas(exp, since: before) { return .verified(exp) }
        // Structural effect, computed on AX-only views so OCR noise cannot fake progress.
        if let effect = ObjectiveEngine.stepEffect(before: stripOCR(before), after: stripOCR(after), step: step) { return .verified(effect) }
        return .noEvidence
    }

    static func stripOCR(_ o: Observation) -> Observation {
        var c = o; c.elements = o.elements.filter { $0.role != OCRAugmentedEnvironment.role }; return c
    }
}
