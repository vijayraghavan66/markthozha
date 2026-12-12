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
        case .unsupported(let b): return "\(b) is not a supported browser (Safari, Google Chrome, Arc, Microsoft Edge, Brave Browser)"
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

    /// The user's default browser if it's a supported one, else Safari.
    public static func preferred() -> BrowserController {
        if let u = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!),
           let name = Bundle(url: u)?.object(forInfoDictionaryKey: "CFBundleName") as? String,
           name == "Safari" || chromium.contains(name) { return BrowserController(app: name) }
        return BrowserController(app: "Safari")
    }

    static func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }

    func run(_ source: String) throws -> String {
        guard isSafari || Self.chromium.contains(app) else { throw BrowserControllerError.unsupported(app) }
        var err: NSDictionary?
        guard let s = NSAppleScript(source: source) else { throw BrowserControllerError.script("compile") }
        let r = s.executeAndReturnError(&err)
        if let e = err { throw BrowserControllerError.script((e[NSAppleScript.errorMessage] as? String) ?? "error") }
        return r.stringValue ?? ""
    }

    /// Opens a URL. `newTab` adds a tab; otherwise navigates the active tab.
    public func open(_ url: URL, newTab: Bool) throws {
        guard let s = url.scheme?.lowercased(), s == "https" || s == "http" else { throw BrowserControllerError.notPermitted(url.absoluteString) }
        let u = Self.q(url.absoluteString), a = Self.q(app)
        let src: String
        if isSafari {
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
        let src = """
        tell application \(a)
        if (count windows) = 0 then return ""
        set out to (\(cur) as string) & linefeed
        repeat with t in tabs of front window
        set out to out & (\(title) of t) & tab & (URL of t) & linefeed
        end repeat
        return out
        end tell
        """
        let lines = try run(src).split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first, let active = Int(first) else { return [] }
        return lines.dropFirst().enumerated().compactMap { i, l in
            let p = l.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            guard p.count == 2 else { return nil }
            return BrowserTab(index: i + 1, title: p[0], url: p[1], active: i + 1 == active)
        }
    }

    public func activate(tab index: Int) throws {
        let a = Self.q(app)
        _ = try run(isSafari ? "tell application \(a) to set current tab of front window to tab \(index) of front window"
                             : "tell application \(a) to set active tab index of front window to \(index)")
    }

    public func close(tab index: Int) throws {
        _ = try run("tell application \(Self.q(app)) to close tab \(index) of front window")
    }

    public func back() throws {
        let a = Self.q(app)
        _ = try run(isSafari ? "tell application \(a) to do JavaScript \"history.back()\" in current tab of front window"
                             : "tell application \(a) to go back active tab of front window")
    }

    public func forward() throws {
        let a = Self.q(app)
        _ = try run(isSafari ? "tell application \(a) to do JavaScript \"history.forward()\" in current tab of front window"
                             : "tell application \(a) to go forward active tab of front window")
    }

    /// Empty new tab (browser start page).
    public func newTab() throws {
        let a = Self.q(app)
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

    /// Current tab as a checkable state (title + URL), independent of AX.
    public func current() throws -> BrowserTab? { try tabs().first { $0.active } }
}
