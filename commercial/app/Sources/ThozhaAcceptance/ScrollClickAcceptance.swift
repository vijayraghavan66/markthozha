import AppKit
import ApplicationServices
import ThozhaAX
import ThozhaCore

/// Disposable TextEdit fixture: verifies generalized `scroll` (scroll bar position changes)
/// and visual-fallback `click` (hit-tested real click moves focus into the text area).
func scrollClickAcceptance() async -> [String: Any] {
    guard AXEnvironment.trusted else { return ["error": "Accessibility not granted"] }
    let ax = AXEnvironment()
    var out: [String: Any] = [:]
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-scroll-\(UUID().uuidString)")
    let file = dir.appendingPathComponent("Thozha-Scroll-\(UUID().uuidString.prefix(8)).txt")
    let token = file.deletingPathExtension().lastPathComponent
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try (1...400).map { "Disposable line \($0)" }.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        guard let url = AXEnvironment.installedURL("TextEdit") else { return ["error": "TextEdit missing"] }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: cfg)
        var obs: Observation?
        for _ in 0..<40 { let o = try await ax.observe(app: "TextEdit"); if o.window.contains(token) { obs = o; break }; try await Task.sleep(for: .milliseconds(100)) }
        guard let o = obs, let area = o.elements.first(where: { $0.role == "scrollarea" }) else { return ["error": "fixture window/scroll area not observed"] }
        func scrollValue() -> Double? {
            guard let ra = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first else { return nil }
            let root = AXUIElementCreateApplication(ra.processIdentifier)
            var w: CFTypeRef?; AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &w)
            func find(_ e: AXUIElement, _ d: Int) -> Double? {
                var r: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &r)
                if (r as? String) == "AXScrollBar" {
                    var or: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXOrientationAttribute as CFString, &or)
                    if (or as? String) == "AXVerticalOrientation" { var v: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXValueAttribute as CFString, &v); return (v as? NSNumber)?.doubleValue }
                }
                guard d < 8 else { return nil }
                var k: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &k)
                for c in (k as? [AXUIElement]) ?? [] { if let x = find(c, d + 1) { return x } }
                return nil
            }
            return w.map { find($0 as! AXUIElement, 0) } ?? nil
        }
        let before = scrollValue() ?? -1
        let t0 = Date()
        let scrolled = try await ax.perform(PlanStep(action: "scroll", target: area.label, text: "down"), on: area, in: o)
        try await Task.sleep(for: .milliseconds(300))
        let after = scrollValue() ?? -1
        out["scroll"] = ["dispatch": scrolled, "before": before, "after": after, "verified": after > before, "ms": Int(Date().timeIntervalSince(t0) * 1000)]
        let o2 = try await ax.observe(app: "TextEdit")
        if let ta = o2.elements.first(where: { $0.role == "textarea" }) {
            let t1 = Date()
            let clicked = try await ax.perform(PlanStep(action: "click", target: ta.label), on: ta, in: o2)
            let o3 = try await ax.observe(app: "TextEdit")
            out["click"] = ["dispatch": clicked, "still_fixture": o3.window.contains(token), "ms": Int(Date().timeIntervalSince(t1) * 1000)]
        }
        if let latest = try? await ax.observe(app: "TextEdit"), latest.window.contains(token) {
            _ = try? await ax.perform(PlanStep(action: "key", target: "", text: "cmd+w"), on: nil, in: latest)
        }
        try? FileManager.default.removeItem(at: dir)
    } catch { out["error"] = "\(error)" }
    return out
}
