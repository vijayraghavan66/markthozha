import Foundation

/// Ghost Mode: run work entirely in the background without touching the user's desktop.
///
/// Only surfaces that are genuinely isolated qualify:
/// - Thozha's own browser in a hidden, non-persistent agent tab (separate WebKit data store);
/// - coding in a Git worktree or Thozha-owned project folder;
/// - research and document drafting through the parallel Supervisor (files in a private workspace).
///
/// Native desktop applications share the one physical keyboard, mouse and focus. They are never
/// run in Ghost Mode; the user is asked to hand the task to the foreground instead.
public enum GhostMode {
    public enum Surface: String, Equatable, Sendable { case browser, coding, research, document }

    public enum Decision: Equatable, Sendable {
        /// Runs hidden on an isolated surface; no desktop input lease is taken.
        case background(Surface)
        /// Needs the shared desktop; must be explicitly moved to the foreground.
        case needsForeground(reason: String)
    }

    private static let codingWords = ["code", "function", "bug", "refactor", "unit test", "repository", "repo", "script", "compile", "swift", "python", "javascript", "typescript", "rust"]
    private static let documentWords = ["draft", "write a", "write an", "report", "memo", "summary", "summarise", "summarize", "outline", "essay", "brief", "document"]
    private static let researchWords = ["research", "investigate", "compare", "find out", "look into", "analyse", "analyze", "survey", "sources"]

    /// Decides where an objective can run in Ghost Mode, using the same surface router as the
    /// foreground path. Anything that names a native app or the desktop needs the foreground.
    public static func decide(_ objective: String) -> Decision {
        let s = objective.lowercased()
        let plan = SurfaceRouter.route(objective)
        if plan.steps.contains(.native) {
            return .needsForeground(reason: "it needs a Mac app on your desktop, which shares your keyboard, mouse and focus")
        }
        if plan.steps.contains(.browser) { return .background(.browser) }
        if codingWords.contains(where: { s.contains($0) }) { return .background(.coding) }
        if researchWords.contains(where: { s.contains($0) }) { return .background(.research) }
        if documentWords.contains(where: { s.contains($0) }) { return .background(.document) }
        return .needsForeground(reason: "it isn't clear it can be done without your desktop")
    }
}

/// Resource budget for concurrent background workloads.
public enum BackgroundWorkload {
    /// Each agent browser tab is a separate WebKit web-content process; cap them by memory/thermal headroom.
    public static func browserAgentLimit(recommended: Int, hardCap: Int = 3) -> Int {
        max(1, min(hardCap, recommended))
    }

    /// Whether another browser agent may start now.
    public static func canStartBrowserAgent(running: Int, recommended: Int) -> Bool {
        running < browserAgentLimit(recommended: recommended)
    }
}
