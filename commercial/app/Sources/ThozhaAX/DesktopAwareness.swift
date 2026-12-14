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
        public var omittedCount = 0
        public var active: BrowserTab? { tabs.first(where: \.active) }
    }
    public var scope = "unfiltered (local only)"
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
        o["observation_scope"] = scope
        let withheld = browsers.reduce(0) { $0 + $1.omittedCount }
        if withheld > 0 { o["tabs_withheld"] = withheld }
        return o
    }

    /// Provider-bound view (P0 privacy). Keeps only what is relevant to `request`:
    /// tabs whose title/host match a request term (or a browser named in it), never
    /// sensitive domains/apps, never selected text or focused values that look secret.
    /// `broad` = the user explicitly authorized wider observation for this request.
    public func scoped(to request: String, broad: Bool = false) -> DesktopSnapshot {
        var s = self
        let terms = ObservationPolicy.terms(request)
        let mentionsBrowser = browsers.contains { terms.contains($0.app.lowercased()) }
            || terms.contains { ["tab", "tabs", "browser", "website", "site", "page", "webpage"].contains($0) }
        s.browsers = browsers.map { b in
            var r = b
            r.tabs = b.tabs.filter { t in
                guard !ObservationPolicy.isSensitive(url: t.url, title: t.title) else { return false }
                if broad { return true }
                return ObservationPolicy.matches(t, terms: terms)
                    || (t.active && mentionsBrowser && terms.contains { ["active", "current", "this", "open"].contains($0) })
            }
            r.omittedCount = b.tabs.count - r.tabs.count
            // URL parameters (search terms, session ids, tokens) never leave the machine.
            r.tabs = r.tabs.map { var t = $0; t.url = ProviderBoundary.sanitizeURL(t.url); t.title = ObservationPolicy.redact(t.title); return t }
            return r
        }
        if !broad && !mentionsBrowser { s.browsers = s.browsers.filter { !$0.tabs.isEmpty } }
        if let a = activeApp, ObservationPolicy.isSensitiveApp(a) {
            s.windows = []; s.focus = nil; s.selectedText = nil
            // Say exactly why, so "can you see my VS Code?" gets a truthful answer instead of
            // looking like a perception failure. The user controls this per app.
            s.notes.append((ObservationPolicy.shareDenial(a) ?? "\(a) content is not shared.") + " Its titles and contents were not read.")
        } else if !broad {
            let wantsWindow = terms.contains { ["window", "screen", "app", "application", "using", "focused", "this", "selected", "selection"].contains($0) }
            if !wantsWindow { s.windows = s.windows.filter(\.focused).map { .init(title: ObservationPolicy.redact($0.title), focused: true) } }
        }
        if let v = s.focus?.value, ObservationPolicy.looksSecret(v) { s.focus?.value = nil }
        // Field contents only when the request is about the focused field / typing.
        if !broad, !terms.contains(where: { ["field", "typed", "text", "composer", "box", "input", "draft", "wrote", "written"].contains($0) }) {
            s.focus?.value = nil
        }
        if let sel = s.selectedText, ObservationPolicy.looksSecret(sel) || !terms.contains(where: { ["selected", "selection", "this", "highlighted"].contains($0) }) {
            s.selectedText = nil
        }
        s.runningApps = runningApps.filter { !ObservationPolicy.isSensitiveApp($0) }
        s.scope = broad ? "broad (explicitly authorized)" : "relevant only"
        return s
    }

    /// One-paragraph context for the router/planner prompts (untrusted screen text is fenced by callers).
    /// Call on a `scoped(to:)` snapshot before sending to any external provider.
    public var promptSummary: String {
        var lines = ["Active app: \(activeApp ?? "unknown")"]
        if let w = windows.first(where: \.focused) ?? windows.first { lines.append("Front window: \(w.title)") }
        if let f = focus { lines.append("Focused: \(f.role) “\(f.label)”") }
        for b in browsers {
            if let e = b.error { lines.append("\(b.app): tabs unavailable (\(e))"); continue }
            let act = b.active.map { "active “\($0.title)” \($0.url)" } ?? "active tab not relevant (withheld)"
            let others = b.tabs.filter { !$0.active }.prefix(15).map { "#\($0.index) “\($0.title)” \(URL(string: $0.url)?.host ?? "")" }
            lines.append("\(b.app): \(act); relevant: \(others.isEmpty ? "none" : others.joined(separator: ", ")); \(b.omittedCount) unrelated tabs withheld")
        }
        lines.append("Observation scope: \(scope)")
        return ProviderBoundary.scrub(lines.joined(separator: "\n"))
    }
}

