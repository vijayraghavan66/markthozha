import AppKit
import ApplicationServices
import ThozhaCore

/// Native Accessibility implementation of DesktopEnvironment.
/// Written from spec F-OBJ using Apple's public AX API only.
public struct AXEnvironment: DesktopEnvironment {
    public init() {}

    public static var trusted: Bool { AXIsProcessTrusted() }

    static func attr<T>(_ e: AXUIElement, _ a: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, a as CFString, &v) == .success else { return nil }
        return v as? T
    }

    static func app(named name: String?) -> NSRunningApplication? {
        if let n = name {
            if let r = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == n }) { return r }
            return nil
        }
        return NSWorkspace.shared.frontmostApplication
    }

    public func observe(app name: String?) async throws -> Observation {
        guard let ra = Self.app(named: name) else { throw NSError(domain: "thozha.ax", code: 1) }
        let root = AXUIElementCreateApplication(ra.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1.0)
        let win: AXUIElement? = Self.attr(root, kAXFocusedWindowAttribute) ?? Self.attr(root, kAXMainWindowAttribute)
        var elements: [UIElement] = []
        var refs: [String: AXUIElement] = [:]
        if let w = win { Self.walk(w, depth: 0, into: &elements, refs: &refs) }
        // Every open window title is a checkable fact (e.g. a new "Untitled 2" document).
        let wins: [AXUIElement] = Self.attr(root, kAXWindowsAttribute) ?? []
        for w in wins {
            if let t: String = Self.attr(w, kAXTitleAttribute), !t.isEmpty {
                elements.append(UIElement(id: "w\(elements.count)", role: "window", label: t))
            }
        }
        var menus: [String: Bool] = [:]; var checked = Set<String>()
        if let bar: AXUIElement = Self.attr(root, kAXMenuBarAttribute) { Self.menus(bar, path: [], into: &menus, checked: &checked, depth: 0) }
        let front = NSWorkspace.shared.frontmostApplication
        let own = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier && name != nil
        AXRefCache.shared.set(refs, menuRoot: root)
        AXRefCacheFrames.set(elements)
        return Observation(app: ra.localizedName ?? "", window: win.flatMap { Self.attr($0, kAXTitleAttribute) } ?? "",
                           elements: elements, menus: menus, checkedMenus: checked, ownedByAssistant: own)
    }

    static func walk(_ e: AXUIElement, depth: Int, into out: inout [UIElement], refs: inout [String: AXUIElement]) {
        guard depth < 14, out.count < 400 else { return }
        let role: String = attr(e, kAXRoleAttribute) ?? ""
        let label = [attr(e, kAXTitleAttribute) as String?, attr(e, kAXDescriptionAttribute), attr(e, kAXHelpAttribute)]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let interesting: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
                                        "AXTextField", "AXTextArea", "AXLink", "AXTab", "AXCell", "AXStaticText", "AXRow"]
        if interesting.contains(role), !label.isEmpty || role == "AXTextArea" || role == "AXTextField" {
            var frame = [0.0, 0, 0, 0]
            if let pv: AXValue = attr(e, kAXPositionAttribute), let sv: AXValue = attr(e, kAXSizeAttribute) {
                var p = CGPoint.zero, s = CGSize.zero
                AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
                frame = [p.x, p.y, s.width, s.height]
            }
            let enabled: Bool = attr(e, kAXEnabledAttribute) ?? true
            let sel: Bool = (attr(e, kAXSelectedAttribute) ?? false) || ((attr(e, kAXValueAttribute) as NSNumber?)?.intValue == 1 && role != "AXTextArea")
            let id = "e\(out.count)"
            out.append(UIElement(id: id, role: role.replacingOccurrences(of: "AX", with: "").lowercased(),
                                 label: role == "AXTextArea" && label.isEmpty ? "text area" : label,
                                 enabled: enabled, selected: sel, frame: frame))
            refs[id] = e
        }
        let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
        for k in kids { walk(k, depth: depth + 1, into: &out, refs: &refs) }
    }

    static func menus(_ e: AXUIElement, path: [String], into out: inout [String: Bool], checked: inout Set<String>, depth: Int) {
        guard depth < 7, out.count < 900 else { return }
        let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
        for k in kids {
            let title: String = attr(k, kAXTitleAttribute) ?? ""
            let role: String = attr(k, kAXRoleAttribute) ?? ""
            if role == "AXMenu" { menus(k, path: path, into: &out, checked: &checked, depth: depth + 1); continue }
            guard !title.isEmpty else { continue }
            let p = path + [title]
            if role == "AXMenuItem" && path.count >= 1 {
                let key = p.joined(separator: " > ")
                out[key] = attr(k, kAXEnabledAttribute) ?? true
                if let mark: String = attr(k, "AXMenuItemMarkChar"), !mark.isEmpty { checked.insert(key) }
            }
            // Recurse into submenus up to "Menu > Submenu > Item" (e.g. Format > Font > Bold).
            if path.count < 3 { menus(k, path: p, into: &out, checked: &checked, depth: depth + 1) }
        }
    }

    public func perform(_ step: PlanStep, on element: UIElement?, in obs: Observation) async throws -> Bool {
        switch step.action {
        case "press":
            guard let el = element, let ref = AXRefCache.shared.ref(el.id) else { return false }
            return AXUIElementPerformAction(ref, kAXPressAction as CFString) == .success
        case "type":
            guard let ref = element.flatMap({ AXRefCache.shared.ref($0.id) }) ?? AXRefCache.shared.firstText() else { return false }
            AXUIElementSetAttributeValue(ref, kAXFocusedAttribute as CFString, true as CFTypeRef)
            let cur: String = Self.attr(ref, kAXValueAttribute) ?? ""
            return AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, (cur + (step.text ?? "")) as CFTypeRef) == .success
        case "menu":
            return AXRefCache.shared.pressMenu(step.target.components(separatedBy: " > "))
        case "open_app":
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: step.target)
                    ?? NSWorkspace.shared.urlForApplication(toOpen: URL(fileURLWithPath: "/")) else { return false }
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
            return true
        default: return false
        }
    }
}

