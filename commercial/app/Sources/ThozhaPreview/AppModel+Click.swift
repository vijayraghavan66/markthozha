import AppKit
import ThozhaAX
import ThozhaCore

/// Production "click / show this visible control" path (voice `click_control` tool and chat).
///
/// One objective, one task, one input owner. Strategy is chosen from the observed failure:
///  • AX press accepted but no target-specific effect → re-observe; if the control is now
///    disabled/gone, report that; if unchanged, try another method (visual press at a freshly
///    hit-tested point) — never repeat a press that already produced an effect.
///  • AX press refused → rebind on fresh state and retry once; else visual.
///  • Not found → scroll (harmless) and rematch; else authorized visual grounding.
///  • Visual target stale (window moved, content changed, point now hits a different control)
///    → re-capture and re-ground once on fresh state; never click stale coordinates.
///  • Still unresolved → the SAME task continues in the ObjectiveEngine (menus/navigation/replan).
/// Focus movement alone is never accepted as proof. Cancellation is checked before every side effect.
extension AppModel {
    func clickControl(_ target: String, app requested: String?, showOnly: Bool, conversation conv: String,
                      userUtterance: String? = nil) async -> [String: Any] {
        guard AXEnvironment.trusted else { return ["status": "unavailable", "error": "Accessibility permission is off for Thozha Preview."] }
        let me = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.runningApplications.first { $0.isActive && $0.processIdentifier != me }?.localizedName
        guard let app = requested.flatMap({ Self.knownApp($0) }) ?? front ?? lastAppByConversation[conv] else {
            return ["status": "failed", "error": "No target app is in front."] }
        if let denial = ObservationPolicy.controlDenial(app) {
            return ["status": "refused", "error": denial] }
        // Central authorization policy (same as the ObjectiveEngine): forbidden apps/controls are
        // refused; consequential labels need explicit approval, revalidated after the wait.
        let policy = AuthorizationPolicy()
        let desc = ActionDescriptor(verb: showOnly ? "observe" : "press", targetLabel: target, app: app, origin: .user)
        var approvedConsequential = false
        switch policy.decide(desc) {
        case .deny(let why): return ["status": "refused", "error": "Refused: \(why)"]
        case .needsApproval(let why):
            guard await askApproval(action: "click", target: target, why: why) else {
                return ["status": "awaiting_approval", "error": "Not clicked: \(why) and it wasn't approved."] }
            approvedConsequential = true
        case .allow: break
        }
        // Sensitive browser page: never observe/control/capture it.
        if BrowserController.supported.contains(app), let tab = try? BrowserController(app: app).current(),
           ObservationPolicy.isSensitive(url: tab.url, title: tab.title) {
            return ["status": "refused", "error": "The front \(app) page looks sensitive (sign-in, banking or an excluded site); I won't control or capture it."]
        }
        let utterance = userUtterance ?? lastUserUtterance(conv)
        let visualAuthorized = VisualAuthorization.authorizes(utterance: utterance, target: target)
        lastAppByConversation[conv] = app
        guard let t = createDurableTask(objective: "\(showOnly ? "Show" : "Click") “\(target.prefix(60))” in \(app)",
                                        role: "computer", conversation: conv) else {
            return ["status": "unavailable", "error": "Task storage is unavailable; the control was not acted on."]
        }
        if !showOnly {
            guard await acquireDesktopInput(for: t, conversation: conv) else {
                let wasCancelled = tasks.get(t.id)?.state == .cancelled
                return ["status": wasCancelled ? "cancelled" : "busy",
                        "error": wasCancelled ? "The click was cancelled while waiting; nothing was clicked." : DesktopInputLock.busyMessage,
                        "task_id": t.id]
            }
        } else if !markTaskRunningDurably(t, conversation: conv) {
            return ["status": "unavailable", "error": "Task state could not be saved; the control was not acted on."]
        }
        refresh()
        let t0 = Date()
        // Cancellation also covers losing desktop ownership; every check heartbeats the lock.
        let cancelled: () -> Bool = { [tasks] in
            tasks.get(t.id)?.state == .cancelled || (!showOnly && !DesktopInputLock.shared.heartbeat(t.id)) }
        // Reference box: `finish` and the helpers share this state without overlapping inout access.
        let run = ClickRun()
        func finish(_ state: TaskRecord.State, _ msg: String, _ extra: [String: Any] = [:]) -> [String: Any] {
            let ms = Int(Date().timeIntervalSince(t0) * 1000)
            // Decide cancellation from the task record BEFORE releasing ownership (a released lock
            // must not make a completed click look cancelled).
            let wasCancelled = state == .cancelled || tasks.get(t.id)?.state == .cancelled
            if !run.handedOff { DesktopInputLock.shared.release(t.id) }
            if !run.handedOff { tasks.setState(t.id, wasCancelled ? .cancelled : state, result: "\(msg) · \(ms) ms") }
            refresh()
            var r: [String: Any] = ["status": wasCancelled ? "cancelled" : (run.handedOff ? "running" : state.rawValue), "result": msg, "app": app,
                                    "ms": ms, "task_id": t.id, "strategies": run.strategies]
            extra.forEach { r[$0] = $1 }
            executionHistory.recordClick(conv, objective: "\(showOnly ? "show" : "click") \(target)", app: app, outcome: "\(state.rawValue): \(msg)")
            ExecutionLearning.shared.record(.init(capability: "click", app: app, strategies: run.strategies, outcome: state.rawValue,
                                                  failure: state == .done ? nil : String(msg.prefix(80)), ms: ms))
            return r
        }
        if !showOnly, BrowserController.supported.contains(app),
           let tab = try? BrowserController(app: app).current(),
           ObservationPolicy.isSensitive(url: tab.url, title: tab.title) {
            return finish(.failed, "Refused: the active \(app) page is now classified as sensitive; nothing was clicked.")
        }
        do {
            let ax = AXEnvironment()
            var obs = try await ax.observe(app: app)
            let pid = DesktopClick.pid(of: app)
            var before = DesktopClick.state(obs, pid: pid)
            var match = DesktopClick.match(target, in: obs)
            // Learned preference: if AX presses in this app recently produced no effect, go visual sooner.
            let preferVisual = ExecutionLearning.shared.prefersVisual(app: app)
            var scrolled = 0
            if case .none = match {
                for i in 0..<3 {
                    if cancelled() { return finish(.cancelled, "Cancelled") }
                    guard try await ax.perform(PlanStep(action: "scroll", target: "", text: "down"), on: nil, in: obs) else { break }
                    run.strategies.append("scroll"); scrolled += 1
                    tasks.event(t.id, "recover", "scrolled \(i + 1)× looking for “\(target.prefix(40))”")
                    try? await Task.sleep(for: .milliseconds(200))
                    let o2 = try await ax.observe(app: app)
                    if DesktopClick.state(o2, pid: pid) == DesktopClick.state(obs, pid: pid) { obs = o2; break }
                    obs = o2; match = DesktopClick.match(target, in: obs)
                    if case .none = match { continue }; break
                }
                // Scrolling didn't reveal it: restore the original position so later strategies
                // (visual grounding, planner) see what the user saw.
                if case .none = match, scrolled > 0 {
                    for _ in 0..<scrolled { _ = try? await ax.perform(PlanStep(action: "scroll", target: "", text: "up"), on: nil, in: obs) }
                    try? await Task.sleep(for: .milliseconds(200))
                    obs = try await ax.observe(app: app)
                    tasks.event(t.id, "recover", "not found after scrolling; restored scroll position")
                }
                before = DesktopClick.state(obs, pid: pid)
            }
            switch match {
            case .ambiguous(let c):
                return finish(.failed, "Several controls match “\(target)”; not guessing. Which one?", ["candidates": c.map { "\($0.role) “\($0.label)”" }])
            case .unique(let el):
                tasks.event(t.id, "observe", "AX match: \(el.role) “\(el.label)”")
                PointerBridge.shared.point(at: el.frame, mode: showOnly ? .show : .execute, text: el.label)
                if showOnly { PointerBridge.shared.hideAfter(6); return finish(.done, "Highlighted \(el.role) “\(el.label)” in \(app).") }
                if cancelled() { PointerBridge.shared.hide(); return finish(.cancelled, "Cancelled before clicking") }
                if approvedConsequential {
                    // Approval waited on the user: rebind on fresh state and require the same control.
                    guard case .unique(let fresh) = DesktopClick.match(target, in: try await ax.observe(app: app)),
                          fresh.label == el.label, fresh.role == el.role else {
                        PointerBridge.shared.hide(); return finish(.unverified, "“\(target)” changed while waiting for approval; nothing was clicked.") }
                }
                // Learned strategy order: where AXPress repeatedly had no effect, a pointer click goes first.
                if ExecutionLearning.shared.clickOrder(app: app).first == "pointer_click", el.frame.count == 4 {
                    let p = CGPoint(x: el.frame[0] + el.frame[2] / 2, y: el.frame[1] + el.frame[3] / 2)
                    if let h = DesktopClick.hitTest(p), h.pid == pid,
                       DesktopClick.hitMatches(target: target, groundedLabel: el.label, hitLabel: h.label, hitRole: h.role), !cancelled() {
                        run.strategies.append("pointer_click_learned")
                        tasks.event(t.id, "strategy", "learned: AXPress is ineffective in \(app); pointer click first")
                        PointerBridge.shared.click(at: el.frame)
                        let c = await DesktopClick.click(at: p, app: app, isCancelled: cancelled)
                        if c.ok, let ev = await effect(before: before, app: app, label: el.label, role: el.role) {
                            PointerBridge.shared.hideAfter(2)
                            return finish(.done, "Clicked “\(el.label)” in \(app) (pointer click, learned strategy); confirmed: \(ev).", ["verified": true, "learned": true])
                        }
                        if c.ok {
                            // The click was dispatched: never follow it with another method blindly.
                            PointerBridge.shared.hideAfter(1)
                            return finish(.unverified, "Clicked “\(el.label)” in \(app), but no result-bearing change confirmed it; not repeating.", ["verified": false])
                        }
                    }
                }
                PointerBridge.shared.click(at: el.frame)
                run.strategies.append("ax_press")
                let accepted = try await DesktopClick.press(el, in: obs)
                if let ev = await effect(before: before, app: app, label: el.label, role: el.role) {
                    PointerBridge.shared.hideAfter(2)
                    ExecutionLearning.shared.noteAXEffective(app: app)
                    return finish(.done, "Clicked “\(el.label)” in \(app) (accessibility); confirmed: \(ev).", ["verified": true])
                }
                // DIAGNOSE: what is the control's state now?
                let o2 = try await ax.observe(app: app)
                let rebound = DesktopClick.match(target, in: o2)
                if case .none = rebound, obs.elements.count != o2.elements.count {
                    // The control vanished and the window changed: the click most likely took effect
                    // (e.g. a dismiss button). Report honestly as unverified, never repeat.
                    PointerBridge.shared.hideAfter(1)
                    return finish(.unverified, "Pressed “\(el.label)”; it disappeared, but I couldn't confirm the intended result.", ["verified": false])
                }
                if let still = o2.elements.first(where: { $0.label == el.label && $0.role == el.role }), !still.enabled {
                    PointerBridge.shared.hideAfter(1)
                    return finish(.failed, "“\(el.label)” is disabled now; something else must happen first.", ["diagnosis": "disabled"])
                }
                tasks.event(t.id, "diagnose", accepted ? "AX press accepted but produced no effect; switching method" : "AX press refused; rebinding on fresh state")
                if !accepted, case .unique(let el2) = rebound, !cancelled() {
                    run.strategies.append("ax_rebind")
                    if try await DesktopClick.press(el2, in: o2), let ev = await effect(before: before, app: app, label: el2.label, role: el2.role) {
                        PointerBridge.shared.hideAfter(2)
                        return finish(.done, "Clicked “\(el2.label)” in \(app) (accessibility, rebound); confirmed: \(ev).", ["verified": true])
                    }
                }
                // Another method: a real pointer click at a freshly hit-tested centre of the AX frame
                // (web views often ignore AXPress but accept a click). The press produced no effect, so
                // this is not a repeat of an action that took effect.
                if case .unique(let el3) = DesktopClick.match(target, in: try await ax.observe(app: app)), el3.frame.count == 4, !cancelled() {
                    let p = CGPoint(x: el3.frame[0] + el3.frame[2] / 2, y: el3.frame[1] + el3.frame[3] / 2)
                    if let h = DesktopClick.hitTest(p), h.pid == pid,
                       DesktopClick.hitMatches(target: target, groundedLabel: el3.label, hitLabel: h.label, hitRole: h.role) {
                        run.strategies.append("pointer_click")
                        let c = await DesktopClick.click(at: p, app: app, isCancelled: cancelled)
                        if c.ok, let ev = await effect(before: before, app: app, label: el3.label, role: el3.role) {
                            PointerBridge.shared.hideAfter(2)
                            ExecutionLearning.shared.noteAXIneffective(app: app)
                            return finish(.done, "Clicked “\(el3.label)” in \(app) (pointer click after AX press had no effect); confirmed: \(ev).", ["verified": true, "recovered": true])
                        }
                    }
                }
                PointerBridge.shared.hideAfter(1)
                return await visual(target, app: app, before: before, showOnly: false, conv: conv, taskID: t.id,
                                    authorized: visualAuthorized, cancelled: cancelled, run: run, finish: finish)
            case .none:
                tasks.event(t.id, "observe", "no AX match\(preferVisual ? " (learned: visual works better here)" : ""); trying authorized visual grounding")
                return await visual(target, app: app, before: before, showOnly: showOnly, conv: conv, taskID: t.id,
                                    authorized: visualAuthorized, cancelled: cancelled, run: run, finish: finish)
            }
        } catch {
            return finish(.failed, "\(error)")
        }
    }

