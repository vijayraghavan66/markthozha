import AppKit
import ApplicationServices
import ThozhaCore

/// Spec F-AWARE. A bounded, read-only snapshot of what is actually on the computer:
/// running apps, the active app and its windows, the focused control, selected text
/// and the tabs of running browsers. Every field is observed, never inferred. Fields
/// that need a permission that is missing are reported as unavailable, not guessed.
/// Secure text fields are never read. Browser tabs need Automation consent per browser.
public struct DesktopSnapshot: Sendable {
    public struct Window: Sendable { public var title: String; public var focused: Bool }
    public struct Focus: Sendable { public var role: String; public var label: String; public var value: String? }
    public struct BrowserState: Sendable {
        public var app: String
        public var tabs: [BrowserTab]
        public var error: String?
        public var active: BrowserTab? { tabs.first(where: \.active) }
    }
    public var runningApps: [String] = []
    public var activeApp: String?
    public var windows: [Window] = []
    public var focus: Focus?
    public var selectedText: String?
    public var browsers: [BrowserState] = []
    public var accessibility = false
    public var notes: [String] = []
    public var elapsedMS = 0

    /// Compact JSON-able form for tools and prompts. Tab lists are capped so a
    /// 45-tab window doesn't flood the model; the active tab is always included.
    public func toolResult(maxTabs: Int = 25) -> [String: Any] {
        var o: [String: Any] = ["running_apps": runningApps, "active_app": activeApp ?? "",
                                "accessibility": accessibility, "observed_ms": elapsedMS]
        o["windows"] = windows.prefix(12).map { ["title": $0.title, "focused": $0.focused] }
        if let f = focus { o["focused_element"] = ["role": f.role, "label": f.label, "value": f.value ?? ""] }
        if let s = selectedText { o["selected_text"] = s }
        o["browsers"] = browsers.map { b -> [String: Any] in
            var r: [String: Any] = ["app": b.app, "tab_count": b.tabs.count]
            if let e = b.error { r["error"] = e }
            if let a = b.active { r["active_tab"] = ["index": a.index, "title": a.title, "url": a.url] }
            r["tabs"] = Array(b.tabs.prefix(maxTabs)).map { ["index": $0.index, "title": $0.title, "url": $0.url, "active": $0.active] }
            if b.tabs.count > maxTabs { r["tabs_truncated"] = true }
            return r
        }
        if !notes.isEmpty { o["notes"] = notes }
        return o
    }

    /// One-paragraph context for the router/planner prompts (untrusted screen text is fenced by callers).
    public var promptSummary: String {
        var lines = ["Active app: \(activeApp ?? "unknown")"]
        if let w = windows.first(where: \.focused) ?? windows.first { lines.append("Front window: \(w.title)") }
        if let f = focus { lines.append("Focused: \(f.role) “\(f.label)”") }
        for b in browsers {
            if let e = b.error { lines.append("\(b.app): tabs unavailable (\(e))"); continue }
            let act = b.active.map { "active “\($0.title)” \($0.url)" } ?? "no active tab"
            let others = b.tabs.filter { !$0.active }.prefix(15).map { URL(string: $0.url)?.host ?? $0.title }
            lines.append("\(b.app): \(b.tabs.count) tabs, \(act); others: \(others.joined(separator: ", "))")
        }
        return lines.joined(separator: "\n")
    }
}

public enum DesktopAwareness {
    /// `includeTabs` costs one Apple Event per running browser (~50–300 ms each).
    public static func snapshot(includeTabs: Bool = true) async -> DesktopSnapshot {
        let t0 = Date()
        var s = DesktopSnapshot()
        let me = ProcessInfo.processInfo.processIdentifier
        let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated }
        s.runningApps = apps.compactMap(\.localizedName)
        s.accessibility = AXEnvironment.trusted
        // Thozha's own window is never "the active app" from the user's point of view.
        let front = NSWorkspace.shared.frontmostApplication
        let target = front?.processIdentifier == me ? (NSWorkspace.shared.menuBarOwningApplication.flatMap { $0.processIdentifier == me ? nil : $0 }) : front
        s.activeApp = target?.localizedName
        if s.accessibility, let ra = target {
            let root = AXUIElementCreateApplication(ra.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.5)
            let focusedWin: AXUIElement? = AXEnvironment.attr(root, kAXFocusedWindowAttribute)
            let focusedTitle: String? = focusedWin.flatMap { AXEnvironment.attr($0, kAXTitleAttribute) }
            for w in (AXEnvironment.attr(root, kAXWindowsAttribute) as [AXUIElement]? ?? []).prefix(20) {
                let t: String = AXEnvironment.attr(w, kAXTitleAttribute) ?? ""
                s.windows.append(.init(title: t, focused: t == focusedTitle && !t.isEmpty))
            }
            if let f: AXUIElement = AXEnvironment.attr(root, kAXFocusedUIElementAttribute) {
                let role: String = AXEnvironment.attr(f, kAXRoleAttribute) ?? ""
                let sub: String = AXEnvironment.attr(f, kAXSubroleAttribute) ?? ""
                let label = [AXEnvironment.attr(f, kAXTitleAttribute) as String?, AXEnvironment.attr(f, kAXDescriptionAttribute),
                             AXEnvironment.attr(f, kAXPlaceholderValueAttribute), AXEnvironment.attr(f, kAXHelpAttribute)]
                    .compactMap { $0 }.first { !$0.isEmpty } ?? ""
                let secure = sub == "AXSecureTextField"
                let value: String? = secure ? nil : (AXEnvironment.attr(f, kAXValueAttribute) as String?).map { String($0.prefix(500)) }
                s.focus = .init(role: role.replacingOccurrences(of: "AX", with: "").lowercased(), label: label, value: value)
                if !secure, let sel: String = AXEnvironment.attr(f, kAXSelectedTextAttribute), !sel.isEmpty {
                    s.selectedText = String(sel.prefix(2000))
                }
            }
        } else if !s.accessibility {
            s.notes.append("Accessibility is off: windows, focused control and selection are unavailable.")
        }
        if includeTabs {
            // Running browsers only; never launch one to look at it. NSAppleScript is not safe to run
            // concurrently (-1751), so browsers are read one after another, off the main thread.
            let browsers = BrowserController.running()
            s.browsers = await Task.detached {
                browsers.map { b in
                    do { return DesktopSnapshot.BrowserState(app: b.app, tabs: try b.tabs(), error: nil) }
                    catch { return DesktopSnapshot.BrowserState(app: b.app, tabs: [], error: Self.explain(error, browser: b.app)) }
                }
            }.value
        }
        s.elapsedMS = Int(Date().timeIntervalSince(t0) * 1000)
        return s
    }

    static func explain(_ e: Error, browser: String) -> String {
        let m = "\(e)"
        if m.contains("-1743") || m.lowercased().contains("not authorized") || m.lowercased().contains("not allowed") {
            return "macOS Automation permission for \(browser) is not granted (System Settings › Privacy & Security › Automation)"
        }
        return m
    }
}
