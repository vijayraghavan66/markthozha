import AppKit
import ThozhaCore

/// Spec F-BROWSER (interactive). Tab management and navigation through the
/// browser's own scripting interface (Apple Events; macOS asks the user for
/// Automation consent once). Page operation (clicks, fields) goes through the
/// Accessibility objective engine, which sees web content as AX elements, with
/// the same authorisation gate. Never bypasses CAPTCHA, login or payment steps.
public struct BrowserTab: Equatable, Sendable { public var index: Int; public var title: String; public var url: String; public var active: Bool }

public enum BrowserControllerError: Error, CustomStringConvertible {
    case unsupported(String), script(String), notPermitted(String)
    public var description: String {
        switch self {
        case .unsupported(let b): return "\(b) is not a supported browser (Safari, Dia, Google Chrome, Arc, Microsoft Edge, Brave Browser)"
        case .script(let m): return "Browser scripting failed: \(Redactor.redact(m))"
        case .notPermitted(let u): return "URL not permitted: \(u)"
        }
    }
}

public struct BrowserController: Sendable {
    public let app: String
    public init(app: String) { self.app = app }

    static let chromium: Set<String> = ["Google Chrome", "Arc", "Microsoft Edge", "Brave Browser"]
    var isSafari: Bool { app == "Safari" }
    /// Dia's dictionary: tabs have `id`/`title`/`URL`, windows have `active tab` (no index),
    /// `focus` selects a tab. JavaScript needs a launch flag, so page content comes from AX.
    var isDia: Bool { app == "Dia" }
    public static let supported: [String] = ["Safari", "Dia", "Google Chrome", "Arc", "Microsoft Edge", "Brave Browser"]

    /// Supported browsers that are running right now (no launch, no Apple Event).
    public static func running() -> [BrowserController] {
        let names = Set(NSWorkspace.shared.runningApplications.compactMap(\.localizedName))
        return supported.filter(names.contains).map(BrowserController.init(app:))
    }