/// Last-observed control frames by label (AX global top-left), for the pointer.
public enum AXRefCacheFrames {
    nonisolated(unsafe) static var frames: [String: [Double]] = [:]
    static let l = NSLock()
    static func set(_ els: [UIElement]) {
        l.lock(); frames = Dictionary(els.filter { $0.frame[2] > 0 }.map { ($0.label.lowercased(), $0.frame) }, uniquingKeysWith: { a, _ in a }); l.unlock()
    }
    public static func frame(for label: String) -> [Double]? { l.lock(); defer { l.unlock() }; return frames[label.lowercased()] }
}

final class AXRefCache: @unchecked Sendable {
    static let shared = AXRefCache()
    private var refs: [String: AXUIElement] = [:]; private var root: AXUIElement?; private let l = NSLock()
    func set(_ r: [String: AXUIElement], menuRoot: AXUIElement) { l.lock(); refs = r; root = menuRoot; l.unlock() }
    func ref(_ id: String) -> AXUIElement? { l.lock(); defer { l.unlock() }; return refs[id] }
    func firstText() -> AXUIElement? {
        l.lock(); defer { l.unlock() }
        return refs.values.first { (AXEnvironment.attr($0, kAXRoleAttribute) as String?) == "AXTextArea" }
    }
    func pressMenu(_ path: [String]) -> Bool {
        l.lock(); let r = root; l.unlock()
        guard let r, var cur: AXUIElement = AXEnvironment.attr(r, kAXMenuBarAttribute) else { return false }
        for (i, name) in path.enumerated() {
            var kids: [AXUIElement] = AXEnvironment.attr(cur, kAXChildrenAttribute) ?? []
            if kids.count == 1, (AXEnvironment.attr(kids[0], kAXRoleAttribute) as String?) == "AXMenu" {
                kids = AXEnvironment.attr(kids[0], kAXChildrenAttribute) ?? []
            }
            guard let next = kids.first(where: { (AXEnvironment.attr($0, kAXTitleAttribute) as String?) == name }) else { return false }
            if i == path.count - 1 { return AXUIElementPerformAction(next, kAXPressAction as CFString) == .success }
            cur = next
        }
        return false
    }
}
