import Foundation

public enum BrowserPageRouting {
    /// An explicitly named browser-page objective is planned inside the scoped
    /// browser worker (the paired companion when available), never captured by
    /// a deterministic native shortcut such as a formatted site-search URL.
    public static func localAction(for objective: String, isExplicitBrowserPageRequest: Bool,
                                   knownApp: (String) -> String? = { _ in nil }) -> LocalAction? {
        guard !isExplicitBrowserPageRequest else { return nil }
        return LocalIntent.parse(objective, knownApp: knownApp)
    }
}

/// Spec F-INTENT (local tier). Deterministic understanding of common desktop and
/// browser objectives so they run without a reasoning call. Anything not
/// confidently parsed returns nil and goes to the model router unchanged.
/// Parsing is grammatical (verbs, connectors, site/URL forms), not a phrase list.
public enum LocalAction: Equatable, Sendable {
    case openApp(String)
    case openFolder(String)                         // absolute path
    /// A named folder that did not resolve to exactly one directory (missing or ambiguous);
    /// executed natively so the user gets the real reason, never a screenshot attempt.
    case openNamedFolder(name: String, parent: String?)
    case openURL(URL, browser: String?, newTab: Bool)
    case search(query: String, site: String?, browser: String?)
    case newTab(browser: String?)
    case back(browser: String?)
    case forward(browser: String?)
    case closeTab(browser: String?)
    case switchTab(offset: Int, browser: String?)   // -1 previous, +1 next
    /// Bring an already-open tab forward by site/title ("switch to the ChatGPT tab").
    case focusTab(query: String, browser: String?)
    /// App launch followed by work that still needs the planner.
    case openAppThen(String, rest: String)
}

public enum LocalIntent {
    public static let browsers: [String: String] = [
        "safari": "Safari", "chrome": "Google Chrome", "google chrome": "Google Chrome",
        "arc": "Arc", "edge": "Microsoft Edge", "microsoft edge": "Microsoft Edge", "brave": "Brave Browser",
        "dia": "Dia",
    ]

    /// A local launch substep must not be shown as if it completed the whole
    /// compound objective. The remaining work is tracked by the objective task.
    public static func completedLocalStepTitle(for action: LocalAction, originalObjective: String) -> String {
        if case .openAppThen(let app, _) = action { return "Open \(app)" }
        return originalObjective
    }
    /// Well-known site names → canonical host. Unknown names need an explicit domain.
    static let sites: [String: String] = [
        "youtube": "www.youtube.com", "google": "www.google.com", "gmail": "mail.google.com",
        "github": "github.com", "wikipedia": "www.wikipedia.org", "reddit": "www.reddit.com",
        "twitter": "x.com", "x": "x.com", "linkedin": "www.linkedin.com", "amazon": "www.amazon.com",
        "netflix": "www.netflix.com", "stack overflow": "stackoverflow.com", "stackoverflow": "stackoverflow.com",
        "chatgpt": "chatgpt.com", "maps": "maps.google.com", "google maps": "maps.google.com",
    ]
    static let searchURL: [String: String] = [
        "youtube": "https://www.youtube.com/results?search_query=",
        "google": "https://www.google.com/search?q=",
        "wikipedia": "https://en.wikipedia.org/w/index.php?search=",
        "github": "https://github.com/search?q=",
        "amazon": "https://www.amazon.com/s?k=",
    ]
    static let folders: [String: String] = [
        "downloads": "Downloads", "documents": "Documents", "desktop": "Desktop",
        "pictures": "Pictures", "music": "Music", "movies": "Movies", "home": "",
    ]