    /// The user's default browser if it's a supported one, else Safari.
    public static func preferred() -> BrowserController {
        if let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!),
           let name = Bundle(url: u)?.object(forInfoDictionaryKey: "CFBundleName") as? String,
           supported.contains(name) { return BrowserController(app: name) }
        return BrowserController(app: "Safari")
    }

    static func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    @discardableResult
    func run(_ source: String) throws -> NSAppleEventDescriptor {
        guard Self.supported.contains(app) else { throw BrowserControllerError.unsupported(app) }
        var err: NSDictionary?
        // A busy browser must not stall Thozha for AppleScript's default 2 minutes.
        guard let s = NSAppleScript(source: "with timeout of 6 seconds\n" + source + "\nend timeout") else { throw BrowserControllerError.script("compile") }
        let r = s.executeAndReturnError(&err)
        if let e = err {
            let code = (e[NSAppleScript.errorNumber] as? NSNumber)?.stringValue ?? "unknown"
            throw BrowserControllerError.script("\(code): \(e[NSAppleScript.errorMessage] as? String ?? "unknown error")")
        }
        return r
    }

    /// Opens a URL. `newTab` adds a tab; otherwise navigates the active tab.
    public func open(_ url: URL, newTab: Bool) throws {
        guard let s = url.scheme?.lowercased(), s == "https" || s == "http" else { throw BrowserControllerError.notPermitted(url.absoluteString) }
        let u = Self.q(url.absoluteString), a = Self.q(app)
        let src: String
        if isDia {
            src = newTab
            ? "tell application \(a)\nactivate\nfocus (make new tab at end of tabs of front window with properties {URL:\(u)})\nend tell"
            : "tell application \(a)\nactivate\nset URL of active tab of front window to \(u)\nend tell"
        } else if isSafari {
            src = newTab
            ? "tell application \(a)\nactivate\nif (count windows) = 0 then make new document\ntell front window to set current tab to (make new tab with properties {URL:\(u)})\nend tell"
            : "tell application \(a)\nactivate\nif (count windows) = 0 then make new document\nset URL of current tab of front window to \(u)\nend tell"
        } else {
            src = newTab
            ? "tell application \(a)\nactivate\nif (count windows) = 0 then make new window\ntell front window to make new tab with properties {URL:\(u)}\nend tell"
            : "tell application \(a)\nactivate\nif (count windows) = 0 then make new window\nset URL of active tab of front window to \(u)\nend tell"
        }
        _ = try run(src)
    }

    public func tabs() throws -> [BrowserTab] {
        let a = Self.q(app)
        let cur = isSafari ? "index of current tab of front window" : "active tab index of front window"
        let title = isSafari ? "name" : "title"
        if isDia { return try Self.diaRows(try run(Self.diaTabs)) }
        let src = """
        tell application \(a)
        if (count windows) = 0 then return {}
        set out to {}
        set activeIndex to \(cur)
        set tabIndex to 0
        repeat with t in tabs of front window
        set tabIndex to tabIndex + 1
        set end of out to {tabIndex, (\(title) of t), (URL of t), (tabIndex = activeIndex)}
        end repeat
        return out
        end tell
        """
        let rows = try run(src)
        guard rows.descriptorType == typeAEList else { throw BrowserControllerError.script("Invalid tab list") }
        return try (0..<rows.numberOfItems).map { i in
            guard let row = rows.atIndex(i + 1), let tab = Self.tab(from: row) else {
                throw BrowserControllerError.script("Invalid tab at position \(i + 1)")
            }
            return tab
        }
    }

    /// Dia exposes no active-tab index; fetch ids in bulk (one Apple Event per property) and compare.
    static let diaTabs = """
    tell application "Dia"
    if (count windows) = 0 then return {}
    set w to front window
    return {id of active tab of w, title of tabs of w, URL of tabs of w, id of tabs of w}
    end tell
    """

    /// Active-tab-only observation deliberately avoids enumerating unrelated Dia tab titles/URLs.
    static let diaCurrentTab = """
    tell application "Dia"
    if (count windows) = 0 then return {}
    set t to active tab of front window
    return {1, title of t, URL of t, true}
    end tell
    """

    static func diaRows(_ r: NSAppleEventDescriptor) throws -> [BrowserTab] {
        guard r.descriptorType == typeAEList else { throw BrowserControllerError.script("Invalid tab list") }
        if r.numberOfItems == 0 { return [] }
        guard r.numberOfItems == 4, let aid = r.atIndex(1)?.stringValue,
              let titles = r.atIndex(2), let urls = r.atIndex(3), let ids = r.atIndex(4),
              titles.numberOfItems == urls.numberOfItems, urls.numberOfItems == ids.numberOfItems else {
            throw BrowserControllerError.script("Invalid Dia tab list") }
        return (0..<ids.numberOfItems).map { i in
            BrowserTab(index: i + 1, title: titles.atIndex(i + 1)?.stringValue ?? "", url: urls.atIndex(i + 1)?.stringValue ?? "",
                       active: ids.atIndex(i + 1)?.stringValue == aid)
        }
    }

    public func activate(tab index: Int) throws {
        let a = Self.q(app)
        if isDia { _ = try run("tell application \(a)\nactivate\nfocus tab \(index) of front window\nend tell"); return }
        _ = try run(isSafari ? "tell application \(a) to set current tab of front window to tab \(index) of front window"
                             : "tell application \(a) to set active tab index of front window to \(index)")
    }

    public func close(tab index: Int) throws {
        _ = try run("tell application \(Self.q(app)) to close tab \(index) of front window")
    }

    public func back() throws {
        let a = Self.q(app)
        if isDia { try diaHistory("[") ; return }
        _ = try run(isSafari ? "tell application \(a) to do JavaScript \"history.back()\" in current tab of front window"
                             : "tell application \(a) to go back active tab of front window")
    }

    public func forward() throws {
        let a = Self.q(app)
        if isDia { try diaHistory("]"); return }
        _ = try run(isSafari ? "tell application \(a) to do JavaScript \"history.forward()\" in current tab of front window"
                             : "tell application \(a) to go forward active tab of front window")
    }

    /// Dia has no history command; Cmd+[ / Cmd+] go to its own frontmost window via System Events.
    func diaHistory(_ key: String) throws {
        _ = try run("tell application \"Dia\" to activate")
        let src = CGEventSource(stateID: .hidSystemState)
        guard let ra = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Dia" }),
              let d = CGEvent(keyboardEventSource: src, virtualKey: key == "[" ? 33 : 30, keyDown: true),
              let u = CGEvent(keyboardEventSource: src, virtualKey: key == "[" ? 33 : 30, keyDown: false) else {
            throw BrowserControllerError.script("Dia is not running") }
        d.flags = .maskCommand; u.flags = .maskCommand
        d.postToPid(ra.processIdentifier); u.postToPid(ra.processIdentifier)
    }

    /// Empty new tab (browser start page).
    public func newTab() throws {
        let a = Self.q(app)
        if isDia { _ = try run("tell application \(a)\nactivate\nfocus (make new tab at end of tabs of front window)\nend tell"); return }
        _ = try run(isSafari
            ? "tell application \(a)\nactivate\nif (count windows) = 0 then make new document\ntell front window to set current tab to (make new tab)\nend tell"
            : "tell application \(a)\nactivate\nif (count windows) = 0 then make new window\ntell front window to make new tab\nend tell")
    }

    /// Activates the tab `offset` positions from the current one (wrapping).
    public func switchTab(offset: Int) throws -> BrowserTab? {
        let ts = try tabs()
        guard let cur = ts.first(where: { $0.active }), ts.count > 1 else { return nil }
        let n = ts.count, target = ((cur.index - 1 + offset) % n + n) % n + 1
        try activate(tab: target)
        return ts.first { $0.index == target }
    }

    /// Best tab for a natural reference ("chatgpt", "the github tab"): host match beats title match.
    /// Returns nil when nothing matches or the reference is ambiguous between unrelated tabs.
    public static func match(_ query: String, in tabs: [BrowserTab]) -> BrowserTab? {
        // Token-based: voice objectives say "the ChatGPT tab in Dia", "chatgpt-ku switch pannu".
        let filler: Set<String> = ["the", "tab", "tabs", "existing", "my", "open", "opened", "website", "site", "page", "in", "on",
                                   "to", "switch", "go", "back", "jump", "focus", "a", "an", "that", "this", "already", "browser",
                                   "dia", "safari", "chrome", "google", "arc", "edge", "brave", "microsoft", "pannu", "ku", "la"]
        // Model-written references often use an old/alias domain ("chat.openai.com", "openai").
        var ql = query.lowercased()
        for (alias, canon) in ["chat.openai.com": "chatgpt", "openai": "chatgpt", "chat gpt": "chatgpt", "youtu.be": "youtube"] { ql = ql.replacingOccurrences(of: alias, with: canon) }
        let toks = ql.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
            .filter { !filler.contains($0) && !["www", "com", "org", "net", "https", "http"].contains($0) }
        guard let first = toks.first, toks.joined().count >= 2 else {
            // "google" alone is a real site; keep it if it was the only word.
            let q = query.lowercased().trimmingCharacters(in: .whitespaces)
            guard q == "google" else { return nil }
            return tabs.first { (URL(string: $0.url)?.host ?? "").contains("google.") }
        }
        let squashed = toks.joined()
        func host(_ t: BrowserTab) -> String { (URL(string: t.url)?.host ?? "").lowercased() }
        let byHost = tabs.filter { let h = host($0); return !h.isEmpty && (h.split(separator: ".").contains { $0 == squashed || $0 == first } || h.contains(squashed)) }
        if let t = byHost.first(where: \.active) ?? byHost.first { return t }
        let byTitle = tabs.filter { let t = $0.title.lowercased(); return toks.allSatisfy(t.contains) }
        return byTitle.first(where: \.active) ?? (Set(byTitle.map(host)).count == 1 ? byTitle.first : nil)
    }

    /// Activates the tab matching `query`; nil if none matches.
    public func focus(matching query: String) throws -> BrowserTab? {
        guard let t = Self.match(query, in: try tabs()) else { return nil }
        if !t.active { try activate(tab: t.index) }
        return t
    }

    static func tab(from row: NSAppleEventDescriptor) -> BrowserTab? {
        guard row.descriptorType == typeAEList, row.numberOfItems == 4,
              let index = row.atIndex(1)?.int32Value, index > 0,
              let active = row.atIndex(4)?.coerce(toDescriptorType: typeBoolean) else { return nil }
        return BrowserTab(index: Int(index), title: row.atIndex(2)?.stringValue ?? "",
                          url: row.atIndex(3)?.stringValue ?? "", active: active.booleanValue)
    }

    /// Read only the active tab. Unrelated tab contents, titles, or empty URL
    /// fields must not interfere with navigation verification.
    public func current() throws -> BrowserTab? {
        if isDia {
            let result = try run(Self.diaCurrentTab)
            if result.descriptorType == typeAEList, result.numberOfItems == 0 { return nil }
            guard let tab = Self.tab(from: result) else { throw BrowserControllerError.script("Invalid active Dia tab") }
            return tab
        }
        let target = isSafari ? "current tab" : "active tab"
        let index = isSafari ? "index of current tab of front window" : "active tab index of front window"
        let title = isSafari ? "name" : "title"
        let result = try run("""
        tell application \(Self.q(app))
        if (count windows) = 0 then return {}
        set t to \(target) of front window
        return {\(index), (\(title) of t), (URL of t), true}
        end tell
        """)
        if result.descriptorType == typeAEList, result.numberOfItems == 0 { return nil }
        guard let tab = Self.tab(from: result) else {
            let types = (1...4).map { String(result.atIndex($0)?.descriptorType ?? 0, radix: 16) }.joined(separator: ",")
            throw BrowserControllerError.script("Invalid active tab (\(result.numberOfItems) fields; types \(types))")
        }
        return tab
    }
}