/// Provider-bound context filtering rules. Defaults are conservative; user-configurable
/// exclusions are read from `ObservationPolicy.userExcludedDomains/Apps` (UserDefaults).
public enum ObservationPolicy {
    static let defaultSensitiveDomains = BrowserPrivacyPolicy.defaultSensitiveDomains
    /// Password managers: never observed, controlled or shared. No grant can enable them.
    public static let alwaysBlockedApps = ["1Password", "Keychain Access", "Bitwarden", "LastPass", "Passwords"]
    /// Development, chat and mail apps: off until the user grants control and/or sharing per app
    /// in Settings › Privacy & memory › App permissions.
    public static let askFirstApps = ["Visual Studio Code", "Code", "Zoho Code", "IntelliJ IDEA", "Cursor", "Xcode",
        "Terminal", "iTerm2", "Zoho", "Cliq", "Slack", "Microsoft Outlook", "Microsoft Teams"]
    public static var userExcludedDomains: [String] { BrowserPrivacyPolicy.userExcludedDomains }
    public static var userExcludedApps: [String] { UserDefaults.standard.stringArray(forKey: "privacy.excludedApps") ?? [] }
    /// Per-app grants. `control` = local Accessibility clicks/typing; `share` = app content (text,
    /// titles, screenshots) sent to Gemini. The two are independent.
    static let controlGrantKey = "privacy.controlGrantedApps", shareGrantKey = "privacy.shareGrantedApps"
    public static var controlGrantedApps: [String] { UserDefaults.standard.stringArray(forKey: controlGrantKey) ?? [] }
    public static var shareGrantedApps: [String] { UserDefaults.standard.stringArray(forKey: shareGrantKey) ?? [] }

    static func canonical(_ s: String) -> String {
        let l = s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if ["code", "visual studio code", "com.microsoft.vscode"].contains(l) { return "visual studio code" }
        return l
    }
    static func same(_ a: String, _ b: String) -> Bool { canonical(a) == canonical(b) }
    public static func isAlwaysBlocked(_ name: String) -> Bool {
        (alwaysBlockedApps + userExcludedApps).contains { same($0, name) }
    }
    public static func isAskFirst(_ name: String) -> Bool { askFirstApps.contains { same($0, name) } }
    public static func controlGranted(_ name: String) -> Bool { controlGrantedApps.contains { same($0, name) } }
    public static func shareGranted(_ name: String) -> Bool { shareGrantedApps.contains { same($0, name) } }
    public static func setGrant(_ name: String, control: Bool? = nil, share: Bool? = nil) {
        let d = UserDefaults.standard
        if let control {
            var list = controlGrantedApps.filter { !same($0, name) }
            if control { list.append(name) }
            d.set(list, forKey: controlGrantKey)
        }
        if let share {
            var list = shareGrantedApps.filter { !same($0, name) }
            if share { list.append(name) }
            d.set(list, forKey: shareGrantKey)
        }
    }
    /// Accessibility control (clicks, typing, menus) of this app is refused. Returns the reason, or nil.
    public static func controlDenial(_ name: String) -> String? {
        if isAlwaysBlocked(name) { return "\(name) is always blocked for control (password manager or your own exclusion list)." }
        if isAskFirst(name), !controlGranted(name) {
            return "Control of \(name) is off. Turn on Control for \(name) in Settings › Privacy & memory › App permissions, then try again."
        }
        return nil
    }
    /// Sharing this app's content with Gemini (text, titles, screenshots) is refused. Returns the reason, or nil.
    public static func shareDenial(_ name: String) -> String? {
        if isAlwaysBlocked(name) { return "\(name) is always blocked from observation (password manager or your own exclusion list)." }
        if isAskFirst(name), !shareGranted(name) {
            return "Sharing \(name) with Gemini is off. Turn on Share for \(name) in Settings › Privacy & memory › App permissions to let Thozha read it."
        }
        return nil
    }

