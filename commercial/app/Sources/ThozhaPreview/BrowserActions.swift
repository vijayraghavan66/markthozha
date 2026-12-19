import Foundation
import AppKit
import WebKit
import ThozhaCore

/// Resolves a continuation exactly once.
private final class Once: @unchecked Sendable {
    private let l = NSLock(); private var done = false
    func take() -> Bool { l.lock(); defer { l.unlock() }; if done { return false }; done = true; return true }
}

// MARK: Tab-level execution methods. Structured DOM first, native WebKit events second, authorized coordinates last.
extension BrowserTab {
    /// Calls the page-side interaction runtime in the isolated world. A page blocked by a modal JS dialog never answers,
    /// so the call is bounded and reports "pending" instead of hanging the assistant.
    func domCall(_ payload: [String: Any], timeout: Double = 4) async -> [String: Any] {
        guard let data = try? JSONSerialization.data(withJSONObject: payload), let js = String(data: data, encoding: .utf8) else { return ["r": "error"] }
        let once = Once()
        return await withCheckedContinuation { (c: CheckedContinuation<[String: Any], Never>) in
            let finish: ([String: Any]) -> Void = { r in if once.take() { c.resume(returning: r) } }
            webView.evaluateJavaScript("window.__thozhaDo ? window.__thozhaDo(\(js)) : null", in: nil, in: BrowserObserverScript.world) { res in
                if case .success(let v) = res, let s = v as? String, let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] { finish(o) }
                else { finish(["r": "unavailable"]) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { finish(["r": "pending"]) }
        }
    }

    // MARK: Native events delivered to this tab's own web view (in-process; not OS-level input injection)
    private func windowPoint(_ x: Double, _ y: Double) -> NSPoint? {
        guard webView.window != nil else { return nil }
        let z = Double(webView.pageZoom)
        return webView.convert(NSPoint(x: x * z, y: y * z), to: nil)
    }
    private func mouse(_ t: NSEvent.EventType, _ p: NSPoint, clicks: Int) -> NSEvent? {
        guard let w = webView.window else { return nil }
        return NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                                  context: nil, eventNumber: 0, clickCount: clicks, pressure: t == .leftMouseUp || t == .mouseMoved ? 0 : 1)
    }
    /// kind: click | double_click | hover. Returns nil on success.
    func nativeMouse(_ kind: String, x: Double, y: Double) -> String? {
        guard let p = windowPoint(x, y) else { return "the tab is not on screen" }
        if kind == "hover" {
            guard let m = mouse(.mouseMoved, p, clicks: 0) else { return "no event" }
            webView.mouseMoved(with: m); return nil
        }
        webView.window?.makeFirstResponder(webView)
        for n in 1...(kind == "double_click" ? 2 : 1) {
            guard let d = mouse(.leftMouseDown, p, clicks: n), let u = mouse(.leftMouseUp, p, clicks: n) else { return "no event" }
            webView.mouseDown(with: d); webView.mouseUp(with: u)
        }
        return nil
    }

    static let keyCodes: [String: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17,
        "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33,
        "i": 34, "p": 35, "l": 37, "j": 38, "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
        "Enter": 36, "Tab": 48, " ": 49, "Backspace": 51, "Escape": 53, "Delete": 117, "Home": 115, "End": 119, "PageUp": 116, "PageDown": 121,
        "ArrowLeft": 123, "ArrowRight": 124, "ArrowDown": 125, "ArrowUp": 126,
    ]
    /// Blocked chords act on the app or the clipboard rather than the page.
    static func chordBlocked(_ c: BrowserInteraction.Chord) -> String? {
        guard c.mods.contains("meta") || c.mods.contains("ctrl") else { return nil }
        let k = c.key.lowercased()
        if c.mods.contains("meta"), ["q", "w", "h", "m", "n", "t", "tab", ",", "`"].contains(k) { return "That shortcut controls the app or window, not the page." }
        if c.mods.contains("meta"), k == "v" { return "Pasting is not done by the assistant, to keep clipboard contents private." }
        return nil
    }
    func nativeKey(_ c: BrowserInteraction.Chord) -> String? {
        guard let w = webView.window, let code = Self.keyCodes[c.key] ?? Self.keyCodes[c.key.lowercased()] else { return "no native key mapping" }
        var flags: NSEvent.ModifierFlags = []
        if c.mods.contains("meta") { flags.insert(.command) }; if c.mods.contains("ctrl") { flags.insert(.control) }
        if c.mods.contains("alt") { flags.insert(.option) }; if c.mods.contains("shift") { flags.insert(.shift) }
        let chars: String = { switch c.key { case "Enter": return "\r"; case "Tab": return "\t"; case "Escape": return "\u{1b}"; case "Backspace": return "\u{7f}"; default: return c.key.count == 1 ? c.key : "" } }()
        w.makeFirstResponder(webView)
        func ev(_ t: NSEvent.EventType) -> NSEvent? {
            NSEvent.keyEvent(with: t, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                             context: nil, characters: chars, charactersIgnoringModifiers: chars.lowercased(), isARepeat: false, keyCode: code)
        }
        guard let d = ev(.keyDown), let u = ev(.keyUp) else { return "no event" }
        if flags.contains(.command) { if !webView.performKeyEquivalent(with: d) { webView.keyDown(with: d) } } else { webView.keyDown(with: d) }
        webView.keyUp(with: u)
        return nil
    }

