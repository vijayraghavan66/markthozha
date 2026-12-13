import AppKit
import ThozhaAX
import ThozhaCore

/// Spec F-BROWSER (direct). Verified browser operations shared by typed requests,
/// the local tier and Gemini Live's `browser` tool.
extension AppModel {
    /// Named browser, else the frontmost running browser, else the running one, else the default.
    nonisolated static func browser(named b: String?) -> BrowserController {
        if let b, let canon = LocalIntent.browsers[b.lowercased()] ?? BrowserController.supported.first(where: { $0.caseInsensitiveCompare(b) == .orderedSame }) {
            return BrowserController(app: canon)
        }
        if let f = NSWorkspace.shared.frontmostApplication?.localizedName, BrowserController.supported.contains(f) { return BrowserController(app: f) }
        let running = BrowserController.running()
        if running.count == 1 { return running[0] }
        let preferred = BrowserController.preferred()
        if running.contains(where: { $0.app == preferred.app }) || running.isEmpty { return preferred }
        return running[0]
    }

    /// Focus an existing tab by site/title and confirm it is now the active tab.
    func focusTabVerified(_ query: String, browser bc: BrowserController) async throws -> (TaskRecord.State, String) {
        guard let tab = try await off({ try bc.focus(matching: query) }) else {
            return (.failed, "No open \(bc.app) tab matches “\(query)”.")
        }
        let deadline = ContinuousClock.now + .seconds(2)
        repeat {
            if let cur = try await off({ try bc.current() }), cur.url == tab.url { return (.done, "Switched to “\(tab.title)” in \(bc.app) (confirmed: active tab).") }
            try await Task.sleep(for: .milliseconds(120))
        } while ContinuousClock.now < deadline
        return (.unverified, "Asked \(bc.app) to focus “\(tab.title)”; the active tab did not confirm it.")
    }

    /// Gemini Live `browser` tool. Every action is recorded as a task and verified against fresh tab state.
    func browserTool(_ o: [String: Any], conversation conv: String) async -> [String: Any] {
        let action = o["action"] as? String ?? ""
        let b = o["browser"] as? String
        let local: LocalAction?
        switch action {
        case "focus_tab":
            guard let q = o["query"] as? String, !q.isEmpty else { return ["status": "rejected", "error": "query required"] }
            local = .focusTab(query: q, browser: b)
        case "open_url", "new_tab_url":
            guard let s = o["url"] as? String, let u = LocalIntent.url(from: s) else { return ["status": "rejected", "error": "valid http(s) URL or known site required"] }
            local = .openURL(u, browser: b, newTab: action == "new_tab_url")
        case "back": local = .back(browser: b)
        case "forward": local = .forward(browser: b)
        case "close_tab": local = .closeTab(browser: b)
        case "previous_tab": local = .switchTab(offset: -1, browser: b)
        default: return ["status": "rejected", "error": "unknown action"]
        }
        guard let local else { return ["status": "rejected"] }
        let id = runLocalAction(local, text: "Browser: \(action) \(o["query"] as? String ?? o["url"] as? String ?? "")", conversation: conv)
        guard !id.isEmpty else { return ["status": "unavailable", "error": "Task storage is unavailable; browser action was not started."] }
        // Wait (bounded) for the verified outcome of the task just created.
        let deadline = ContinuousClock.now + .seconds(8)
        while ContinuousClock.now < deadline {
            if let t = tasks.get(id), t.state.isTerminal {
                return ["status": t.state.rawValue, "result": t.result ?? ""]
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return ["status": "pending", "note": "Still running; do not claim success."]
    }
}
