import AppKit
import ApplicationServices
import ThozhaCore

enum NativeAXObservationPrivacy {
    private static let fileListRoles: Set<String> = ["AXBrowser", "AXOutline", "AXTable", "AXList"]
    private static let fileEntryRoles: Set<String> = ["AXRow", "AXCell", "AXListItem", "AXStaticText"]
    private static let recentMenuComponents: Set<String> = ["open recent", "recent documents", "recent files", "recent items"]

    static func isFilePanel(role: String, subrole: String?, title: String?, hasFileList: Bool) -> Bool {
        let role = role.lowercased()
        guard ["axwindow", "axsheet", "axdialog"].contains(role) else { return false }
        let subrole = subrole?.lowercased() ?? ""
        let title = title?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isDialog = ["axdialog", "axsystemdialog"].contains(subrole) || role == "axsheet" || role == "axdialog"
        let isStandardTitle = ["open", "open file", "save", "save as", "export", "import"].contains(title)
        // Standard save/open sheets can be collapsed and expose no file-list
        // subtree. Their role/title is sufficient to suppress content values.
        if isStandardTitle { return true }
        return hasFileList && isDialog
    }

    static func suppressesFileListNode(role: String, inFilePanel: Bool) -> Bool {
        guard inFilePanel else { return false }
        return fileListRoles.contains(role) || fileEntryRoles.contains(role)
    }

    /// A save panel's editable fields remain actionable but their contents are
    /// never read. Return only a generic role-derived target label, not a value.
    static func safeFilePanelFieldLabel(identifier: String?, existingLabel: String?) -> String {
        let id = identifier?.lowercased() ?? ""
        if id.contains("name") || ["name", "file name", "save as"].contains(existingLabel?.lowercased() ?? "") {
            return "file name field"
        }
        if id.contains("location") || id.contains("folder") || id.contains("path") {
            return "destination folder field"
        }
        if id.contains("tag") || existingLabel?.lowercased() == "tags" { return "file tags field" }
        return "file panel text field"
    }

    static func safeMenus(_ menus: [String: Bool]) -> [String: Bool] {
        menus.filter { path, _ in
            !path.lowercased().components(separatedBy: " > ").contains {
                recentMenuComponents.contains($0.trimmingCharacters(in: .whitespaces))
            }
        }
    }
}

/// Non-content diagnostics for a failed click/press. These codes help distinguish
/// stale observations from activation and Accessibility dispatch failures without
/// recording the user's screen contents.
private enum AXActionFailure: Int {
    case targetUnavailable = 1
    case activationTimedOut
    case observationRefreshFailed
    case windowChanged
    case targetChanged
    case referenceUnavailable
    case actionRejected