    // MARK: Native file chooser: the assistant clicks the control; the chooser is answered with the authorized files.
    func nativeUpload(_ urls: [URL], x: Double, y: Double) async -> String? {
        pendingUploadURLs = urls; uploadConsumed = false
        defer { pendingUploadURLs = nil }
        if let e = nativeMouse("click", x: x, y: y) { return e }
        for _ in 0..<12 { try? await Task.sleep(for: .milliseconds(100)); if uploadConsumed { return nil } }
        return "the page did not open a file chooser"
    }
}

// MARK: Assistant-level orchestration, shared by Gemini Live (`browser_control`) and the Supervisor's browser agent.
extension AppModel {
    @MainActor
    func browserInteract(_ o: [String: Any], store: BrowserStore) async -> [String: Any] {
        func fail(_ s: String) -> [String: Any] { ["status": "error", "error": s] }
        guard let t = store.current, t.url != nil else { return fail("No page is open.") }
        guard store.aiAllowed(t) else { return ["status": "not_permitted", "note": store.policy.denialReason(host: t.host, isPrivate: t.isPrivate)] }
        let spec: BrowserInteraction.Spec
        switch BrowserInteraction.parse(o) { case .success(let s): spec = s; case .failure(let e): return fail(e.message) }
        let ctx = BrowserContextStore.shared
        let kind = spec.kind
        let hasXY = spec.x != nil && spec.y != nil

        // Dialogs are answered natively, never through the page.
        if kind == .dialog {
            guard let d = t.pendingDialog else { return ["status": spec.op == "status" ? "ok" : "no_effect", "dialog": "none"] }
            let info: [String: Any] = ["type": d.kind, "message_untrusted": Redactor.redact(String(d.message.prefix(300)))]
            if spec.op == "status" { return UntrustedContent.toolWrap(["status": "ok", "dialog": info]) }
            if spec.op == "accept", BrowserInteraction.dialogNeedsApproval(d.message) {
                guard await askApproval(action: "accept dialog", target: String(d.message.prefix(60)), why: "This page dialog sounds consequential.") else { return ["status": "declined", "note": "The user declined."] }
            }
            d.resolve(accept: spec.op == "accept", text: spec.value)
            ctx.recordInteraction(tab: t.contextID, spec.op == "accept" ? "Accepted a page dialog" : "Dismissed a page dialog")
            return ["status": "ok", "method": "native", "dialog": info]
        }

        // Human takeover: never act while the user is operating this tab. Waits briefly, then yields.
        if let why = await BrowserTab.yieldToUser(tab: t.contextID) { return ["status": "paused_for_user", "note": why] }

        // Page-level preflight on the target.
        var label = "", href = "", action = "", submit = false
        if kind.needsElement, !(spec.element == nil && spec.index == nil) {
            if let e = spec.element {
                guard await ContextPipeline.shared.consistent(within: .milliseconds(1500)) else {
                    return ["status": "stale_target", "reason": "context_busy", "error": "The page is changing too fast to verify the target. Re-read the page and retry."]
                }
                let chk = ctx.checkTarget(tab: t.contextID, element: e)
                guard chk.ok else { return ["status": "stale_target", "reason": chk.reason, "error": chk.note] }
            }
            var p: [String: Any] = ["k": "info", "f": kind.rawValue]
            if let e = spec.element { p["id"] = e } else if let i = spec.index { p["idx"] = i }
            let r = await t.domCall(p)
            switch r["r"] as? String ?? "" {
            case "ok": label = r["lab"] as? String ?? ""; href = r["href"] as? String ?? ""; action = r["act"] as? String ?? ""; submit = r["sub"] as? Bool ?? false
            case "sensitive": return ["status": "refused", "note": "Password, card, one-time-code and similar sensitive fields are never operated by the assistant."]
            case "disabled": return ["status": "refused", "note": "That control is disabled."]
            case "hidden", "occluded":
                var d: [String: Any] = ["status": "stale_target", "reason": r["r"] as? String ?? "", "error": "That element is not currently reachable (hidden or covered). Re-read the page context, or scroll/close the overlay first."]
                if let by = r["by"] as? String, !by.isEmpty {
                    d["covered_by_untrusted"] = BrowserContextStore.clean(by, limit: 60)
                    d["recovery"] = "Close or dismiss that overlay (its close/accept button in context, or kind=key key=Escape), then re-read context and retry."
                }
                return d
            case "pending": break
            default: return ["status": "stale_target", "error": "That element no longer exists. Re-read the page context."]
            }
        } else if kind.needsElement, hasXY {
            let r = await t.domCall(["k": "probe", "x": spec.x!, "y": spec.y!])
            guard r["r"] as? String == "ok" else { return ["status": "refused", "note": r["r"] as? String == "sensitive" ? "That is a sensitive field." : "Nothing actionable at those coordinates."] }
            label = r["lab"] as? String ?? ""; href = r["href"] as? String ?? ""; submit = r["sub"] as? Bool ?? false
        }

        // Keyboard: protect sensitive focus and consequential Enter-in-form.
        if kind == .key || kind == .shortcut, let c = spec.chord {
            if let why = BrowserTab.chordBlocked(c) { return ["status": "refused", "note": why] }
            let f = await t.domCall(["k": "focusinfo"])
            if f["sens"] as? Bool == true { return ["status": "refused", "note": "Keyboard input into sensitive fields is never done by the assistant."] }
            if c.key == "Enter", f["form"] as? Bool == true { label = f["lab"] as? String ?? ""; action = f["act"] as? String ?? ""; submit = true }
        }

        // Consequential: purchases, payments, sends, deletions always ask.
        let consequential = [.click, .doubleClick, .rightClick, .submit, .key, .shortcut].contains(kind)
            && (BrowserInteraction.isConsequential(label: label, href: href, action: action) || (submit && kind != .key) || (submit && kind == .key && BrowserInteraction.isConsequential(label: label, action: action)))
        if consequential {
            guard await askApproval(action: kind.rawValue.replacingOccurrences(of: "_", with: " "), target: label.isEmpty ? href : label, why: "This may be a consequential action on \(t.host).") else {
                return ["status": "declined", "note": "The user declined."]
            }
        }

        // Uploads: user-authorized files only, always approved by name.
        var uploads: [BrowserInteraction.UploadFile] = []
        if kind == .upload {
            switch BrowserInteraction.authorizeUploads(spec.paths) { case .success(let u): uploads = u; case .failure(let e): return ["status": "refused", "note": e.message] }
            guard !t.isPrivate, let u = t.url, !BrowserPrivacyPolicy.isSensitive(url: u.absoluteString, title: t.title) else { return ["status": "refused", "note": "Files are never uploaded to private or sensitive pages."] }
            guard await askApproval(action: "upload \(uploads.map(\.name).joined(separator: ", ").prefix(50))", target: t.host, why: "These files will be sent to \(t.host) through the page's upload field.") else {
                return ["status": "declined", "note": "The user declined the upload."]
            }
            guard t.url?.host == u.host else { return ["status": "refused", "note": "The page changed while waiting."] }
        }

        t.navGeneration += 1; let gen = t.navGeneration
        let token = ctx.beginAction(tab: t.contextID)
        var base: [String: Any] = ["k": kind.rawValue]
        if let e = spec.element { base["id"] = e } else if let i = spec.index { base["idx"] = i }
        if let tg = spec.target { base["tid"] = tg }
        switch kind {
        case .selectOption, .fill, .richText: base["v"] = spec.value ?? ""; if let op = spec.op { base["op"] = op.lowercased() }
        case .setChecked: base["b"] = spec.checked ?? true
        case .slider: base["n"] = spec.number ?? 0
        case .key, .shortcut:
            base["k"] = "key"
            if let c = spec.chord { base["key"] = c.key; for m in c.mods { base[m] = true } }
        case .upload:
            base["files"] = uploads.compactMap { f -> [String: Any]? in
                guard let d = try? Data(contentsOf: f.url) else { return nil }
                return ["n": f.name, "t": f.mime, "b": d.base64EncodedString()]
            }
        default: break
        }
        if kind == .richText { base["k"] = "rich_text" }

        // Coordinates for native/visual methods come from the page (re-measured at action time) or from an authorized look.
        func coords() async -> (Double, Double)? {
            if let x = spec.x, let y = spec.y { return (x, y) }
            var p: [String: Any] = ["k": "rect"]; if let e = spec.element { p["id"] = e } else if let i = spec.index { p["idx"] = i } else { return nil }
            let r = await t.domCall(p)
            guard r["r"] as? String == "ok", let x = r["x"] as? Double, let y = r["y"] as? Double else { return nil }
            return (x, y)
        }
        func step(_ r: [String: Any]) -> BrowserInteraction.Step {
            switch r["r"] as? String ?? "" {
            case "ok": return .done(readback: r["rb"] as? Bool)
            case "pending": return .done(readback: nil)
            case "sensitive": return .blocked("Sensitive fields are never operated by the assistant.")
            case "disabled": return .blocked("That control is disabled.")
            case "hidden", "occluded", "missing": return .blocked("That element is no longer reachable. Re-read the page context.")
            case "no_option": return .blocked("No such option. Available: \((r["opts"] as? [String] ?? []).joined(separator: ", "))")
            case "unsupported": return .failed(r["m"] as? String ?? "unsupported here")
            default: return .failed(r["m"] as? String ?? "the page could not run it")
            }
        }
        func mediaStatus() async -> [String: Any] {
            var p: [String: Any] = ["k": "media", "op": "status"]; if let e = spec.element { p["id"] = e }
            return (await t.domCall(p))["st"] as? [String: Any] ?? [:]
        }
        var mediaBefore: [String: Any] = [:]
        if kind == .media { mediaBefore = await mediaStatus() }
        func mediaOK(_ st: [String: Any]) -> Bool {
            guard let op = spec.op else { return false }
            let n = spec.number ?? 0, paused = st["paused"] as? Bool ?? true, tm = st["t"] as? Double ?? 0, dur = st["d"] as? Double ?? 0
            switch op {
            case "play": return !paused
            case "pause": return paused
            case "toggle": return paused != (mediaBefore["paused"] as? Bool ?? paused)
            case "seek": return abs(tm - (dur > 0 ? min(n, dur) : n)) < 2
            case "seek_by": let b = mediaBefore["t"] as? Double ?? 0; return abs(tm - b) > 0.4 || (n < 0 && tm < 0.5) || (dur > 0 && n > 0 && tm >= dur - 0.5)
            case "volume": return abs((st["vol"] as? Double ?? -1) - n) < 0.03
            case "mute": return st["muted"] as? Bool == true
            case "unmute": return st["muted"] as? Bool == false
            case "rate": return abs((st["rate"] as? Double ?? 0) - n) < 0.01
            case "loop": return st["loop"] as? Bool != mediaBefore["loop"] as? Bool
            case "fullscreen": return st["fs"] as? Bool == true
            case "exit_fullscreen": return st["fs"] as? Bool == false
            default: return true
            }
        }

        // Cursor: glide to the real, measured target. Purely visual; execution does not wait for it.
        let agentName = (o["agent"] as? String).map { String($0.prefix(24)) } ?? "assistant"
        if kind.needsElement, kind != .key, kind != .shortcut, let (cx, cy) = await coords() {
            AgentCursorModel.shared.target(agent: agentName, tab: t.contextID, x: cx, y: cy)
        }

        BrowserTab.agentDispatchAt = Date()
        defer { BrowserTab.agentDispatchAt = Date() }
        let ladder = BrowserInteraction.ladder(kind, hasCoordinates: hasXY || kind == .click || kind == .doubleClick || kind == .hover)
        let outcome = await BrowserInteraction.run(kind: kind, strategies: ladder, consequential: consequential,
            execute: { strat in
                if t.navGeneration != gen { return .blocked("Cancelled.") }
                switch strat {
                case .dom:
                    if hasXY, spec.element == nil, spec.index == nil { return .failed("coordinates only") }
                    if kind == .media { return await { () -> BrowserInteraction.Step in
                        var p = base; p["k"] = "media"; p["op"] = spec.op ?? "status"; p["n"] = spec.number ?? 0
                        let r = await t.domCall(p); guard r["r"] as? String == "ok" else { return step(r) }
                        try? await Task.sleep(for: .milliseconds(450))
                        return .done(readback: mediaOK(await mediaStatus()))
                    }() }
                    return step(await t.domCall(base))
                case .native:
                    switch kind {
                    case .click, .doubleClick, .hover, .setChecked:
                        guard let (x, y) = await coords() else { return .failed("no position") }
                        if kind == .setChecked {
                            if (await t.domCall(["k": "check", "w": "checked", "id": spec.element ?? "", "b": spec.checked ?? true]))["b"] as? Bool == true { return .done(readback: true) }
                            if let e = t.nativeMouse("click", x: x, y: y) { return .failed(e) }
                            try? await Task.sleep(for: .milliseconds(250))
                            return .done(readback: (await t.domCall(["k": "check", "w": "checked", "id": spec.element ?? "", "b": spec.checked ?? true]))["b"] as? Bool)
                        }
                        if let e = t.nativeMouse(kind.rawValue, x: x, y: y) { return .failed(e) }
                        return .done(readback: nil)
                    case .key, .shortcut:
                        guard let c = spec.chord else { return .failed("no key") }
                        if let e = t.nativeKey(c) { return .failed(e) }
                        return .done(readback: nil)
                    case .media:
                        let fs = spec.op == "fullscreen" || spec.op == "exit_fullscreen"
                        guard fs, let c = BrowserInteraction.parseChord(spec.op == "fullscreen" ? "f" : "Escape") else { return .failed("no native method") }
                        if let e = t.nativeKey(c) { return .failed(e) }
                        try? await Task.sleep(for: .milliseconds(600))
                        return .done(readback: mediaOK(await mediaStatus()))
                    case .upload:
                        guard let (x, y) = await coords() else { return .failed("no position") }
                        if let e = await t.nativeUpload(uploads.map(\.url), x: x, y: y) { return .failed(e) }
                        return .done(readback: nil)
                    default: return .failed("no native method")
                    }
                case .visual:
                    guard let x = spec.x, let y = spec.y else { return .failed("no coordinates from an authorized look") }
                    if let e = t.nativeMouse(kind == .rightClick ? "click" : kind.rawValue, x: x, y: y) { return .failed(e) }
                    return .done(readback: nil)
                }
            },
            verify: { _ in
                guard let token else { return false }
                if kind == .upload { return (await t.domCall(["k": "check", "w": "files", "id": spec.element ?? "", "n": uploads.count]))["b"] as? Bool == true || t.uploadConsumed }
                return await ctx.awaitVerdict(token, timeout: 1.2).status == "verified"
            })
        if t.navGeneration != gen { return BrowserInteraction.report(outcome, afterCancellation: true) }

        if outcome.status == "verified" || outcome.status == "unverified" {
            AgentCursorModel.shared.executed(agent: agentName, AgentCursorModel.pulse(forKind: kind.rawValue))
            ctx.recordInteraction(tab: t.contextID, "\(kind.rawValue.replacingOccurrences(of: "_", with: " ")) \(label.isEmpty ? "" : label)".trimmingCharacters(in: .whitespaces), element: spec.element)
        }
        var r = outcome.dictionary
        r["url"] = t.url?.absoluteString ?? ""; r["title"] = t.title
        if t.pendingDialog != nil { r["dialog_open"] = true; r["note"] = "A page dialog is open; answer it with kind=dialog op=accept or dismiss." }
        if outcome.status == "blocked", outcome.note.isEmpty == false { r["status"] = "blocked" }
        if outcome.status != "verified", !ctx.visualFallbackReasons(tab: t.contextID).isEmpty {
            r["visual_fallback"] = "If this is a canvas or image-only control, browser_control action=look can inspect it (user approval) and returns coordinates you can pass as x,y."
        }
        return r
    }
}