    private func visual(_ target: String, app: String, before: DesktopClick.State, showOnly: Bool, conv: String, taskID: String,
                        authorized: Bool, cancelled: @escaping () -> Bool, run: ClickRun,
                        finish: (TaskRecord.State, String, [String: Any]) -> [String: Any]) async -> [String: Any] {
        guard CGPreflightScreenCaptureAccess() else {
            return escalate(target, app: app, showOnly: showOnly, conv: conv, taskID: taskID, run: run,
                            reason: "not exposed to Accessibility and visual grounding is unavailable (Screen Recording permission)", finish: finish)
        }
        // Screenshot authorization comes from the user's own latest utterance, not the tool call.
        guard authorized else {
            tasks.event(taskID, "refused", "visual grounding not authorized by the user's request")
            return escalate(target, app: app, showOnly: showOnly, conv: conv, taskID: taskID, run: run,
                            reason: "isn't exposed to Accessibility, and your request didn't ask me to look at the screen for it, so I didn't send a screenshot", finish: finish)
        }
        // Authorization: this path is reached only from the user's own click/show request for
        // this app (never from a model-initiated screenshot request); capture is the app's front
        // window only, privacy-excluded apps were refused upstream, and the user is told.
        for attempt in 0..<2 {
            do {
                let ax = AXEnvironment()
                let sigBefore = (try? await ax.observe(app: app)).map(DesktopClick.contentSignature)
                // Check the active browser page before collection; a capture of a sensitive page
                // must never happen even if we later decide not to send its pixels.
                if BrowserController.supported.contains(app) {
                    guard let tab = try? BrowserController(app: app).current(),
                          !ObservationPolicy.isSensitive(url: tab.url, title: tab.title) else {
                        return finish(.failed, "The active page is sensitive or could not be checked; no screenshot was captured.", [:])
                    }
                }
                let cap = try await ScreenVision.captureWindowIdentified(app: app)
                if ObservationPolicy.isSensitiveApp(app) { return finish(.failed, "Privacy exclusion", [:]) }
                // Re-check the browser page right before transmission (it may have navigated).
                if BrowserController.supported.contains(app), let tab = try? BrowserController(app: app).current(),
                   ObservationPolicy.isSensitive(url: tab.url, title: tab.title) {
                    return finish(.failed, "The page became sensitive; screenshot not sent.", [:]) }
                run.strategies.append(attempt == 0 ? "visual" : "visual_regrounded")
                // On-device OCR first for text-labelled controls: no pixels leave the Mac and it
                // works without a key or while the vision provider is rate-limited.
                var located: (box: [Double], label: String)?
                if let line = OCRGrounding.match(target, in: ScreenVision.localOCR(cap.0)) {
                    located = (line.box, line.text)
                    run.strategies.append("ocr_local")
                    tasks.event(taskID, "grounded", "on-device OCR matched “\(line.text.prefix(40))” (not sent)")
                } else if visionAvailable {
                    let note = "Window capture of \(app) sent to Gemini to locate “\(target.prefix(40))” (not stored)."
                    conversations.append(Message(role: .system, text: note), to: conv); lastExternalDisclosure = note
                    located = try await GeminiProvider(secrets: secrets).locate(image: cap.0, target: ProviderBoundary.scrub(target))
                }
                if cancelled() { return finish(.cancelled, "Cancelled", [:]) }
                guard let hit = located else {
                    return escalate(target, app: app, showOnly: showOnly, conv: conv, taskID: taskID, run: run,
                                    reason: "couldn't find a single matching control visually", finish: finish)
                }
                // Freshness after the model call: process, window identity, geometry, and CONTENT.
                let p = DesktopClick.point(box: hit.box, in: cap.bounds)
                var stale = DesktopClick.groundingFresh(capturedPID: cap.pid, livePID: DesktopClick.pid(of: app), captured: cap.bounds,
                                                        live: ScreenVision.liveFrame(windowID: cap.windowID), point: p)
                if stale == nil, let a = sigBefore, let now = try? await ax.observe(app: app), DesktopClick.contentSignature(now) != a {
                    stale = "the window content changed since the screenshot"
                }
                let h = DesktopClick.hitTest(p)
                var identityByPixels = false
                if stale == nil {
                    if h == nil || h!.pid != cap.pid { stale = "the located point is now covered by another window" }
                    else if !DesktopClick.hitMatches(target: target, groundedLabel: hit.label, hitLabel: h!.label, hitRole: h!.role)
                              && !(h!.label.isEmpty && DesktopClick.geometryMatches(hitFrame: h!.frame, hitRole: h!.role,
                                                                                    grounded: DesktopClick.frameRect(box: hit.box, in: cap.bounds))) {
                        let gf = DesktopClick.frameRect(box: hit.box, in: cap.bounds)
                        // Unlabeled target with no accessible element of its own (canvas, custom view):
                        // identity = the grounded pixels are unchanged in a fresh capture of the SAME
                        // window at the SAME geometry, and the point is still inside that window.
                        if h!.label.isEmpty,
                           (!BrowserController.supported.contains(app) || (try? BrowserController(app: app).current()).map { !ObservationPolicy.isSensitive(url: $0.url, title: $0.title) } == true),
                           let fresh = try? await ScreenVision.captureWindowIdentified(app: app),
                           fresh.windowID == cap.windowID, fresh.bounds == cap.bounds,
                           let diff = ScreenVision.regionDifference(cap.0, fresh.0, box: hit.box) {
                            tasks.event(taskID, "identity", "unlabeled target: pixel identity diff \(String(format: "%.3f", diff)) in a fresh capture (local only, not sent)")
                            if diff < 0.04 { identityByPixels = true }
                        }
                        if !identityByPixels {
                        stale = "the control under the point (“\(h!.label.prefix(30))”) doesn't match “\(hit.label.prefix(30))”"
                        tasks.event(taskID, "identity", "hit \(h!.role) frame \(h!.frame.map { "\(Int($0.width))×\(Int($0.height))" } ?? "nil") vs grounded \(Int(gf.width))×\(Int(gf.height))")
                        }
                    }
                }
                if let stale {
                    tasks.event(taskID, "diagnose", "visual target stale: \(stale)")
                    if attempt == 0 { tasks.event(taskID, "recover", "re-capturing and re-grounding on fresh state"); continue }
                    return finish(.failed, "“\(hit.label)” was located, but \(stale), so I didn't click.", ["verified": false])
                }
                let fb = DesktopClick.frame(box: hit.box, in: cap.bounds)
                tasks.event(taskID, "grounded", "vision → (\(Int(p.x)), \(Int(p.y))) “\(hit.label.prefix(40))”; under point: \(h!.role) “\(h!.label.prefix(40))”")
                PointerBridge.shared.point(at: fb, mode: showOnly ? .show : .execute, text: hit.label)
                if showOnly { PointerBridge.shared.hideAfter(6); return finish(.done, "Highlighted “\(hit.label)” in \(app) (located visually).", [:]) }
                if cancelled() { PointerBridge.shared.hide(); return finish(.cancelled, "Cancelled before clicking", [:]) }
                PointerBridge.shared.click(at: fb)
                let c = await DesktopClick.click(at: p, app: app, isCancelled: cancelled)
                PointerBridge.shared.hideAfter(2)
                guard c.ok else { return finish(.failed, "Located “\(hit.label)” visually but didn't click: \(c.hit).", [:]) }
                tasks.event(taskID, "executed", "clicked \(c.hit)")
                if let ev = await effect(before: before, app: app, label: hit.label, role: h!.role.lowercased()) {
                    return finish(.done, "Clicked “\(hit.label)” in \(app) (visual); confirmed: \(ev).", ["verified": true])
                }
                // A click happened; do not click again blindly.
                return finish(.unverified, "Clicked “\(hit.label)” in \(app) (visual), but no result-bearing change confirmed it.", ["verified": false])
            } catch {
                return finish(.failed, "\(error)", [:])
            }
        }
        return finish(.failed, "Visual grounding stayed stale.", [:])
    }