    var error: NSError {
        let descriptions = [
            1: "AX target application unavailable",
            2: "AX target application did not become frontmost",
            3: "AX target could not be re-observed after activation",
            4: "AX target window changed during activation",
            5: "AX target control changed during activation",
            6: "AX target reference expired before dispatch",
            7: "AX press and verified visual fallback were rejected",
        ]
        return NSError(domain: "com.thozha.ax.action", code: rawValue,
                       userInfo: [NSLocalizedDescriptionKey: descriptions[rawValue] ?? "AX action failed"])
    }
}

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
            // runningApplications can lag behind process exit (it updates on the main run loop);
            // never bind to an instance whose process is already gone.
            let apps = NSWorkspace.shared.runningApplications.filter {
                $0.activationPolicy == .regular && !$0.isTerminated && kill($0.processIdentifier, 0) == 0
            }
            if let r = apps.first(where: { $0.localizedName?.caseInsensitiveCompare(n) == .orderedSame }) { return r }
            if let r = apps.first(where: { $0.bundleIdentifier?.caseInsensitiveCompare(n) == .orderedSame }) { return r }
            if let r = apps.first(where: { $0.bundleURL?.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(n) == .orderedSame }) { return r }
            let candidateNames = Array(Set(apps.compactMap(\.localizedName)))
            if case .unique(let best, _) = EntityResolver.resolveBest(query: n, candidates: candidateNames, threshold: 0.78),
               let r = apps.first(where: { $0.localizedName == best }) {
                return r
            }
            return nil
        }
        return NSWorkspace.shared.frontmostApplication
    }

    /// Wait for an already-running target to finish launching without opening or activating it.
    /// Observation must not undo a user's request to quit an application.
    static func waitForExistingApp(_ app: NSRunningApplication, timeout: TimeInterval = 8) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard !app.isTerminated, kill(app.processIdentifier, 0) == 0 else { return false }
            if app.isFinishedLaunching { return true }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return !app.isTerminated && kill(app.processIdentifier, 0) == 0 && app.isFinishedLaunching
    }

    /// The exact process the observation was taken from (by PID), falling back to name.
    /// Name lookup alone breaks after a relaunch while the process list is still stale.
    static func target(for obs: Observation) -> NSRunningApplication? {
        if let pid = AXRefCache.shared.pid, let r = NSRunningApplication(processIdentifier: pid),
           !r.isTerminated, r.localizedName?.caseInsensitiveCompare(obs.app) == .orderedSame { return r }
        return app(named: obs.app)
    }

    /// Live frontmost check through the system-wide AX element. NSRunningApplication.isActive is
    /// only refreshed on the main run loop and can be stale inside long async work.
    static func isFrontmost(_ ra: NSRunningApplication) -> Bool {
        let sys = AXUIElementCreateSystemWide()
        guard let app: AXUIElement = attr(sys, kAXFocusedApplicationAttribute) else { return ra.isActive }
        var pid: pid_t = 0
        guard AXUIElementGetPid(app, &pid) == .success else { return ra.isActive }
        return pid == ra.processIdentifier
    }

    /// Request focus on the UI actor and wait for the system-wide AX focus to
    /// confirm it before sending input. The earlier bare activate() request
    /// returned without switching from Thozha to an already-running target here;
    /// Launch Services is the supported app-activation path for that case.
    static func activateAndWait(_ ra: NSRunningApplication, timeout: TimeInterval = 2.5) async -> Bool {
        guard !ra.isTerminated else { return false }
        if isFrontmost(ra) { return true }
        await requestActivation(ra)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline && !Task.isCancelled && !ra.isTerminated {
            if isFrontmost(ra) { return true }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        return !Task.isCancelled && !ra.isTerminated && isFrontmost(ra)
    }

    /// Activate an already-running named target before its first observation.
    /// This is only called after the user selected an app for an objective; it
    /// never launches a closed app as a side effect of observation.
    public func activate(app name: String) async -> Bool {
        guard let target = Self.app(named: name) else { return false }
        return await Self.activateAndWait(target, timeout: 4)
    }

    @MainActor
    private static func requestActivation(_ ra: NSRunningApplication) async {
        if let url = ra.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            if let opened = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration),
               opened.processIdentifier == ra.processIdentifier { return }
        }
        _ = ra.activate(options: [.activateAllWindows])
    }

    /// Unicode keystrokes. Native editors (TextEdit verified) ignore multi-character
    /// Unicode key events, so the default is one character per key event.
    /// `pid == nil` posts to the HID session tap (the frontmost app, including its panels).
    static func typeKeystrokes(_ text: String, pid: pid_t?, chunk size: Int = 1) async -> Bool {
        let src = CGEventSource(stateID: .hidSystemState)
        // Some apps (Calculator, games, custom views) read key codes and ignore Unicode-only
        // events. Short single-character input made only of mapped ASCII keys is sent as real
        // key codes; everything else keeps the Unicode path.
        if size == 1, text.count <= 64, let mapped = KeyNames.asciiCodes(text) {
            for (code, shift) in mapped {
                guard let d = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
                      let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) else { return false }
                d.flags = shift ? .maskShift : []; up.flags = shift ? .maskShift : []   // explicit: never inherit stale modifiers
                if let pid { d.postToPid(pid); up.postToPid(pid) } else { d.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap) }
                try? await Task.sleep(nanoseconds: 12_000_000)
            }
            try? await Task.sleep(nanoseconds: 60_000_000)
            return true
        }
        let units = Array(text.utf16)
        var i = 0
        while i < units.count {
            let chunk = Array(units[i..<min(i + size, units.count)]); i += size
            guard let d = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false) else { return false }
            d.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            up.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
            if let pid { d.postToPid(pid); up.postToPid(pid) } else { d.post(tap: .cghidEventTap); up.post(tap: .cghidEventTap) }
            try? await Task.sleep(nanoseconds: size == 1 ? 10_000_000 : 12_000_000)
        }
        try? await Task.sleep(nanoseconds: 60_000_000)
        return true
    }

    nonisolated(unsafe) static var webEnabled = Set<String>()
    static let webLock = NSLock()
    /// Returns true the first time it enables the tree for a process instance (caller waits briefly for it to build).
    static func enableWebAccessibility(_ root: AXUIElement, pid: pid_t) -> Bool {
        let started = NSRunningApplication(processIdentifier: pid)?.launchDate?.timeIntervalSince1970 ?? 0
        let key = "\(pid):\(Int(started))"
        webLock.lock(); defer { webLock.unlock() }
        guard !webEnabled.contains(key) else { return false }
        webEnabled.insert(key)
        let manual = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        let enhanced = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) == .success
        return manual || enhanced
    }

    /// True when the element lives inside rendered web content (AXWebArea ancestor).
    static func inWebArea(_ e: AXUIElement) -> Bool {
        var cur: AXUIElement? = e
        for _ in 0..<40 {
            guard let c = cur else { return false }
            if (attr(c, kAXRoleAttribute) as String?) == "AXWebArea" { return true }
            cur = attr(c, kAXParentAttribute)
        }
        return false
    }

    /// Finds an installed app by display name or bundle id.
    public static func installedURL(_ name: String) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("/") else { return nil }
        if let u = NSWorkspace.shared.urlForApplication(withBundleIdentifier: trimmed) { return u }
        let dirs = ["/System/Applications", "/System/Applications/Utilities", "/Applications", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"]
        var discovered: [(name: String, url: URL)] = []
        for d in dirs {
            let u = URL(fileURLWithPath: d).appendingPathComponent("\(trimmed).app")
            if FileManager.default.fileExists(atPath: u.path) { return u }
            if let items = try? FileManager.default.contentsOfDirectory(atPath: d) {
                if let hit = items.first(where: { $0.caseInsensitiveCompare("\(trimmed).app") == .orderedSame }) {
                    return URL(fileURLWithPath: d).appendingPathComponent(hit)
                }
                for item in items where item.hasSuffix(".app") {
                    discovered.append((String(item.dropLast(4)), URL(fileURLWithPath: d).appendingPathComponent(item)))
                }
            }
        }
        if case .unique(let best, _) = EntityResolver.resolveBest(query: trimmed, candidates: discovered.map(\.name), threshold: 0.78),
           let hit = discovered.first(where: { $0.name == best }) {
            return hit.url
        }
        return nil
    }

    /// Launch and activate through Launch Services, without requesting Accessibility.
    public static func launch(_ name: String) async throws -> NSRunningApplication {
        var ra = app(named: name)
        if ra == nil {
            guard let url = installedURL(name) else { throw ObservationError.appNotFound(name) }
            let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
            do { ra = try await NSWorkspace.shared.openApplication(at: url, configuration: cfg) }
            catch { throw ObservationError.launchFailed(name) }
        }
        guard let r = ra else { throw ObservationError.launchFailed(name) }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline && !r.isTerminated && !r.isFinishedLaunching {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        guard await activateAndWait(r, timeout: 4) else { throw ObservationError.launchFailed(name) }
        return r
    }

    /// Wait for usable Accessibility state only when an objective needs it.
    public static func ensureReady(_ name: String, timeout: TimeInterval = 15) async throws -> NSRunningApplication {
        guard trusted else { throw ObservationError.accessibilityDenied }
        let wasRunning = app(named: name).map { $0.isFinishedLaunching && !$0.isTerminated } ?? false
        let r = try await launch(name)
        // An already-running app with no window (TextEdit after closing every document) is a
        // legitimate state, observable through its menus. Waiting the full timeout for a window
        // there cost ~9 s on EVERY observation (measured); only a fresh launch waits.
        if wasRunning { return r }
        // A cold Calculator launch took longer than the prior 8-second window on this Mac;
        // wait for the AX tree rather than treating the startup delay as an app failure.
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard kill(r.processIdentifier, 0) == 0,
                  let current = NSRunningApplication(processIdentifier: r.processIdentifier), !current.isTerminated else {
                throw ObservationError.launchFailed(name)
            }
            let root = AXUIElementCreateApplication(current.processIdentifier)
            AXUIElementSetMessagingTimeout(root, 0.5)
            let wins: [AXUIElement] = attr(root, kAXWindowsAttribute) ?? []
            if !wins.isEmpty || current.isFinishedLaunching { return current }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        // Some apps legitimately have no window (menu-only); observation can still use menus.
        if let current = NSRunningApplication(processIdentifier: r.processIdentifier), current.isFinishedLaunching { return current }
        throw ObservationError.notReady(name)
    }

    public func observe(app name: String?) async throws -> Observation {
        guard Self.trusted else { throw ObservationError.accessibilityDenied }
        let ra: NSRunningApplication
        if let n = name {
            guard let existing = Self.app(named: n), await Self.waitForExistingApp(existing) else {
                return Observation(app: n, window: "", elements: [], appTerminated: true)
            }
            ra = existing
        }
        else if let f = NSWorkspace.shared.frontmostApplication { ra = f }
        else { throw ObservationError.appNotFound("frontmost app") }
        let root = AXUIElementCreateApplication(ra.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1.0)
        // Chromium/Electron apps (Dia, Chrome, Arc, ...) build their web-content AX tree only
        // when an assistive client asks for it. This is the documented opt-in, not a bypass.
        if Self.enableWebAccessibility(root, pid: ra.processIdentifier) { try? await Task.sleep(nanoseconds: 350_000_000) }
        let initiallyFocusedWindow: AXUIElement? = Self.attr(root, kAXFocusedWindowAttribute) ?? Self.attr(root, kAXMainWindowAttribute)
        var win = initiallyFocusedWindow
        // A Save/Open sheet can hold focus; walk up to its document window so the
        // observation keeps a real window identity and the sheet is reported as a dialog.
        if let focused = win, (Self.attr(focused, kAXRoleAttribute) as String?) == "AXSheet" {
            var node: AXUIElement? = focused
            for _ in 0..<4 {
                guard let current = node, let parent: AXUIElement = Self.attr(current, kAXParentAttribute) else { break }
                if (Self.attr(parent, kAXRoleAttribute) as String?) == "AXWindow" { win = parent; break }
                node = parent
            }
        }
        if win == nil {
            for _ in 0..<8 {
                try? await Task.sleep(nanoseconds: 150_000_000)
                win = Self.attr(root, kAXFocusedWindowAttribute) ?? Self.attr(root, kAXMainWindowAttribute)
                if win != nil { break }
            }
        }
        let attachedSheets: [AXUIElement] = win.flatMap { Self.attr($0, "AXSheets") } ?? []
        let panelCandidates = [initiallyFocusedWindow, win].compactMap { $0 } + attachedSheets
        let filePanelElement = panelCandidates.first(where: Self.isFileSelectionPanel)
        let filePanel = filePanelElement != nil
        var documentPath: String?
        if !filePanel {
            for element in [win, Optional(root)].compactMap({ $0 }) {
                if let raw: String = Self.attr(element, kAXDocumentAttribute) {
                    if raw.hasPrefix("/"), !raw.contains("\n") { documentPath = URL(fileURLWithPath: raw).standardizedFileURL.path; break }
                    if let url = URL(string: raw), url.isFileURL { documentPath = url.standardizedFileURL.path; break }
                }
                if let url: URL = Self.attr(element, kAXDocumentAttribute), url.isFileURL {
                    documentPath = url.standardizedFileURL.path; break
                }
            }
        }
        var elements: [UIElement] = []
        var refs: [String: AXUIElement] = [:]
        let observationID = UUID().uuidString
        var truncated = false
        let walkDeadline = Date().addingTimeInterval(1.2)
        if let w = win {
            Self.walk(w, depth: 0, into: &elements, refs: &refs, observationID: observationID,
                      browser: BrowserController.supported.contains(ra.localizedName ?? ""),
                      sensitiveFilePanel: filePanel, deadline: walkDeadline, truncated: &truncated)
        }
        if let panel = filePanelElement, let window = win, !CFEqual(window, panel) {
            Self.walk(panel, depth: 0, into: &elements, refs: &refs, observationID: observationID,
                      sensitiveFilePanel: true, deadline: walkDeadline, truncated: &truncated)
        }
        var menus: [String: Bool] = [:]; var checked = Set<String>()
        if let cached = AXMenuCache.get(ra.processIdentifier) { (menus, checked) = cached }
        else {
            if let bar: AXUIElement = Self.attr(root, kAXMenuBarAttribute) { Self.menus(bar, path: [], into: &menus, checked: &checked, depth: 0) }
            AXMenuCache.set(ra.processIdentifier, menus, checked)
        }
        menus = NativeAXObservationPrivacy.safeMenus(menus)
        let dialog = win.flatMap { Self.modalDialog(in: $0, refs: &refs, elements: &elements,
                                                     observationID: observationID, suppressFileContent: filePanel) }
        let front = NSWorkspace.shared.frontmostApplication
        let own = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier && name != nil
        AXRefCache.shared.set(refs, menuRoot: root, appPID: ra.processIdentifier)
        AXRefCacheFrames.set(elements)
        return Observation(app: ra.localizedName ?? "", window: win.flatMap { Self.attr($0, kAXTitleAttribute) } ?? "",
                           elements: elements, menus: menus, checkedMenus: checked, ownedByAssistant: own, dialog: dialog,
                           appTerminated: false, documentPath: documentPath, truncated: truncated)
    }

    /// Finds an attached sheet or a dialog window and its default button (AXDefaultButton).
    /// The button is guaranteed to be bindable through `refs` (appended if the tree walk missed it).
    /// Fresh global (top-left origin, points) centre of a live element, only if it lies on a display.
    static func liveCenter(_ ref: AXUIElement) -> CGPoint? {
        guard let pv: AXValue = attr(ref, kAXPositionAttribute), let sv: AXValue = attr(ref, kAXSizeAttribute) else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
        guard s.width > 1, s.height > 1 else { return nil }
        var rect = CGRect(origin: p, size: s)
        // Clip to the visible part of the enclosing window (long documents/web pages extend past it).
        if let win: AXUIElement = attr(ref, kAXWindowAttribute),
           let wp: AXValue = attr(win, kAXPositionAttribute), let ws: AXValue = attr(win, kAXSizeAttribute) {
            var q = CGPoint.zero, z = CGSize.zero
            AXValueGetValue(wp, .cgPoint, &q); AXValueGetValue(ws, .cgSize, &z)
            rect = rect.intersection(CGRect(origin: q, size: z))
            guard !rect.isNull, rect.width > 1, rect.height > 1 else { return nil }
        }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        var count: UInt32 = 0
        var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        guard CGGetDisplaysWithPoint(c, 8, &ids, &count) == .success, count > 0 else { return nil }
        return c
    }

    /// Coordinate click at a revalidated element centre. Confirms via hit-testing that the
    /// element (or a descendant) is what is actually under that point before clicking.
    static func clickCenter(of ref: AXUIElement, app ra: NSRunningApplication) async -> Bool {
        if !isFrontmost(ra), !(await activateAndWait(ra)) { return false }
        guard let c = liveCenter(ref) else { return false }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(c.x), Float(c.y), &hit) == .success, let h = hit else { return false }
        var node: AXUIElement? = h, ok = false
        for _ in 0..<8 { guard let n = node else { break }; if CFEqual(n, ref) { ok = true; break }; node = attr(n, kAXParentAttribute) }
        guard ok else { return false }   // something else (overlay, popover) covers the target
        let src = CGEventSource(stateID: .hidSystemState)
        guard let d = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: c, mouseButton: .left),
              let u = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: c, mouseButton: .left) else { return false }
        d.post(tap: .cghidEventTap); try? await Task.sleep(nanoseconds: 40_000_000); u.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 120_000_000)
        return true
    }

    static func modalDialog(in win: AXUIElement, refs: inout [String: AXUIElement], elements: inout [UIElement],
                            observationID: String, suppressFileContent: Bool = false) -> ModalDialog? {
        var candidate: AXUIElement? = nil
        let kids: [AXUIElement] = attr(win, kAXChildrenAttribute) ?? []
        let sheets: [AXUIElement] = attr(win, "AXSheets") ?? []
        if let sheet = sheets.first ?? kids.first(where: { (attr($0, kAXRoleAttribute) as String?) == "AXSheet" }) { candidate = sheet }
        else if (attr(win, kAXRoleAttribute) as String?) == "AXSheet" { candidate = win }
        else if let sub: String = attr(win, kAXSubroleAttribute), sub == "AXDialog" || sub == "AXSystemDialog" { candidate = win }
        guard let d = candidate else { return nil }
        var buttons: [String] = [], texts: [String] = [], hasInput = false
        func scan(_ e: AXUIElement, _ depth: Int) {
            guard depth < 8 else { return }
            let role: String = attr(e, kAXRoleAttribute) ?? ""
            if NativeAXObservationPrivacy.suppressesFileListNode(role: role, inFilePanel: suppressFileContent) { return }
            if role == "AXButton", let t: String = attr(e, kAXTitleAttribute), !t.isEmpty { buttons.append(t) }
            if !suppressFileContent, role == "AXStaticText", let v: String = attr(e, kAXValueAttribute), !v.isEmpty { texts.append(v) }
            if role == "AXTextField" || role == "AXTextArea" || role == "AXOutline" || role == "AXBrowser" { hasInput = true }
            for k in (attr(e, kAXChildrenAttribute) as [AXUIElement]? ?? []) { scan(k, depth + 1) }
        }
        scan(d, 0)
        if suppressFileContent { hasInput = true }
        var def: String? = nil
        if let b: AXUIElement = attr(d, kAXDefaultButtonAttribute), let t: String = attr(b, kAXTitleAttribute), !t.isEmpty {
            def = t
            if !elements.contains(where: { $0.role == "button" && $0.label == t }) {
                let id = "\(observationID)-dlg"
                elements.append(UIElement(id: id, role: "button", label: t)); refs[id] = b
            }
        }
        let title = suppressFileContent ? ["File selection dialog"] : (((attr(d, kAXTitleAttribute) as String?).map { [$0] } ?? []) + texts)
        return ModalDialog(title: String(title.joined(separator: " ").prefix(300)), buttons: buttons, defaultButton: def, hasTextInput: hasInput)
    }

    private static func isFileSelectionPanel(_ window: AXUIElement) -> Bool {
        func containsFileList(_ element: AXUIElement, depth: Int = 0) -> Bool {
            guard depth < 12 else { return false }
            let role: String = attr(element, kAXRoleAttribute) ?? ""
            if ["AXBrowser", "AXOutline", "AXTable", "AXList"].contains(role) { return true }
            return (attr(element, kAXChildrenAttribute) as [AXUIElement]? ?? []).contains {
                containsFileList($0, depth: depth + 1)
            }
        }
        return NativeAXObservationPrivacy.isFilePanel(
            role: attr(window, kAXRoleAttribute) ?? "",
            subrole: attr(window, kAXSubroleAttribute),
            title: attr(window, kAXTitleAttribute),
            hasFileList: containsFileList(window)
        )
    }

    static func walk(_ e: AXUIElement, depth: Int, into out: inout [UIElement], refs: inout [String: AXUIElement], observationID: String,
                     browser: Bool = false, inWeb: Bool = false,
                     containerContext: String? = nil,
                     sensitiveFilePanel: Bool = false,
                     deadline: Date = Date().addingTimeInterval(1.2), truncated: inout Bool) {
        if Date() >= deadline || out.count >= 700 { truncated = true; return }
        let role: String = attr(e, kAXRoleAttribute) ?? ""
        if NativeAXObservationPrivacy.suppressesFileListNode(role: role, inFilePanel: sensitiveFilePanel) { return }
        let web = inWeb || role == "AXWebArea"
        // Web dialogs (aria-modal) hide the page behind them from AX; report them so the
        // planner knows why page controls are missing instead of picking browser chrome.
        if web, role == "AXGroup", (attr(e, kAXSubroleAttribute) as String?) == "AXApplicationDialog"
            || (attr(e, kAXRoleDescriptionAttribute) as String?) == "dialog" {
            out.append(UIElement(id: "\(observationID)-d\(out.count)", role: "webdialog", label: "Web page dialog is open (page content behind it is hidden)"))
        }
        guard depth < 40, out.count < 700 else { truncated = true; return }
        // History/log entries (e.g. past calculations) are stale content, not current state:
        // including them produced false "already satisfied" verifications.
        if let ident: String = attr(e, kAXIdentifierAttribute),
           ident.range(of: "record|history", options: [.caseInsensitive, .regularExpression]) != nil { return }
        // Static text exposes its visible content via AXValue (e.g. Calculator's display).
        let value: String? = role == "AXStaticText" ? attr(e, kAXValueAttribute) : nil
        let labelParts = [value, attr(e, kAXTitleAttribute) as String?, attr(e, kAXDescriptionAttribute), attr(e, kAXHelpAttribute)]
            + (sensitiveFilePanel ? [] : [attr(e, kAXFilenameAttribute) as String?])
        let label = labelParts
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let interesting: Set<String> = ["AXButton", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton", "AXDisclosureTriangle",
                                        "AXTextField", "AXTextArea", "AXLink", "AXTab", "AXCell", "AXStaticText", "AXRow", "AXScrollArea"]
        if interesting.contains(role), !label.isEmpty || role == "AXTextArea" || role == "AXTextField" || role == "AXScrollArea" {
            var frame = [0.0, 0, 0, 0]
            if let pv: AXValue = attr(e, kAXPositionAttribute), let sv: AXValue = attr(e, kAXSizeAttribute) {
                var p = CGPoint.zero, s = CGSize.zero
                AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
                frame = [p.x, p.y, s.width, s.height]
            }
            let enabled: Bool = attr(e, kAXEnabledAttribute) ?? true
            let sel: Bool = (attr(e, kAXSelectedAttribute) ?? false) || ((attr(e, kAXValueAttribute) as NSNumber?)?.intValue == 1 && role != "AXTextArea")
            // References are observation-scoped: another concurrent observation
            // can invalidate one, but must never rebind it to a different control.
            let id = "\(observationID)-e\(out.count)"
            // Editable content for verification only; secure fields are never read.
            let sub: String = attr(e, kAXSubroleAttribute) ?? ""
            var content: String? = nil
            if !sensitiveFilePanel, (role == "AXTextArea" || role == "AXTextField"), sub != "AXSecureTextField" {
                content = (attr(e, kAXValueAttribute) as String?).map { String($0.prefix(4000)) }
            }
            var shown = role == "AXTextArea" && label.isEmpty ? "text area" : (role == "AXScrollArea" && label.isEmpty ? "scroll area" : label)
            if sensitiveFilePanel, role == "AXTextField" {
                shown = NativeAXObservationPrivacy.safeFilePanelFieldLabel(
                    identifier: attr(e, kAXIdentifierAttribute), existingLabel: label)
            }
            if browser, !web, role == "AXTextArea" || role == "AXTextField" { shown = "browser address bar (not page content)" }
            else if browser, web, role == "AXTextArea" || role == "AXTextField",
                    let ph: String = attr(e, kAXPlaceholderValueAttribute), !ph.isEmpty, shown == "text area" { shown = "page field: \(ph)" }
            out.append(UIElement(id: id, role: role.replacingOccurrences(of: "AX", with: "").lowercased(),
                                 label: shown,
                                 enabled: enabled, selected: sel, frame: frame, value: content,
                                 context: containerContext.flatMap { $0 == shown ? nil : $0 }))
            refs[id] = e
        }
        var nextContext = containerContext
        if ["AXRow", "AXCell", "AXGroup", "AXListItem"].contains(role), !label.isEmpty, label.count <= 80 {
            nextContext = label
        }
        let kids: [AXUIElement] = attr(e, kAXChildrenAttribute) ?? []
        for k in kids {
            if Date() >= deadline || out.count >= 700 { truncated = true; break }
            walk(k, depth: depth + 1, into: &out, refs: &refs, observationID: observationID, browser: browser,
                 inWeb: web, containerContext: nextContext, sensitiveFilePanel: sensitiveFilePanel,
                 deadline: deadline, truncated: &truncated)
        }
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
        case "press", "click":
            guard var el = element, let ra = Self.target(for: obs) else { throw AXActionFailure.targetUnavailable.error }
            var current = obs
            if !Self.isFrontmost(ra) {
                guard !Task.isCancelled else { throw CancellationError() }
                guard await Self.activateAndWait(ra) else { throw AXActionFailure.activationTimedOut.error }
                guard let fresh = try? await observe(app: obs.app) else { throw AXActionFailure.observationRefreshFailed.error }
                guard obs.window.isEmpty || fresh.window == obs.window else { throw AXActionFailure.windowChanged.error }
                let matches = fresh.elements.filter { $0.role == el.role && $0.label == el.label && $0.enabled }
                guard matches.count == 1, let refreshed = matches.first else { throw AXActionFailure.targetChanged.error }
                current = fresh; el = refreshed
            }
            guard let currentApp = Self.target(for: current),
                  let ref = AXRefCache.shared.ref(el.id, appPID: currentApp.processIdentifier) else { throw AXActionFailure.referenceUnavailable.error }
            let pressError = step.action == "press" ? AXUIElementPerformAction(ref, kAXPressAction as CFString) : .failure
            if step.action == "press", pressError == .success { return true }
            // Visual fallback: controls that ignore AXPress (some web/custom views). The frame is
            // re-read from the live element (never the stale observation) and must be on screen.
            if await Self.clickCenter(of: ref, app: currentApp) { return true }
            throw AXActionFailure.actionRejected.error
        case "scroll":
            guard let ra = Self.target(for: obs) else { return false }
            let dir = (step.text ?? "down").lowercased()
            let lines: Int32 = dir.contains("up") ? 8 : -8
            let horizontal = dir.contains("left") || dir.contains("right")
            var ref: AXUIElement? = element.flatMap { AXRefCache.shared.ref($0.id, appPID: ra.processIdentifier) }
            if ref == nil {
                let root = AXUIElementCreateApplication(ra.processIdentifier)
                ref = Self.attr(root, kAXFocusedWindowAttribute)
            }
            guard let ref, let c = Self.liveCenter(ref) else { return false }
            if !Self.isFrontmost(ra), !(await Self.activateAndWait(ra)) { return false }
            guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 2,
                                  wheel1: horizontal ? 0 : lines, wheel2: horizontal ? (dir.contains("left") ? 8 : -8) : 0, wheel3: 0) else { return false }
            e.location = c
            e.post(tap: .cghidEventTap)
            try? await Task.sleep(nanoseconds: 120_000_000)
            return true
        case "type":
            // Fallback: the app's currently focused editable element (sheets such as Finder's
            // "Go to Folder" are often not in the observed window tree). Never a coordinate click.
            if element == nil, let ra = Self.target(for: obs) {
                // Save/open panels and sheets are often out-of-process: the app root doesn't expose
                // their focused field, but the system-wide focus does while the target is frontmost.
                // Measured: setting AXValue there drives the panel; per-character keystrokes did not.
                let systemFocus: AXUIElement? = Self.isFrontmost(ra) ? Self.attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) : nil
                if let f = systemFocus {
                    let sub: String = Self.attr(f, kAXSubroleAttribute) ?? ""
                    var owner: pid_t = 0
                    var settable = DarwinBoolean(false)
                    if sub != "AXSecureTextField", AXUIElementGetPid(f, &owner) == .success,
                       owner != ra.processIdentifier,
                       AXUIElementIsAttributeSettable(f, kAXValueAttribute as CFString, &settable) == .success, settable.boolValue {
                        return AXUIElementSetAttributeValue(f, kAXValueAttribute as CFString, (step.text ?? "") as CFTypeRef) == .success
                    }
                }
            }
            guard let ra = Self.target(for: obs) else { return false }
            let ref: AXUIElement?
            if let element { ref = AXRefCache.shared.ref(element.id, appPID: ra.processIdentifier) }
            else { ref = AXRefCache.shared.firstText(ids: obs.elements.map(\.id), appPID: ra.processIdentifier) }
            guard let ref else { return false }
            let sub: String = Self.attr(ref, kAXSubroleAttribute) ?? ""
            guard sub != "AXSecureTextField" else { return false }
            let role: String = Self.attr(ref, kAXRoleAttribute) ?? ""
            guard ["AXTextField", "AXTextArea"].contains(role) || Self.inWebArea(ref) else { return false }
            let replacement = step.text ?? ""
            // Activate the target app BEFORE setting AX focus: activation can reset the
            // first-responder status that AXFocusedAttribute just set (observed in TextEdit).
            if !Self.isFrontmost(ra) {
                guard await Self.activateAndWait(ra) else { return false }
            }
            AXUIElementSetAttributeValue(ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
            let axRoot = AXUIElementCreateApplication(ra.processIdentifier)
            func focusedElement() -> AXUIElement? {
                Self.attr(axRoot, kAXFocusedUIElementAttribute)
                    ?? (Self.isFrontmost(ra) ? Self.attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) : nil)
            }
            // Confirm keyboard focus reached the intended target before sending keystrokes.
            // A focused element in another field or another window would receive the text.
            func isWithin(_ candidate: AXUIElement, _ ancestor: AXUIElement) -> Bool {
                var node: AXUIElement? = candidate
                for _ in 0..<8 {
                    guard let current = node else { return false }
                    if CFEqual(current, ancestor) { return true }
                    node = Self.attr(current, kAXParentAttribute)
                }
                return false
            }
            func focusedElementInTargetWindow() -> AXUIElement? {
                guard let f = focusedElement() else { return nil }
                if !obs.window.isEmpty, let window: AXUIElement = Self.attr(f, kAXWindowAttribute) {
                    let title: String = Self.attr(window, kAXTitleAttribute) ?? ""
                    if !title.isEmpty, !title.contains(obs.window), !obs.window.contains(title) { return nil }
                }
                return f
            }
            func focusIsTarget() -> Bool {
                guard let f = focusedElementInTargetWindow() else { return false }
                if CFEqual(f, ref) { return true }
                // Web contenteditable focuses an inner node; it must be inside the target,
                // never merely any group in the same application.
                if Self.inWebArea(ref), isWithin(f, ref) { return true }
                return false
            }
            if !focusIsTarget(), let el = element, el.frame.count == 4 {
                let pt = CGPoint(x: el.frame[0] + el.frame[2] / 2, y: el.frame[1] + el.frame[3] / 2)
                _ = await DesktopClick.click(at: pt, app: obs.app)
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard focusIsTarget() else { return false }
            // Web editors (contenteditable, e.g. chat composers) can report AX writes as
            // successful without changing the DOM. Type real keystrokes everywhere and let
            // the caller confirm the value from a fresh observation.
            let beforeNative: String = Self.attr(ref, kAXValueAttribute) ?? ""
            // Prefer posting to the target process: system-wide (HID) key events were
            // observed to drop intermittently for background automation, while direct
            // process events are reliable. Use the session tap only when keyboard focus
            // belongs to an out-of-process panel/sheet (save/open panels).
            var focusPid: pid_t = ra.processIdentifier
            if let f = focusedElement() { AXUIElementGetPid(f, &focusPid) }
            let typePid: pid_t? = (focusPid == ra.processIdentifier) ? ra.processIdentifier : nil
            // Native editors ignore multi-character Unicode key events (verified in TextEdit),
            // while web contenteditable fields accept them: chunk only where it is safe.
            let chunk = Self.inWebArea(ref) ? 16 : 1
            guard await Self.typeKeystrokes(replacement, pid: typePid, chunk: chunk) else { return false }
            // Give the app a moment to publish the value. Verification is independent and
            // belongs to the caller; event dispatch alone is never reported as success.
            let needle = String(replacement.prefix(24))
            let polls = Self.inWebArea(ref) ? 12 : 10
            for _ in 0..<polls {
                let after: String = Self.attr(ref, kAXValueAttribute) ?? ""
                if after != beforeNative && after.contains(needle) { break }
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            return true
        case "menu":
            AXMenuCache.invalidate()
            guard let ra = Self.target(for: obs) else { return false }
            return AXRefCache.shared.pressMenu(step.target.components(separatedBy: " > "), appPID: ra.processIdentifier)
        case "key":
            // Keystrokes to the target app only (never a guessed coordinate click).
            guard let ra = Self.target(for: obs) else { return false }
            if !Self.isFrontmost(ra), !(await Self.activateAndWait(ra)) { return false }
            let text = (step.text?.isEmpty == false ? step.text : step.target) ?? ""
            let src = CGEventSource(stateID: .hidSystemState)
            // Panels and sheets belong to system services: while the target is frontmost
            // and keyboard focus is in another process, the session tap reaches them.
            // Everything else goes directly to the target process, which is reliable
            // (session-tap key events were observed to drop intermittently).
            var focusPid: pid_t = 0
            if Self.isFrontmost(ra), let f: AXUIElement = Self.attr(AXUIElementCreateSystemWide(), kAXFocusedUIElementAttribute) {
                AXUIElementGetPid(f, &focusPid)
            }
            let toHID = Self.isFrontmost(ra) && focusPid != 0 && focusPid != ra.processIdentifier
            func post(_ e: CGEvent) { if toHID { e.post(tap: .cghidEventTap) } else { e.postToPid(ra.processIdentifier) } }
            // Named keys and modifier combos ("return", "cmd+o", "cmd+shift+g").
            if let (code, flags) = KeyNames.parse(text) {
                guard let d = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true),
                      let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false) else { return false }
                d.flags = flags; up.flags = flags
                post(d); post(up)
                try? await Task.sleep(nanoseconds: 150_000_000)
                return true
            }
            AXMenuCache.invalidate()
            return await Self.typeKeystrokes(text, pid: toHID ? nil : ra.processIdentifier, chunk: 1)
        case "open_app":
            guard let ra = try? await Self.ensureReady(step.target) else { return false }
            // ensureReady returns an existing process without activating it. An explicit
            // open_app step must put that application's current window in front before the
            // ObjectiveEngine replans against its controls.
            return await Self.activateAndWait(ra)
        default: return false
        }
    }
}

