import Foundation

/// Spec F-INTENT (local tier). Deterministic understanding of common desktop and
/// browser objectives so they run without a reasoning call. Anything not
/// confidently parsed returns nil and goes to the model router unchanged.
/// Parsing is grammatical (verbs, connectors, site/URL forms), not a phrase list.
public enum LocalAction: Equatable, Sendable {
    case openApp(String)
    case openFolder(String)                         // absolute path
    case openURL(URL, browser: String?, newTab: Bool)
    case search(query: String, site: String?, browser: String?)
    case newTab(browser: String?)
    case back(browser: String?)
    case forward(browser: String?)
    case closeTab(browser: String?)
    case switchTab(offset: Int, browser: String?)   // -1 previous, +1 next
    /// App launch followed by work that still needs the planner.
    case openAppThen(String, rest: String)
}

public enum LocalIntent {
    public static let browsers: [String: String] = [
        "safari": "Safari", "chrome": "Google Chrome", "google chrome": "Google Chrome",
        "arc": "Arc", "edge": "Microsoft Edge", "microsoft edge": "Microsoft Edge", "brave": "Brave Browser",
    ]
    /// Well-known site names → canonical host. Unknown single words fall back to "<word>.com".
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
        var t = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: ".!?"))
        for p in ["please ", "can you ", "could you ", "hey thozha ", "thozha "] where t.hasPrefix(p) { t.removeFirst(p.count) }
        t = t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        guard !t.isEmpty, t.count < 160 else { return nil }

        // Browser named anywhere ("in chrome", "open safari and ...").
        var browser: String?
        for (k, v) in browsers.sorted(by: { $0.key.count > $1.key.count })
        where t.range(of: #"\b"# + NSRegularExpression.escapedPattern(for: k) + #"\b"#, options: .regularExpression) != nil {
            browser = v; break
        }

        // Tab / history operations.
        if m(t, #"^(open |make )?(a )?new tab$"#) || m(t, #"^open a new tab in \w+"#) { return .newTab(browser: browser) }
        if m(t, #"^(go )?back( a page)?( in \w+)?$"#) { return .back(browser: browser) }
        if m(t, #"^(go )?forward( a page)?( in \w+)?$"#) { return .forward(browser: browser) }
        if m(t, #"^close (this|the|current) tab"#) { return .closeTab(browser: browser) }
        if m(t, #"^(switch|go) (back )?to (the )?previous tab"#) { return .switchTab(offset: -1, browser: browser) }
        if m(t, #"^(switch|go) to (the )?next tab"#) { return .switchTab(offset: 1, browser: browser) }

        // Search: "search for X on youtube", "search youtube for X", "google X".
        if let r = cap(t, #"^search (?:for )?(.+?) on ([a-z ]+?)(?: in \w+)?$"#), r.count == 2, searchURL[r[1]] != nil {
            return .search(query: r[0], site: r[1], browser: browser)
        }
        if let r = cap(t, #"^search ([a-z]+) for (.+?)(?: in \w+)?$"#), r.count == 2, searchURL[r[0]] != nil {
            return .search(query: r[1], site: r[0], browser: browser)
        }
        if let r = cap(t, #"^(?:google|search for|search) (.+)$"#), r.count == 1, !r[0].hasPrefix("for "), browsers[r[0]] == nil, !m(t, #"\b(in|on) (finder|calculator|textedit|notes|mail)\b"#) {
            return .search(query: r[0], site: nil, browser: browser)
        }

        // Compound: "open X and go to Y" / "open Y in X" / "go to Y".
        let opener = #"(?:open|launch|start|go to|goto|visit|navigate to|take me to|show me|bring up)"#
        if let r = cap(t, "^" + opener + #" (.+?) (?:and|then|,) (?:go to|goto|open|visit|navigate to|load) (.+)$"#), r.count == 2 {
            if let b = browsers[r[0]], let u = url(from: r[1]) { return .openURL(u, browser: b, newTab: false) }
        }
        if let r = cap(t, "^" + opener + #" (.+?) (?:in|on|using) ([a-z ]+)$"#), r.count == 2, let b = browsers[r[1]] {
            if let u = url(from: r[0]) { return .openURL(u, browser: b, newTab: false) }
        }
        if let r = cap(t, "^" + opener + #" (.+?)(?: folder)?(?: in finder)?$"#), r.count == 1 {
            let target = r[0]
            if let f = folders[target.replacingOccurrences(of: "my ", with: "").replacingOccurrences(of: "the ", with: "")] {
                return .openFolder(f.isEmpty ? home : home + "/" + f)
            }
        }
        // "open calculator and calculate 24 x 17" → launch locally, plan the rest.
        if let r = cap(t, "^" + opener + #" (.+?) (?:and|then) (.+)$"#), r.count == 2, let app = knownApp(r[0]) {
            return .openAppThen(app, rest: r[1])
        }
        if let r = cap(t, "^" + opener + #" (?:the )?(.+?)(?: app)?$"#), r.count == 1 {
            let x = r[0]
            if let b = browsers[x] { return .openApp(b) }
            if let app = knownApp(x) { return .openApp(app) }
            if let u = url(from: x, requireSiteForm: true) { return .openURL(u, browser: browser, newTab: false) }
        }
        return nil
    }

    /// URL from "youtube", "youtube.com", "https://…". Unknown bare words only
    /// when `requireSiteForm` is false (a browser was explicitly named).
    public static func url(from raw: String, requireSiteForm: Bool = false) -> URL? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        for p in ["the ", "website ", "site "] where s.hasPrefix(p) { s.removeFirst(p.count) }
        for suf in [" website", " site", " page", " homepage", " home page"] where s.hasSuffix(suf) { s.removeLast(suf.count) }
        if s.hasPrefix("http://") || s.hasPrefix("https://") { return URL(string: s) }
        if let h = sites[s] { return URL(string: "https://" + h) }
        if s.range(of: #"^[a-z0-9-]+(\.[a-z0-9-]+)+(/\S*)?$"#, options: .regularExpression) != nil { return URL(string: "https://" + s) }
        if !requireSiteForm, s.range(of: #"^[a-z0-9-]{2,30}$"#, options: .regularExpression) != nil { return URL(string: "https://www.\(s).com") }
        return nil
    }

    public static func searchURL(query: String, site: String?) -> URL? {
        let base = searchURL[site ?? "google"] ?? searchURL["google"]!
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?"))) ?? query
        return URL(string: base + q)
    }

    static func m(_ s: String, _ p: String) -> Bool { s.range(of: p, options: .regularExpression) != nil }
    static func cap(_ s: String, _ p: String) -> [String]? {
        guard let re = try? NSRegularExpression(pattern: p),
              let r = re.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) else { return nil }
        return (1..<r.numberOfRanges).compactMap { Range(r.range(at: $0), in: s).map { String(s[$0]).trimmingCharacters(in: .whitespaces) } }
    }
}