    /// Reuses the established single-control visual path for a missing AX target in
    /// a multi-step objective. Capture remains window-scoped, user-authorized and
    /// fail-closed; an accepted click without a fresh postcondition is never replayed.
    func visualRecoveryForObjectiveStep(_ step: PlanStep, observation: Observation, objective: String,
                                       taskID: String) async -> VisualRecoveryResult? {
        let cancelled: @Sendable () -> Bool = { [tasks] in
            tasks.get(taskID)?.state == .cancelled || !DesktopInputLock.shared.heartbeat(taskID)
        }
        guard ["press", "click"].contains(step.action), CGPreflightScreenCaptureAccess(),
              !ObservationPolicy.isSensitiveApp(observation.app), ObservationPolicy.controlDenial(observation.app) == nil,
              VisualAuthorization.authorizes(utterance: objective, target: step.target), !cancelled() else { return nil }
        if BrowserController.supported.contains(observation.app) {
            guard let tab = try? BrowserController(app: observation.app).current(),
                  !ObservationPolicy.isSensitive(url: tab.url, title: tab.title) else { return nil }
        }
        let conversation = tasks.get(taskID)?.conversationID ?? currentID
        let before = DesktopClick.state(observation, pid: DesktopClick.pid(of: observation.app))
        let run = ClickRun()
        let result = await visual(step.target, app: observation.app, before: before, showOnly: false,
                                  conv: conversation, taskID: taskID, authorized: true,
                                  cancelled: cancelled, run: run) { state, message, extra in
            var payload = extra
            payload["status"] = state.rawValue
            payload["message"] = message
            return payload
        }
        let status = result["status"] as? String
        guard status == TaskRecord.State.done.rawValue || status == TaskRecord.State.unverified.rawValue else { return nil }
        let fresh = try? await AXEnvironment().observe(app: observation.app)
        return VisualRecoveryResult(actionDispatched: true, observation: fresh,
                                    note: (result["message"] as? String) ?? "Visual fallback action was dispatched",
                                    durationMs: result["ms"] as? Int ?? 0)
    }