    static let stop: Set<String> = ["the", "a", "an", "is", "are", "in", "on", "to", "of", "my", "me", "and", "or", "for", "it",
        "open", "what", "which", "can", "you", "please", "with", "do", "does", "there", "any", "go", "show", "i", "at"]
    public static func terms(_ s: String) -> Set<String> {
        let words = s.lowercased().split { !$0.isLetter && !$0.isNumber && $0 != "." }.map(String.init)
        var t = Set(words.filter { $0.count > 1 })
        t.formUnion(["open", "this"].filter { words.contains($0) })
        return t
    }
    static func matches(_ t: BrowserTab, terms: Set<String>) -> Bool {
        let host = (URL(string: t.url)?.host ?? "").lowercased().replacingOccurrences(of: "www.", with: "")
        let title = t.title.lowercased()
        let browserNames: Set<String> = ["dia", "safari", "chrome", "arc", "edge", "brave", "browser", "tab", "tabs", "active", "current", "website", "site", "page"]
        let hostTokens = Set(host.split(separator: ".").map(String.init))
        let titleTokens = Set(title.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return terms.contains { w in
            guard !stop.contains(w), !browserNames.contains(w), w.count >= 3 else { return false }
            return hostTokens.contains(w) || host == w || titleTokens.contains(w)
        }
    }
    public static func isSensitive(url: String, title: String) -> Bool {
        BrowserPrivacyPolicy.isSensitive(url: url, title: title)
    }
    /// True when the app's content must not be read or sent to a provider (share not permitted).
    public static func isSensitiveApp(_ name: String) -> Bool { shareDenial(name) != nil }
    /// True when Accessibility control of the app must be refused (control not permitted).
    public static func isControlBlocked(_ name: String) -> Bool { controlDenial(name) != nil }
    /// Heuristic secret detector: API keys, tokens, card numbers, private keys, passwords.
    public static func looksSecret(_ s: String) -> Bool {
        let l = s.lowercased()
        if ["password", "passwd", "secret", "api_key", "apikey", "token", "bearer ", "-----begin", "private key"].contains(where: l.contains) { return true }
        let patterns = [#"\b(sk|pk|rk|ghp|gho|xox[abp]|AIza)[-_A-Za-z0-9]{16,}"#, #"\b(?:\d[ -]?){13,19}\b"#, #"[A-Za-z0-9+/=_-]{40,}"#]
        return patterns.contains { s.range(of: $0, options: .regularExpression) != nil }
    }
    static func redact(_ title: String) -> String { looksSecret(title) ? "[redacted]" : title }
}

public enum DesktopAwareness {
    /// `includeTabs` costs one Apple Event per running browser (~50–300 ms each).
    public static func snapshot(includeTabs: Bool = true, browserFilter: String? = nil,
                                activeTabOnly: Bool = false) async -> DesktopSnapshot {
        let t0 = Date()
        var s = DesktopSnapshot()
        let me = ProcessInfo.processInfo.processIdentifier
        if let browserFilter {
            s.runningApps = [browserFilter]
        } else {
            let apps = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated }
            s.runningApps = apps.compactMap(\.localizedName)
        }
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
            let browsers = BrowserController.running().filter { browser in
                browserFilter.map { browser.app.caseInsensitiveCompare($0) == .orderedSame } ?? true
            }
            s.browsers = await Task.detached {
                browsers.map { b in
                    do {
                        let tabs = activeTabOnly ? (try b.current()).map { [$0] } ?? [] : try b.tabs()
                        return DesktopSnapshot.BrowserState(app: b.app, tabs: tabs, error: nil)
                    }
                    catch { return DesktopSnapshot.BrowserState(app: b.app, tabs: [], error: Self.explain(error, browser: b.app)) }
                }
            }.value
        }
        s.elapsedMS = Int(Date().timeIntervalSince(t0) * 1000)
        return s
    }

    /// Only a browser explicitly named by the user is included in a provider-bound
    /// snapshot. This prevents unrelated active browser profiles from being read.
    public static func namedBrowser(in request: String) -> String? {
        let words = Set(request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        if words.contains("dia") { return "Dia" }
        if words.contains("safari") { return "Safari" }
        if words.contains("chrome") { return "Google Chrome" }
        if request.range(of: #"\bArc\b"#, options: .regularExpression) != nil { return "Arc" }
        if words.contains("edge") { return "Microsoft Edge" }
        if words.contains("brave") { return "Brave Browser" }
        return nil
    }

    public static func explicitlyRequestsBrowserPage(_ request: String) -> Bool {
        let words = Set(request.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init))
        return !words.isDisjoint(with: ["tab", "tabs", "page", "webpage", "website", "site", "form", "link"])
    }

    static func explain(_ e: Error, browser: String) -> String {
        let m = "\(e)"
        if m.contains("-1743") || m.lowercased().contains("not authorized") || m.lowercased().contains("not allowed") {
            return "macOS Automation permission for \(browser) is not granted (System Settings › Privacy & Security › Automation)"
        }
        return m
    }
}
