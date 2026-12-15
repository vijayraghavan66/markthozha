import AppKit
import ApplicationServices
import ThozhaCore

/// Direct "click this visible control" path shared by voice, chat and acceptance tests.
/// Semantic (Accessibility) targeting first; coordinate clicks only at a freshly
/// hit-tested point; outcome judged from before/after state, never from the event post.
public enum DesktopClick {
    static let clickable: Set<String> = ["button", "link", "checkbox", "radiobutton", "popupbutton", "menubutton", "tab", "cell", "row"]

    public enum Match: Equatable { case unique(UIElement), ambiguous([UIElement]), none }

    static func norm(_ s: String) -> String {
        s.lowercased().folding(options: .diacriticInsensitive, locale: nil)
            .replacingOccurrences(of: #"[^\p{L}\p{N} ]"#, with: " ", options: .regularExpression)
            .split(separator: " ").joined(separator: " ")
    }

    /// Exact label beats containment beats all-words. Several equally good candidates → ambiguous (never guess).
    public static func match(_ target: String, in obs: Observation) -> Match {
        let t = norm(target.replacingOccurrences(of: #"(?i)\b(the|button|link|tab|icon|control)\b"#, with: " ", options: .regularExpression))
        guard !t.isEmpty else { return .none }
        let usable = obs.elements.filter { $0.enabled && $0.frame.count == 4 && $0.frame[2] > 1 && $0.frame[3] > 1 && !$0.label.isEmpty }
        let ranked: [[UIElement]] = [
            usable.filter { norm($0.label) == t && clickable.contains($0.role) },
            usable.filter { norm($0.label) == t },
            usable.filter { norm($0.label).contains(t) && clickable.contains($0.role) },
            usable.filter { let l = norm($0.label); return clickable.contains($0.role) && t.split(separator: " ").allSatisfy { l.contains($0) } },
        ]
        for tier in ranked where !tier.isEmpty {
            // The same control can surface twice (e.g. button + its static text): collapse by frame.
            var seen = Set<String>(); let distinct = tier.filter { seen.insert($0.frame.map { String(Int($0)) }.joined(separator: ",")).inserted }
            return distinct.count == 1 ? .unique(distinct[0]) : .ambiguous(Array(distinct.prefix(6)))
        }
        return .none
    }

    /// Small, comparable state fingerprint for outcome verification.
    public struct State: Equatable, Sendable {
        public var window = "", focused = "", windows = 0, selected: [String] = [], dialog = "", values = 0, elements = 0
        public func diff(_ o: State) -> String? {
            if window != o.window { return "window changed to “\(o.window.prefix(60))”" }
            if windows != o.windows { return "window count \(windows)→\(o.windows)" }
            if dialog != o.dialog { return o.dialog.isEmpty ? "dialog closed" : "dialog opened" }
            if focused != o.focused { return "focus moved to \(o.focused.prefix(60))" }
            if selected != o.selected { return "selection changed" }
            if values != o.values { return "content changed" }
            if abs(elements - o.elements) > 2 { return "page content changed (\(elements)→\(o.elements) controls)" }
            return nil
        }
    }

    /// Result-bearing change only: focus movement alone never proves a click did anything.
    public static func effect(_ a: State, _ b: State) -> String? {
        var x = a; x.focused = b.focused
        return x.diff(b)
    }

    /// Local-only fingerprint. Callers retain only the digest, never raw display text.
    static func valueDigest(_ values: [String]) -> Int {
        values.joined(separator: "\u{0}").hashValue
    }

    /// Content fingerprint of the window (roles, labels, rounded frames). Detects content that
    /// changed inside an unchanged window between a screenshot and the click.
    public static func contentSignature(_ obs: Observation) -> Int {
        var h = Hasher()
        h.combine(obs.window)
        for e in obs.elements.prefix(400) {
            h.combine(e.role); h.combine(e.label)
            h.combine(e.frame.map { Int($0 / 4) })
        }
        return h.finalize()
    }

    /// Does the element under a visually grounded point plausibly identify the intended target?
    /// Unlabeled hit (e.g. a canvas or custom view): identity by geometry. The element under the
    /// point must be a tight container of the visually grounded box — not a page/web area/scroll
    /// view that merely contains it.
    public static func geometryMatches(hitFrame: CGRect?, hitRole: String, grounded: CGRect) -> Bool {
        guard let f = hitFrame, f.width > 0, grounded.width > 0 else { return false }
        if ["webarea", "scrollarea", "window", "application", "splitgroup", "textarea", "statictext"].contains(hitRole.lowercased()) { return false }
        let inter = f.intersection(grounded)
        guard !inter.isNull else { return false }
        let coverOfBox = (inter.width * inter.height) / (grounded.width * grounded.height)
        let tightness = (grounded.width * grounded.height) / (f.width * f.height)
        return coverOfBox >= 0.6 && tightness >= 0.2
    }

    public static func hitMatches(target: String, groundedLabel: String, hitLabel: String, hitRole: String) -> Bool {
        let h = norm(hitLabel)
        if h.isEmpty { return ["button", "link", "image", "checkbox", "radiobutton", "tab", "cell", "menubutton", "popupbutton"].contains(hitRole.lowercased()) }
        let words = Set((norm(target) + " " + norm(groundedLabel)).split(separator: " ").filter { $0.count > 2 })
        return words.isEmpty || words.contains { h.contains($0) }
    }

    public static func state(_ obs: Observation, pid: pid_t?) -> State {
        var s = State()
        s.window = obs.window
        s.windows = obs.elements.filter { $0.role == "window" }.count
        s.selected = obs.elements.filter(\.selected).map { "\($0.role):\($0.label)" }.sorted()
        s.dialog = obs.dialog?.title ?? ""
        var valueFacts = obs.elements.compactMap(\.value)
        // Some native result displays (notably macOS Calculator) expose their
        // changing value as an AXScrollArea labelled "Edit field". AXEnvironment
        // intentionally doesn't put that value into provider-facing observations;
        // hash it locally so a direct click can still be verified without sending
        // or persisting the text. Never read scroll-area values from browsers or
        // apps excluded by the native observation policy.
        if let pid, !BrowserController.supported.contains(obs.app), !ObservationPolicy.isSensitiveApp(obs.app) {
            for element in obs.elements where element.role == "scrollarea" && Self.norm(element.label) == "edit field" {
                guard let ref = AXRefCache.shared.ref(element.id, appPID: pid),
                      let raw = AXEnvironment.attr(ref, kAXValueAttribute) as String? else { continue }
                valueFacts.append(String(raw.prefix(256)))
            }
        }
        s.values = Self.valueDigest(valueFacts)
        s.elements = obs.elements.count
        if let pid {
            let root = AXUIElementCreateApplication(pid)
            var f: CFTypeRef?
            if AXUIElementCopyAttributeValue(root, kAXFocusedUIElementAttribute as CFString, &f) == .success, let el = f {
                let e = el as! AXUIElement
                let r: String = AXEnvironment.attr(e, kAXRoleAttribute) ?? ""
                let l: String = AXEnvironment.attr(e, kAXTitleAttribute) ?? AXEnvironment.attr(e, kAXDescriptionAttribute) ?? ""
                s.focused = "\(r) \(l)"
            }
        }
        return s
    }

    public static func pid(of app: String) -> pid_t? { AXEnvironment.app(named: app)?.processIdentifier }

    /// Semantic press of a uniquely matched element (AXPress, else hit-tested coordinate click).
    public static func press(_ el: UIElement, in obs: Observation) async throws -> Bool {
        try await AXEnvironment().perform(PlanStep(action: "press", target: el.label), on: el, in: obs)
    }

    /// Coordinate click for visual grounding. The point must lie on a display, belong to the
    /// expected app (fresh AX hit-test, never Thozha's own windows), and lie inside that app's window.
    /// Pure freshness rule for a visually grounded target: same process, same window, window has
    /// not moved/resized beyond `tolerance` points, and the point still lies inside it.
    public static func groundingFresh(capturedPID: pid_t, livePID: pid_t?, captured: CGRect, live: CGRect?, point: CGPoint,
                                      tolerance: CGFloat = 4) -> String? {
        guard let livePID, livePID == capturedPID else { return "the app restarted or changed since the screenshot" }
        guard let live else { return "the window closed or went off-screen since the screenshot" }
        if abs(live.minX - captured.minX) > tolerance || abs(live.minY - captured.minY) > tolerance
            || abs(live.width - captured.width) > tolerance || abs(live.height - captured.height) > tolerance {
            return "the window moved or resized since the screenshot"
        }
        return live.contains(point) ? nil : "the point is outside the window"
    }

    /// Hit-test without clicking: who owns the point and what accessible element is there.
    public static func hitTest(_ p: CGPoint) -> (pid: pid_t, role: String, label: String, frame: CGRect?)? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, let h = hit else { return nil }
        var hp: pid_t = 0; AXUIElementGetPid(h, &hp)
        let role: String = AXEnvironment.attr(h, kAXRoleAttribute) ?? ""
        let label: String = AXEnvironment.attr(h, kAXTitleAttribute) ?? AXEnvironment.attr(h, kAXDescriptionAttribute) ?? ""
        var pos: CFTypeRef?, size: CFTypeRef?; var o = CGPoint.zero, s = CGSize.zero
        var frame: CGRect?
        if AXUIElementCopyAttributeValue(h, kAXPositionAttribute as CFString, &pos) == .success,
           AXUIElementCopyAttributeValue(h, kAXSizeAttribute as CFString, &size) == .success,
           AXValueGetValue(pos as! AXValue, .cgPoint, &o), AXValueGetValue(size as! AXValue, .cgSize, &s) { frame = CGRect(origin: o, size: s) }
        return (hp, role.replacingOccurrences(of: "AX", with: ""), label, frame)
    }

    public static func click(at p: CGPoint, app: String, isCancelled: () -> Bool = { false }) async -> (ok: Bool, hit: String) {
        guard let ra = AXEnvironment.app(named: app) else { return (false, "app not running") }
        if !AXEnvironment.isFrontmost(ra) { ra.activate(); try? await Task.sleep(nanoseconds: 220_000_000) }
        if isCancelled() { return (false, "cancelled before clicking") }
        var count: UInt32 = 0; var ids = [CGDirectDisplayID](repeating: 0, count: 8)
        guard CGGetDisplaysWithPoint(p, 8, &ids, &count) == .success, count > 0 else { return (false, "point is off-screen") }
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &hit) == .success, let h = hit else {
            return (false, "nothing accessible under the point") }
        var hp: pid_t = 0; AXUIElementGetPid(h, &hp)
        guard hp == ra.processIdentifier else { return (false, "point is covered by another app") }
        let role: String = AXEnvironment.attr(h, kAXRoleAttribute) ?? ""
        let label: String = AXEnvironment.attr(h, kAXTitleAttribute) ?? AXEnvironment.attr(h, kAXDescriptionAttribute) ?? AXEnvironment.attr(h, kAXValueAttribute).map { "\($0 as String)" } ?? ""
        if isCancelled() { return (false, "cancelled before clicking") }
        let src = CGEventSource(stateID: .hidSystemState)
        guard let d = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left),
              let u = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left) else { return (false, "event") }
        d.post(tap: .cghidEventTap); try? await Task.sleep(nanoseconds: 40_000_000); u.post(tap: .cghidEventTap)
        try? await Task.sleep(nanoseconds: 120_000_000)
        return (true, "\(role.replacingOccurrences(of: "AX", with: "")) “\(String(label.prefix(60)))”")
    }

    /// Normalised 0–1000 box [ymin,xmin,ymax,xmax] in an image of `bounds` (global points) → centre point.
    public static func point(box: [Double], in bounds: CGRect) -> CGPoint {
        CGPoint(x: bounds.minX + (box[1] + box[3]) / 2 / 1000 * bounds.width,
                y: bounds.minY + (box[0] + box[2]) / 2 / 1000 * bounds.height)
    }
    public static func frameRect(box: [Double], in bounds: CGRect) -> CGRect {
        let f = frame(box: box, in: bounds); return CGRect(x: f[0], y: f[1], width: f[2], height: f[3])
    }

    public static func frame(box: [Double], in bounds: CGRect) -> [Double] {
        [bounds.minX + box[1] / 1000 * bounds.width, bounds.minY + box[0] / 1000 * bounds.height,
         (box[3] - box[1]) / 1000 * bounds.width, (box[2] - box[0]) / 1000 * bounds.height]
    }
}
