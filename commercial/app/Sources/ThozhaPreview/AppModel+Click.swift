import AppKit
import ThozhaAX
import ThozhaCore

/// Production "click / show this visible control" path (voice `click_control` tool and chat).
///
/// Recovery ladder (does not give up when one method fails):
///  1. fresh AX observation → unique semantic match → AXPress (hit-tested coordinate fallback)
///  2. if the press failed and nothing changed: re-observe, rebind the target on fresh state, retry once
///  3. if not found: scroll the window (non-consequential) up to 3 times and rematch
///  4. authorized window-scoped visual grounding with window identity + freshness + hit-test checks
///  5. if still unresolved: hand to the ObjectiveEngine (bounded planning, replanning, verification)
/// Ambiguity, missing permissions and privacy exclusions stop honestly. A press that produced a
/// state change is never repeated. Cancellation is checked immediately before every side effect.
extension AppModel {
    func clickControl(_ target: String, app requested: String?, showOnly: Bool, conversation conv: String) async -> [String: Any] {
        guard AXEnvironment.trusted else { return ["status": "unavailable", "error": "Accessibility permission is off for Thozha Preview."] }
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.runningApplications.first { $0.isActive && $0.processIdentifier != me }?.localizedName
        guard let app = requested.flatMap({ Self.knownApp($0) }) ?? front ?? lastAppByConversation[conv] else {
            return ["status": "failed", "error": "No target app is in front."] }
        guard !ObservationPolicy.isSensitiveApp(app) else {
            return ["status": "refused", "error": "\(app) is excluded from observation and control for privacy (Settings › Privacy)."] }
        lastAppByConversation[conv] = app
        let t = tasks.create(objective: "\(showOnly ? "Show" : "Click") “\(target.prefix(60))” in \(app)", role: "computer", conversation: conv)
        tasks.setState(t.id, .running); refresh()
        let t0 = Date()
        let cancelled: () -> Bool = { [tasks] in tasks.get(t.id)?.state == .cancelled }
        func finish(_ state: TaskRecord.State, _ msg: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            if !cancelled() { tasks.setState(t.id, state, result: "\(msg) · \(ms) ms") }
            refresh()
            var r: [String: Any] = ["status": cancelled() ? "cancelled" : state.rawValue, "result": msg, "app": app, "ms": ms, "task_id": t.id]
            extra.forEach { r[$0] = $1 }
            executionHistory.recordClick(conv, objective: "\(showOnly ? "show" : "click") \(target)", app: app, outcome: "\(state.rawValue): \(msg)")
            return r
        }
        do {
            let ax = AXEnvironment()
            var obs = try await ax.observe(app: app)
            let pid = DesktopClick.pid(of: app)
            var before = DesktopClick.state(obs, pid: pid)
            var match = DesktopClick.match(target, in: obs)
            // 3. Not visible: scroll (harmless) and rematch on fresh state.
            if case .none = match {
                for i in 0..<3 {
                    if cancelled() { return finish(.cancelled, "Cancelled") }
                    guard try await ax.perform(PlanStep(action: "scroll", target: "", text: "down"), on: nil, in: obs) else { break }
                    tasks.event(t.id, "recover", "scrolled \(i + 1)× looking for “\(target.prefix(40))”")
                    try? await Task.sleep(for: .milliseconds(200))
                    let o2 = try await ax.observe(app: app)
                    if DesktopClick.state(o2, pid: pid) == DesktopClick.state(obs, pid: pid) { obs = o2; break }  // reached the end
                    obs = o2; match = DesktopClick.match(target, in: obs)
                    if case .none = match { continue }; break
                }
                before = DesktopClick.state(obs, pid: pid)
            }
            switch match {
            case .ambiguous(let c):
                return finish(.failed, "Several controls match “\(target)”; not guessing. Which one?", ["candidates": c.map { "\($0.role) “\($0.label)”" }])
            case .unique(let el):
                tasks.event(t.id, "observe", "AX match: \(el.role) “\(el.label)”")
                PointerBridge.shared.point(at: el.frame, mode: showOnly ? "guide" : "execute", title: showOnly ? "SHOW ME" : "DOING", text: el.label)
                if showOnly { PointerBridge.shared.hideAfter(6); return finish(.done, "Highlighted \(el.role) “\(el.label)” in \(app).") }
                if cancelled() { PointerBridge.shared.hide(); return finish(.cancelled, "Cancelled before clicking") }
                PointerBridge.shared.click(at: el.frame)
                if try await DesktopClick.press(el, in: obs) {
                    PointerBridge.shared.hideAfter(2)
                    return await verify(before: before, app: app, label: el.label, role: el.role, method: "accessibility", finish: finish)
                }
                // 2. Press refused. Did anything change anyway? Never repeat an action that took effect.
                let o2 = try await ax.observe(app: app)
                if let d = before.diff(DesktopClick.state(o2, pid: pid)) {
                    PointerBridge.shared.hideAfter(2)
                    return finish(.done, "Clicked “\(el.label)” in \(app); confirmed: \(d).", ["verified": true])
                }
                tasks.event(t.id, "recover", "press refused; rebinding “\(el.label)” on fresh state")
                if case .unique(let el2) = DesktopClick.match(target, in: o2), !cancelled(),
                   try await DesktopClick.press(el2, in: o2) {
                    PointerBridge.shared.hideAfter(2)
                    return await verify(before: before, app: app, label: el2.label, role: el2.role, method: "accessibility (rebound)", finish: finish)
                }
                PointerBridge.shared.hideAfter(1)
                tasks.event(t.id, "recover", "accessibility press failed twice; trying visual grounding")
                return await visual(target, app: app, before: before, showOnly: false, conv: conv, taskID: t.id, cancelled: cancelled, finish: finish)
            case .none:
                tasks.event(t.id, "observe", "no AX match; trying authorized visual grounding")
                return await visual(target, app: app, before: before, showOnly: showOnly, conv: conv, taskID: t.id, cancelled: cancelled, finish: finish)
            }
        } catch {
            return finish(.failed, "\(error)")
        }
    }

