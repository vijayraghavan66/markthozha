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

    @discardableResult
    func run(_ source: String) throws -> NSAppleEventDescriptor {
        guard isSafari || Self.chromium.contains(app) else { throw BrowserControllerError.unsupported(app) }
        var err: NSDictionary?
        guard let s = NSAppleScript(source: source) else { throw BrowserControllerError.script("compile") }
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