/// Short-lived menu-bar snapshot per process. Menus change only through app state, so a
/// scan is reused for ~1.5 s between control presses and dropped after any menu or key action
/// (which can change enabled/checked items). Never reused across processes.
enum AXMenuCache {
    nonisolated(unsafe) static var entry: (pid: pid_t, at: Date, menus: [String: Bool], checked: Set<String>)?
    static let l = NSLock()
    static func get(_ pid: pid_t) -> ([String: Bool], Set<String>)? {
        l.lock(); defer { l.unlock() }
        guard let e = entry, e.pid == pid, Date().timeIntervalSince(e.at) < 1.5 else { return nil }
        return (e.menus, e.checked)
    }
    static func set(_ pid: pid_t, _ m: [String: Bool], _ c: Set<String>) { l.lock(); entry = (pid, Date(), m, c); l.unlock() }
    static func invalidate() { l.lock(); entry = nil; l.unlock() }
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
    private var refs: [String: AXUIElement] = [:]; private var root: AXUIElement?; private var appPID: pid_t?; private let l = NSLock()
    func set(_ r: [String: AXUIElement], menuRoot: AXUIElement, appPID: pid_t) { l.lock(); refs = r; root = menuRoot; self.appPID = appPID; l.unlock() }
    var pid: pid_t? { l.lock(); defer { l.unlock() }; return appPID }
    func ref(_ id: String, appPID: pid_t) -> AXUIElement? { l.lock(); defer { l.unlock() }; return self.appPID == appPID ? refs[id] : nil }
    func firstText(ids: [String], appPID: pid_t) -> AXUIElement? {
        l.lock(); defer { l.unlock() }
        guard self.appPID == appPID else { return nil }
        return ids.compactMap { refs[$0] }.first { (AXEnvironment.attr($0, kAXRoleAttribute) as String?) == "AXTextArea" }
    }
    func pressMenu(_ path: [String], appPID: pid_t) -> Bool {
        l.lock(); let r = self.appPID == appPID ? root : nil; l.unlock()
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

/// Named keys / combos for the `key` action. Plain text returns nil (typed as characters).
enum KeyNames {
    static let codes: [String: CGKeyCode] = [
        "return": 36, "enter": 36, "tab": 48, "space": 49, "delete": 51, "backspace": 51, "escape": 53, "esc": 53,
        "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119, "pageup": 116, "pagedown": 121,
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32, "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46,
    ]
    /// US-layout key codes for digits, operators and space (shift flag where needed).
    static let ascii: [Character: (CGKeyCode, Bool)] = [
        "0": (29, false), "1": (18, false), "2": (19, false), "3": (20, false), "4": (21, false),
        "5": (23, false), "6": (22, false), "7": (26, false), "8": (28, false), "9": (25, false),
        ".": (47, false), "=": (24, false), "-": (27, false), "/": (44, false), " ": (49, false),
        "+": (24, true), "*": (28, true), "(": (25, true), ")": (29, true), "%": (23, true),
    ]
    static func asciiCodes(_ s: String) -> [(CGKeyCode, Bool)]? {
        var out: [(CGKeyCode, Bool)] = []
        for ch in s { guard let k = ascii[ch] else { return nil }; out.append(k) }
        return out.isEmpty ? nil : out
    }
    static func parse(_ raw: String) -> (CGKeyCode, CGEventFlags)? {
        let t = raw.lowercased().trimmingCharacters(in: .whitespaces)
        let parts = t.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        var flags = CGEventFlags()
        for m in parts.dropLast() {
            switch m {
            case "cmd", "command": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "opt", "option", "alt": flags.insert(.maskAlternate)
            case "ctrl", "control": flags.insert(.maskControl)
            default: return nil
            }
        }
        guard let last = parts.last, let code = codes[last] else { return nil }
        // A single letter alone is ordinary text, not a named key.
        if flags.isEmpty && last.count == 1 { return nil }
        return (code, flags)
    }
}