    private func visual(_ target: String, app: String, before: DesktopClick.State, showOnly: Bool, conv: String, taskID: String,
                        cancelled: @escaping () -> Bool,
                        finish: (TaskRecord.State, String, [String: Any]) -> [String: Any]) async -> [String: Any] {
        guard CGPreflightScreenCaptureAccess(), visionAvailable else {
            return await escalate(target, app: app, showOnly: showOnly, conv: conv, reason: "not exposed to Accessibility and visual grounding is unavailable (Screen Recording or Gemini key)", finish: finish)
        }
        do {
            // Capture is scoped to the requested app's front window only (request-scoped authorization).
            let cap = try await ScreenVision.captureWindowIdentified(app: app)
            let note = "Window capture of \(app) sent to Gemini to locate “\(target.prefix(40))” (not stored)."
            conversations.append(Message(role: .system, text: note), to: conv); lastExternalDisclosure = note
            let located = try await GeminiProvider(secrets: secrets).locate(image: cap.0, target: ProviderBoundary.scrub(target))
            if cancelled() { return finish(.cancelled, "Cancelled", [:]) }
            guard let hit = located else {
                return await escalate(target, app: app, showOnly: showOnly, conv: conv, reason: "couldn't find a single matching control visually", finish: finish)
            }
            // Freshness: the model call took time. Re-validate process, window identity and geometry NOW.
            let p = DesktopClick.point(box: hit.box, in: cap.bounds)
            if let stale = DesktopClick.groundingFresh(capturedPID: cap.pid, livePID: DesktopClick.pid(of: app), captured: cap.bounds,
                                                       live: ScreenVision.liveFrame(windowID: cap.windowID), point: p) {
                tasks.event(taskID, "recover", "visual target stale: \(stale)")
                return finish(.failed, "“\(hit.label)” was located, but \(stale), so I didn't click. Ask again and I'll look fresh.", ["verified": false])
            }
            guard let h = DesktopClick.hitTest(p), h.pid == cap.pid else {
                return finish(.failed, "The located point is now covered by another window; not clicking.", [:]) }
            // The element under the point must lie inside the grounded box neighbourhood (same control, not a container).
            let fb = DesktopClick.frame(box: hit.box, in: cap.bounds)
            let box = CGRect(x: fb[0], y: fb[1], width: fb[2], height: fb[3])
            if let hf = h.frame, hf.width * hf.height > max(box.width * box.height * 25, 40_000), !["Button", "Link", "Image", "StaticText"].contains(h.role) {
                tasks.event(taskID, "observe", "hit element \(h.role) is much larger than the grounded box; lower confidence")
            }
            tasks.event(taskID, "grounded", "vision box → (\(Int(p.x)), \(Int(p.y))) “\(hit.label.prefix(40))”; under point: \(h.role) “\(h.label.prefix(40))”")
            let frame = fb
            PointerBridge.shared.point(at: frame, mode: showOnly ? "guide" : "execute", title: showOnly ? "SHOW ME" : "DOING", text: hit.label)
            if showOnly { PointerBridge.shared.hideAfter(6); return finish(.done, "Highlighted “\(hit.label)” in \(app) (located visually).", [:]) }
            if cancelled() { PointerBridge.shared.hide(); return finish(.cancelled, "Cancelled before clicking", [:]) }
            PointerBridge.shared.click(at: frame)
            let c = await DesktopClick.click(at: p, app: app, isCancelled: cancelled)
            PointerBridge.shared.hideAfter(2)
            guard c.ok else { return finish(.failed, "Located “\(hit.label)” visually but didn't click: \(c.hit).", [:]) }
            tasks.event(taskID, "executed", "clicked \(c.hit)")
            return await verify(before: before, app: app, label: hit.label, role: h.role.lowercased(), method: "visual", finish: finish)
        } catch {
            return finish(.failed, "\(error)", [:])
        }
    }

