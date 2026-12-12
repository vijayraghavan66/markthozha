import AppKit
import ThozhaAX
import ThozhaCore

/// Production "click / show this visible control" path (voice `click_control` tool and chat).
/// Order: fresh AX observation → unique semantic match → Pointer → AXPress (hit-tested
/// coordinate fallback inside perform) → re-observe and compare. If Accessibility can't see
/// the control, an authorized window capture is grounded by Gemini, the point is hit-tested
/// against the target app, then clicked. Ambiguity is reported, never guessed.
extension AppModel {
    func clickControl(_ target: String, app requested: String?, showOnly: Bool, conversation conv: String) async -> [String: Any] {
        guard AXEnvironment.trusted else { return ["status": "unavailable", "error": "Accessibility permission is off for Thozha Preview."] }
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.runningApplications.first { $0.isActive && $0.processIdentifier != me }?.localizedName
        guard let app = requested.flatMap({ Self.knownApp($0) }) ?? front ?? lastAppByConversation[conv] else {
            return ["status": "failed", "error": "No target app is in front."] }
        guard !ObservationPolicy.isSensitiveApp(app) else {
            return ["status": "refused", "error": "\(app) is excluded from observation and control for privacy (Settings › Privacy)."] }
        let t = tasks.create(objective: "\(showOnly ? "Show" : "Click") “\(target.prefix(60))” in \(app)", role: "computer", conversation: conv)
        tasks.setState(t.id, .running); refresh()
        let t0 = Date()
        func finish(_ state: TaskRecord.State, _ msg: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            tasks.setState(t.id, state, result: "\(msg) · \(ms) ms"); refresh()
            var r: [String: Any] = ["status": state.rawValue, "result": msg, "app": app, "ms": ms]
            extra.forEach { r[$0] = $1 }
            return r
        }
        do {
            let ax = AXEnvironment()
            let obs = try await ax.observe(app: app)
            let pid = DesktopClick.pid(of: app)
            let before = DesktopClick.state(obs, pid: pid)
            switch DesktopClick.match(target, in: obs) {
            case .ambiguous(let c):
                return finish(.failed, "Several controls match “\(target)”; not guessing.", ["candidates": c.map { "\($0.role) “\($0.label)”" }])
            case .unique(let el):
                tasks.event(t.id, "observe", "AX match: \(el.role) “\(el.label)”")
                PointerBridge.shared.point(at: el.frame, mode: showOnly ? "guide" : "execute", title: showOnly ? "SHOW ME" : "DOING", text: el.label)
                if showOnly { PointerBridge.shared.hideAfter(6); return finish(.done, "Highlighted \(el.role) “\(el.label)” in \(app).") }
                try? await Task.sleep(for: .milliseconds(350))   // let the user see where it goes
                PointerBridge.shared.click(at: el.frame)
                guard try await DesktopClick.press(el, in: obs) else {
                    PointerBridge.shared.hideAfter(2)
                    return finish(.failed, "Found “\(el.label)” but the press was refused and the point was covered or off-screen.") }
                PointerBridge.shared.hideAfter(2)
                return await verify(before: before, app: app, label: el.label, method: "accessibility", finish: finish)
            case .none:
                tasks.event(t.id, "observe", "no AX match; trying authorized visual grounding")
                guard CGPreflightScreenCaptureAccess() else {
                    return finish(.failed, "“\(target)” isn't exposed to Accessibility and Screen Recording is off, so I can't locate it visually.") }
                guard visionAvailable else { return finish(.failed, "“\(target)” isn't exposed to Accessibility and no Gemini key is set for visual grounding.") }
                let (jpeg, bounds) = try await ScreenVision.captureWindow(app: app)
                let note = "Window capture of \(app) sent to Gemini to locate “\(target.prefix(40))” (not stored)."
                conversations.append(Message(role: .system, text: note), to: conv); lastExternalDisclosure = note
                guard let hit = try await GeminiProvider(secrets: secrets).locate(image: jpeg, target: ProviderBoundary.scrub(target)) else {
                    return finish(.failed, "I looked at \(app) and couldn't find a single control matching “\(target)”.") }
                let frame = DesktopClick.frame(box: hit.box, in: bounds)
                let p = DesktopClick.point(box: hit.box, in: bounds)
                tasks.event(t.id, "grounded", "vision box → (\(Int(p.x)), \(Int(p.y))) “\(hit.label.prefix(40))”")
                PointerBridge.shared.point(at: frame, mode: showOnly ? "guide" : "execute", title: showOnly ? "SHOW ME" : "DOING", text: hit.label)
                if showOnly { PointerBridge.shared.hideAfter(6); return finish(.done, "Highlighted “\(hit.label)” in \(app) (located visually).") }
                try? await Task.sleep(for: .milliseconds(350))
                PointerBridge.shared.click(at: frame)
                let c = await DesktopClick.click(at: p, app: app)
                PointerBridge.shared.hideAfter(2)
                guard c.ok else { return finish(.failed, "Located “\(hit.label)” visually but didn't click: \(c.hit).") }
                tasks.event(t.id, "executed", "clicked \(c.hit)")
                return await verify(before: before, app: app, label: hit.label, method: "visual", finish: finish)
            }
        } catch {
            return finish(.failed, "\(error)")
        }
    }

    private func verify(before: DesktopClick.State, app: String, label: String, method: String,
                        finish: (TaskRecord.State, String, [String: Any]) -> [String: Any]) async -> [String: Any] {
        // Event-driven readiness is unavailable for arbitrary apps; poll briefly for a change.
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(180))
            guard let o = try? await AXEnvironment().observe(app: app) else { continue }
            if let d = before.diff(DesktopClick.state(o, pid: DesktopClick.pid(of: app))) {
                return finish(.done, "Clicked “\(label)” in \(app) (\(method)); confirmed: \(d).", ["verified": true])
            }
        }
        return finish(.unverified, "Clicked “\(label)” in \(app) (\(method)), but no visible state change confirmed it.", ["verified": false])
    }
}