    /// `knownApp` answers whether a name is an installed app (injected for testability).
    public static func parse(_ raw: String, home: String = NSHomeDirectory(),
                             knownApp: (String) -> String? = { _ in nil }) -> LocalAction? {
        var t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        for p in ["please ", "can you ", "could you ", "hey thozha ", "thozha "] where t.lowercased().hasPrefix(p) { t.removeFirst(p.count) }
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !t.isEmpty, t.count < 160 else { return nil }
        let lower = t.lowercased()

        // Browser named anywhere ("in chrome", "open safari and ...").
        var browser: String?
        for (k, v) in browsers.sorted(by: { $0.key.count > $1.key.count })
        where lower.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: k) + #"\b"#, options: .regularExpression) != nil {
            browser = v; break
        }

        // Tab / history operations.
        let browserSuffix = #"(?: in (?:safari|dia|chrome|google chrome|arc|edge|microsoft edge|brave))?"#
        if m(lower, #"^(open |make )?(a )?new tab"# + browserSuffix + #"$"#) { return .newTab(browser: browser) }
        if m(lower, #"^(go )?back( a page)?"# + browserSuffix + #"$"#) { return .back(browser: browser) }
        if m(lower, #"^(go )?forward( a page)?"# + browserSuffix + #"$"#) { return .forward(browser: browser) }
        if m(lower, #"^close (this|the|current) tab"# + browserSuffix + #"$"#) { return .closeTab(browser: browser) }
        if m(lower, #"^(switch|go) (back )?to (the )?previous tab"# + browserSuffix + #"$"#) { return .switchTab(offset: -1, browser: browser) }
        if m(lower, #"^(switch|go) to (the )?next tab"# + browserSuffix + #"$"#) { return .switchTab(offset: 1, browser: browser) }
        if let r = cap(lower, #"^(?:switch|go back|go|jump) to (?:the |my )?(?:existing |open )?(.+?) tab"# + browserSuffix + #"$"#), r.count == 1,
           !["previous", "next", "last", "new"].contains(r[0]) { return .focusTab(query: r[0], browser: browser) }
        // "switch to chatgpt in dia" / "go to my youtube tab": a known site or named browser, no "tab" word.
        if let r = cap(lower, #"^(?:switch|jump|go back|return) to (?:the |my )?(?:existing |open )?(.+?)"# + browserSuffix + #"$"#), r.count == 1,
           !["previous", "next", "last", "new"].contains(r[0]), browser != nil || sites[r[0]] != nil { return .focusTab(query: r[0], browser: browser) }

        // Search: "search for X on youtube", "search youtube for X", "google X".
        if m(lower, #"\b(?:and then|then|and) (?:open|close|delete|remove|send|save|click|type|create|go|navigate)\b"#), lower.hasPrefix("search ") || lower.hasPrefix("google ") { return nil }
        if let r = cap(t, #"^search (?:for )?(.+?) on ([a-z ]+?)(?: in \w+)?$"#), r.count == 2, searchURL[r[1].lowercased()] != nil {
            return .search(query: r[0], site: r[1].lowercased(), browser: browser)
        }
        if let r = cap(t, #"^search ([a-z]+) for (.+?)(?: in \w+)?$"#), r.count == 2, searchURL[r[0].lowercased()] != nil {
            return .search(query: r[1], site: r[0].lowercased(), browser: browser)
        }
        if let r = cap(t, #"^(?:google|search for|search) (.+)$"#), r.count == 1, !r[0].lowercased().hasPrefix("for "), browsers[r[0].lowercased()] == nil, !m(lower, #"\b(in|on) (finder|calculator|textedit|notes|mail)\b"#) {
            return .search(query: r[0], site: nil, browser: browser)
        }

        // Compound: "open X and go to Y" / "open Y in X" / "go to Y".
        let opener = #"(?:open|launch|start|go to|goto|visit|navigate to|take me to|show me|bring up)"#
        if let r = cap(t, "^" + opener + #" (.+?) (?:in|on) (?:a )?new tab"# + browserSuffix + #"$"#), r.count == 1,
           let u = url(from: r[0]) {
            return .openURL(u, browser: browser, newTab: true)
        }
        let browserNames = browsers.keys.sorted { $0.count > $1.count }
            .map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        if let r = cap(t, "^" + opener + #" (.+?) in ("# + browserNames + #") (?:in|on) (?:a )?new tab$"#), r.count == 2,
           let u = url(from: r[0]), let selectedBrowser = browsers[r[1].lowercased()] {
            return .openURL(u, browser: selectedBrowser, newTab: true)
        }
        if let r = cap(t, "^" + opener + #" (.+?) (?:and|then|,) (?:go to|goto|open|visit|navigate to|load) (.+)$"#), r.count == 2 {
            if let b = browsers[r[0].lowercased()], let u = url(from: r[1]) { return .openURL(u, browser: b, newTab: false) }
        }
        if let r = cap(t, "^" + opener + #" (.+?) (?:in|on|using) ([a-z ]+)$"#), r.count == 2, let b = browsers[r[1].lowercased()] {
            if let u = url(from: r[0]) { return .openURL(u, browser: b, newTab: false) }
        }
        if let r = cap(t, "^" + opener + #" (.+?)(?: folder)?(?: in finder)?$"#), r.count == 1 {
            let target = r[0].lowercased()
            if let f = folders[target.replacingOccurrences(of: "my ", with: "").replacingOccurrences(of: "the ", with: "")] {
                return .openFolder(f.isEmpty ? home : home + "/" + f)
            }
        }
        // "open the folder named X on my Desktop" / "open X folder in Downloads" / "open the X folder".
        if let named = FolderResolver.parseNamed(t) {
            switch FolderResolver.resolve(name: named.name, parent: named.parent, home: home) {
            case .found(let p): return .openFolder(p)
            case .missing, .ambiguous: return .openNamedFolder(name: named.name, parent: named.parent)
            }
        }
        // "open calculator and calculate 24 x 17" → launch locally, plan the rest.
        if let r = cap(t, "^" + opener + #" (.+?) (?:and|then) (.+)$"#), r.count == 2, let app = knownApp(r[0].lowercased()) {
            return .openAppThen(app, rest: r[1])
        }
        if let r = cap(t, "^" + opener + #" (?:the )?(.+?)(?: app)?$"#), r.count == 1 {
            let x = r[0]
            if let b = browsers[x.lowercased()] { return .openApp(b) }
            if let app = knownApp(x.lowercased()) { return .openApp(app) }
            if let u = url(from: x, requireSiteForm: true) { return .openURL(u, browser: browser, newTab: false) }
        }
        return nil
    }

    /// Extracts a user-authorized, standalone HTTP(S) new-tab request from a
    /// browser objective. It deliberately rejects compound follow-up actions;
    /// those continue through the observed multi-step planner.
    public static func explicitNewTabURL(in raw: String) -> URL? {
        let text = raw.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let lower = text.lowercased()
        guard m(lower, #"\bnew tab\b"#),
              m(lower, #"\b(open|launch|visit|navigate|go to|load)\b"#),
              !m(lower, #"\b(?:and\s+then|then|after that|and)\s+(?:open|click|press|tap|type|fill|select|scroll|submit|save|write|create|delete|close|navigate|switch|read|inspect|verify|check|search)\b"#),
              let rawURL = cap(text, #"(https?://[^\s\"'<>]+)"#)?.first else { return nil }
        let cleaned = rawURL.trimmingCharacters(in: CharacterSet(charactersIn: ".,!?);]"))
        guard let parts = URLComponents(string: cleaned),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              cleaned.utf8.count <= 2048 else { return nil }
        return parts.url
    }

    /// URL from a known site name, an explicit domain, or an HTTP(S) URL.
    public static func url(from raw: String, requireSiteForm: Bool = false) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        for p in ["the ", "website ", "site "] where s.lowercased().hasPrefix(p) { s.removeFirst(p.count) }
        for suf in [" website", " site", " page", " homepage", " home page"] where s.lowercased().hasSuffix(suf) { s.removeLast(suf.count) }
        if s.lowercased().hasPrefix("http://") || s.lowercased().hasPrefix("https://") {
            guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty, c.user == nil, c.password == nil else { return nil }
            return c.url
        }
        if let h = sites[s.lowercased()] { return URL(string: "https://" + h) }
        if s.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+(?::[0-9]+)?(?:[/?#]\S*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil { return URL(string: "https://" + s) }
        return nil
    }

    public static func searchURL(query: String, site: String?) -> URL? {
        let base = searchURL[site ?? "google"] ?? searchURL["google"]!
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?"))) ?? query
        return URL(string: base + q)
    }

    static func m(_ s: String, _ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
    static func cap(_ s: String, _ p: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: p, options: .caseInsensitive),
              let r = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<r.numberOfRanges).compactMap { Range(r.range(at: $0), in: s).map { String(s[$0]).trimmingCharacters(in: .whitespaces) } }
    }
}
