import AppKit
import ApplicationServices
import ThozhaCore
import ThozhaAX

/// Tests Dia's existing native Accessibility path without using the companion
/// extension. It reads no tab titles: the focused window's active AXWebArea
/// must first report the exact disposable loopback URL, then the test traverses
/// only that page subtree.
@MainActor
enum NativeDiaFixture {
    static let diaBundleID = "company.thebrowser.dia"
    static let fixtureHost = "127.0.0.1"
    static let fixturePort = 18766
    static let stateURL = URL(string: "http://127.0.0.1:18766/api/state")!

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private static func children(_ element: AXUIElement) -> [AXUIElement] {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value) == .success else { return [] }
        return value as? [AXUIElement] ?? []
    }

    /// Finds only an active page web area. Tab bars, toolbars and menus are skipped;
    /// only their AX roles/child structure are read, never their labels or values.
    private static func webArea(_ element: AXUIElement, depth: Int = 0) -> AXUIElement? {
        guard depth < 12 else { return nil }
        let role = string(element, kAXRoleAttribute as String) ?? ""
        if role == "AXWebArea" { return element }
        if ["AXTabGroup", "AXTabBar", "AXToolbar", "AXMenuBar"].contains(role) { return nil }
        for child in children(element) {
            if let found = webArea(child, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func find(_ root: AXUIElement, role targetRole: String, title targetTitle: String,
                             depth: Int = 0) -> AXUIElement? {
        guard depth < 16 else { return nil }
        if string(root, kAXRoleAttribute as String) == targetRole,
           string(root, kAXTitleAttribute as String) == targetTitle { return root }
        for child in children(root) {
            if let found = find(child, role: targetRole, title: targetTitle, depth: depth + 1) { return found }
        }
        return nil
    }

    private static func containsText(_ root: AXUIElement, _ text: String, depth: Int = 0) -> Bool {
        guard depth < 16 else { return false }
        if string(root, kAXValueAttribute as String)?.contains(text) == true
            || string(root, kAXTitleAttribute as String)?.contains(text) == true { return true }
        return children(root).contains { containsText($0, text, depth: depth + 1) }
    }

    private static func fixtureWebArea(in focusedWindow: AXUIElement) -> AXUIElement? {
        guard let area = webArea(focusedWindow) else { return nil }
        var rawDocument: CFTypeRef?
        guard AXUIElementCopyAttributeValue(area, kAXDocumentAttribute as CFString, &rawDocument) == .success else { return nil }
        let rawURL = (rawDocument as? URL)?.absoluteString ?? (rawDocument as? String ?? "")
        guard let url = URL(string: rawURL), url.scheme == "http", url.host == fixtureHost,
              url.port == fixturePort, ["", "/", "/index.html"].contains(url.path),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else { return nil }
        return area
    }

    private static func loopbackState() async -> (String?, Int?) {
        guard let (data, response) = try? await URLSession.shared.data(from: stateURL),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return (nil, nil) }
        return (object["state"] as? String, object["revision"] as? Int)
    }

    static func run(model: AppModel) async {
        func finish(_ status: String, _ detail: String, result: String? = nil, revision: Int? = nil) -> Never {
            var report: [String: Any] = [
                "kind": "native Accessibility Dia fixture",
                "status": status,
                "detail": detail,
                "extension_used": false,
                "provider_requests": 0,
                "other_tab_labels_read": false,
            ]
            if let result { report["fixture_state"] = result }
            if let revision { report["fixture_revision"] = revision }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
               let line = String(data: data, encoding: .utf8) { print(line) }
            try? FileManager.default.removeItem(at: model.paths.root)
            fflush(stdout)
            exit(status == "failed" ? 1 : 0)
        }

        guard AXEnvironment.trusted else { finish("skipped", "Accessibility is not granted to this Preview.") }
        let processes = NSWorkspace.shared.runningApplications.filter {
            $0.bundleIdentifier == diaBundleID && !$0.isTerminated
        }
        guard processes.count == 1, let dia = processes.first else {
            finish("skipped", "Dia is not running as one identifiable process.")
        }
        let application = AXUIElementCreateApplication(dia.processIdentifier)
        AXUIElementSetMessagingTimeout(application, 0.5)
        var rawWindow: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &rawWindow) == .success,
              let rawWindow else {
            finish("skipped", "Dia's focused window is not the named disposable fixture; no page controls were read.")
        }
        let focusedWindow = rawWindow as! AXUIElement
        guard let activePage = fixtureWebArea(in: focusedWindow) else {
            finish("skipped", "Dia's focused window is not the exact localhost fixture; no page controls were read.")
        }
        let (beforeState, beforeRevision) = await loopbackState()
        guard beforeState == "State: ready", beforeRevision == 0,
              containsText(activePage, "State: ready"),
              let button = find(activePage, role: "AXButton", title: "Toggle fixture") else {
            finish("skipped", "The active fixture is not in its initial ready state; no click was sent.")
        }
        let dispatched = AXUIElementPerformAction(button, kAXPressAction as CFString) == .success
        guard dispatched else { finish("failed", "Accessibility refused the fixture button press.") }

        var pageState: String?
        for _ in 0..<20 {
            try? await Task.sleep(for: .milliseconds(100))
            guard let currentWindow: AXUIElement = {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success else { return nil }
                return value.map { $0 as! AXUIElement }
            }(), let currentPage = fixtureWebArea(in: currentWindow) else { break }
            if containsText(currentPage, "State: advanced") { pageState = "State: advanced"; break }
        }
        let (verifiedState, verifiedRevision) = await loopbackState()
        guard pageState == "State: advanced", verifiedState == "State: advanced", verifiedRevision == 1 else {
            finish("unverified", "The page action lacked matching AX and loopback postcondition evidence.", result: verifiedState, revision: verifiedRevision)
        }
        finish("passed", "The active disposable Dia page was clicked and independently verified through its local API.",
               result: verifiedState, revision: verifiedRevision)
    }
}