extension BrowserTab {
    /// When the assistant last dispatched input. The native method produces trusted events, so gestures within
    /// this window are the assistant's own, not the user's.
    static var agentDispatchAt = Date.distantPast
    nonisolated static func agentVerdict(changed: Bool) -> [String: Any] {
        changed ? ["status": "verified", "evidence": "page changed after the action"]
                : ["status": "unverified", "note": "No change was observed. Re-inspect the page before repeating; never repeat a submit."]
    }
    nonisolated static func userHasControl(lastUser: Date?, userTab: String?, tab: String, agentAt: Date, now: Date) -> Bool {
        BrowserInteraction.userHasControl(lastUser: lastUser, userTab: userTab, tab: tab, agentAt: agentAt, now: now)
    }
    /// Waits up to ~3 s for the user to stop; returns a reason when they keep control.
    static func yieldToUser(tab: String) async -> String? {
        for _ in 0..<12 {
            let a = BrowserContextStore.shared.recentUserActions(limit: 1).last
            if !userHasControl(lastUser: a?.at, userTab: a?.tab, tab: tab, agentAt: agentDispatchAt, now: Date()) { return nil }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return "The user is operating this tab right now; the assistant paused instead of competing for control. Re-read context when they stop."
    }

    /// Agent tabs are not user-visible, so approvals for consequential targets are asked by the caller; sensitive fields stay refused here.
    /// Runs the DOM method (agent tabs are never observed, so the readback comes from the page, not the context store).
    func agentInteract(_ o: [String: Any]) async -> [String: Any] {
        switch BrowserInteraction.parse(o) {
        case .failure(let e): return ["status": "error", "error": e.message]
        case .success(let spec):
            var p: [String: Any] = ["k": spec.kind == .key || spec.kind == .shortcut ? "key" : spec.kind.rawValue]
            if let i = spec.index { p["idx"] = i } else if let e = spec.element { p["id"] = e }
            if let tg = spec.target { p["tid"] = tg }
            switch spec.kind {
            case .upload: return ["status": "refused", "note": "Background agents never upload files."]
            case .selectOption, .fill, .richText: p["v"] = spec.value ?? ""; if let op = spec.op { p["op"] = op.lowercased() }
            case .slider: p["n"] = spec.number ?? 0
            case .setChecked: p["b"] = spec.checked ?? true
            case .key, .shortcut:
                guard let c = spec.chord else { return ["status": "error", "error": "no key"] }
                if let why = BrowserTab.chordBlocked(c) { return ["status": "refused", "note": why] }
                p["key"] = c.key; for m in c.mods { p[m] = true }
            case .media: p["op"] = spec.op ?? "status"; p["n"] = spec.number ?? 0
            default: break
            }
            // Cursor for background agents: glide to the measured target, pulse only if the page reports the action ran.
            let agent = (o["agent"] as? String).map { String($0.prefix(24)) } ?? "agent"
            if spec.kind.needsElement, spec.kind != .key, spec.kind != .shortcut {
                var rp: [String: Any] = ["k": "rect"]; if let i = spec.index { rp["idx"] = i } else if let e = spec.element { rp["id"] = e }
                let rr = await domCall(rp)
                if rr["r"] as? String == "ok", let x = rr["x"] as? Double, let y = rr["y"] as? Double { AgentCursorModel.shared.target(agent: agent, tab: contextID, x: x, y: y) }
            }
            // Agent tabs are not observed, so verification uses a content-free before/after page signature
            // when the page itself can't read the result back. Dispatch alone is never reported as verified.
            let before = (await domCall(["k": "sig"]))["s"] as? String
            let r = await domCall(p)
            switch r["r"] as? String ?? "" {
            case "ok":
                AgentCursorModel.shared.executed(agent: agent, AgentCursorModel.pulse(forKind: spec.kind.rawValue))
                if let rb = r["rb"] as? Bool { return ["status": rb ? "verified" : "unverified", "evidence": "page readback"] }
                try? await Task.sleep(for: .milliseconds(400))
                let after = (await domCall(["k": "sig"]))["s"] as? String
                let changed = before != nil && after != nil && before != after
                return BrowserTab.agentVerdict(changed: changed)
            case "pending": return ["status": "unverified", "note": "The page is busy (possibly a dialog). Re-read before repeating."]
            case "hidden", "occluded", "missing": return ["status": "stale_target", "reason": r["r"] as? String ?? "", "error": "Target no longer reachable; re-inspect the page."]
            case "sensitive": return ["status": "refused", "note": "Sensitive fields are never operated."]
            default: return ["status": "failed", "error": r["m"] as? String ?? (r["r"] as? String ?? "failed")]
            }
        }
    }
}