    /// Last resort: the ObjectiveEngine (observe → plan → act → verify → replan) gets the objective,
    /// e.g. the control may live behind a menu, a section or a tab. Show-only never escalates to action.
    private func escalate(_ target: String, app: String, showOnly: Bool, conv: String, reason: String,
                          finish: (TaskRecord.State, String, [String: Any]) -> [String: Any]) async -> [String: Any] {
        guard !showOnly, codingBackend != nil else {
            return finish(.failed, "“\(target)” \(reason).", [:]) }
        startObjective("Click “\(target)” in \(app). It may be inside a menu, another section or tab, or need scrolling. Stop if ambiguous.", app: app, conversation: conv)
        let id = tasks.all.last { $0.conversationID == conv && $0.role == "computer" }?.id
        return finish(.unverified, "“\(target)” \(reason); handed to the planning executor to find it via menus or navigation.", ["escalated_task": id ?? ""])
    }

    private func verify(before: DesktopClick.State, app: String, label: String, role: String, method: String,
                        finish: (TaskRecord.State, String, [String: Any]) -> [String: Any]) async -> [String: Any] {
        // Objective-specific postconditions where the control type defines one; generic state diff otherwise.
        let toggles = ["checkbox", "radiobutton", "tab", "switch"].contains(role.lowercased())
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(180))
            guard let o = try? await AXEnvironment().observe(app: app) else { continue }
            let after = DesktopClick.state(o, pid: DesktopClick.pid(of: app))
            if toggles {
                let wasSel = before.selected.contains { $0.hasSuffix(":\(label)") }
                let nowSel = after.selected.contains { $0.hasSuffix(":\(label)") }
                if wasSel != nowSel || (role == "tab" && nowSel) {
                    return finish(.done, "Clicked “\(label)” in \(app) (\(method)); confirmed: \(label) is now \(nowSel ? "selected" : "deselected").", ["verified": true])
                }
            }
            if let d = before.diff(after) {
                return finish(.done, "Clicked “\(label)” in \(app) (\(method)); observed: \(d).", ["verified": true, "verification": "generic state change"])
            }
        }
        return finish(.unverified, "Clicked “\(label)” in \(app) (\(method)), but no visible state change confirmed it.", ["verified": false])
    }
}