    /// The SAME task continues in the ObjectiveEngine (observe → plan → act → verify → replan),
    /// e.g. the control may live behind a menu, a section or a tab. Show-only never escalates.
    private func escalate(_ target: String, app: String, showOnly: Bool, conv: String, taskID: String, run: ClickRun, reason: String,
                          finish: (TaskRecord.State, String, [String: Any]) -> [String: Any]) -> [String: Any] {
        guard !showOnly, codingBackend != nil else { return finish(.failed, "“\(target)” \(reason).", [:]) }
        tasks.event(taskID, "replan", "direct methods exhausted (\(reason)); continuing with planning executor")
        DesktopInputLock.shared.release(taskID)   // transferred to the engine run on the same task
        run.handedOff = true
        startObjective("Click “\(target)” in \(app). It may be inside a menu, another section or tab, or need scrolling. Stop if ambiguous.",
                       app: app, conversation: conv, continuing: taskID)
        return finish(.running, "Working on “\(target)” in \(app). Tell the user briefly you are working on it and wait for the final verified result announcement before reporting success or failure.", ["task_id": taskID])
    }

    /// Target-specific postcondition. Returns evidence, or nil when nothing result-bearing changed.
    /// Focus movement alone is NOT accepted.
    private func effect(before: DesktopClick.State, app: String, label: String, role: String) async -> String? {
        let toggles = ["checkbox", "radiobutton", "tab", "switch"].contains(role.lowercased())
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(180))
            guard let o = try? await AXEnvironment().observe(app: app) else { continue }
            let after = DesktopClick.state(o, pid: DesktopClick.pid(of: app))
            if toggles {
                let wasSel = before.selected.contains { $0.hasSuffix(":\(label)") }
                let nowSel = after.selected.contains { $0.hasSuffix(":\(label)") }
                if wasSel != nowSel || (role == "tab" && nowSel && !wasSel) { return "\(label) is now \(nowSel ? "selected" : "deselected")" }
                continue   // a toggle must change its own selection
            }
            if let d = DesktopClick.effect(before, after) { return d }
        }
        return nil
    }
}

extension AppModel {
    /// Explicit, per-action user approval (same dialog contract as the ObjectiveEngine).
    func askApproval(action: String, target: String, why: String) async -> Bool {
        let a = NSAlert(); a.messageText = "Allow Thozha to \(action) “\(target.prefix(60))”?"
        a.alertStyle = .warning
        a.informativeText = why; a.addButton(withTitle: "Allow once"); a.addButton(withTitle: "Deny")
        // Safe default: Return denies. Allowing needs a deliberate click.
        a.buttons[0].keyEquivalent = ""; a.buttons[1].keyEquivalent = "\r"
        NSApp.activate(ignoringOtherApps: true)
        return a.runModal() == .alertFirstButtonReturn
    }
}

/// Mutable per-click state shared by the strategy helpers and `finish`.
final class ClickRun { var strategies: [String] = []; var handedOff = false }
