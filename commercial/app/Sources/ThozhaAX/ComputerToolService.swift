import AppKit
import ApplicationServices
import ThozhaCore

/// Native implementation of the shared `computer` tool.
///
/// Every mutating action follows the same contract:
///  • resolve the target application and permission first;
///  • take a fresh Accessibility observation (never reuse a stale frame or ref);
///  • require a unique semantic target;
///  • dispatch one action, then independently re-observe;
///  • report `verified` only for a result-bearing change, otherwise `unverified`.
///
/// A successful event dispatch is never reported as task completion.
public struct ComputerToolService: Sendable {
    public var onPoint: (@Sendable (UIElement, Bool) -> Void)?
    public var isCancelled: @Sendable () -> Bool

    public init(onPoint: (@Sendable (UIElement, Bool) -> Void)? = nil,
                isCancelled: @escaping @Sendable () -> Bool = { false }) {
        self.onPoint = onPoint
        self.isCancelled = isCancelled
    }

    public func execute(_ a: AgentToolArguments) async -> AgentToolResult {
        if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled.") }
        guard let action = a.string("action")?.lowercased() else {
            return AgentToolResult(status: .failed, summary: "computer needs an action.")
        }
        switch action {
        case "list_apps": return listApps(query: a.string("query"))
        case "open_app": return await openApp(a.string("app"))
        case "quit_app": return await quitApp(a.string("app"))
        case "list_windows": return await listWindows(a.string("app"))
        case "focus_window": return await focusWindow(app: a.string("app"), title: a.string("title"))
        case "observe": return await observe(app: a.string("app"))
        case "click": return await click(app: a.string("app"), target: a.string("target"), showOnly: a.bool("show_only") ?? false, clicks: a.int("clicks") ?? 1)
        case "type":
            // Preserve exact text: leading/trailing spaces and newlines are meaningful
            // when typing into documents and code editors. Do not trim it.
            let exact = Self.exactText(a, "text") ?? ""
            return await type(app: a.string("app"), target: a.string("target"), text: exact, replace: a.bool("replace") ?? false)
        case "key": return await key(app: a.string("app"), keys: a.string("keys"))
        case "scroll": return await scroll(app: a.string("app"), direction: a.string("direction") ?? "down", amount: a.int("amount") ?? 3)
        case "menu": return await menu(app: a.string("app"), path: a.string("path"))
        case "drag": return await drag(app: a.string("app"), from: a.string("from"), to: a.string("to"))
        case "wait": return await wait(seconds: a.raw["seconds"] as? Double ?? Double(a.int("seconds") ?? 1))
        default: return AgentToolResult(status: .unsupported, summary: "Unknown computer action “\(action)”.")
        }
    }

    // MARK: discovery

    private func listApps(query: String?) -> AgentToolResult {
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.processIdentifier != me && !$0.isTerminated }
            .compactMap(\.localizedName)
        var installed: [String] = []
        let dirs = ["/Applications", "/Applications/Utilities", "/System/Applications", "/System/Applications/Utilities",
                    NSHomeDirectory() + "/Applications"]
        for dir in dirs {
            guard let items = try? FileManager.default.contentsOfDirectory(atPath: dir) else { continue }
            for item in items where item.hasSuffix(".app") {
                installed.append(String(item.dropLast(4)))
            }
        }
        let q = (query ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func keep(_ s: String) -> Bool { q.isEmpty || s.lowercased().contains(q) }
        let run = Array(Set(running.filter(keep))).sorted()
        let notRun = Array(Set(installed.filter { n in keep(n) && !running.contains(where: { $0.caseInsensitiveCompare(n) == .orderedSame }) })).sorted()
        let data: [String: Any] = ["running": Array(run.prefix(40)), "installed_not_running": Array(notRun.prefix(40))]
        let summary: String
        if run.isEmpty && notRun.isEmpty {
            summary = q.isEmpty ? "No regular applications were found." : "No installed application matches “\(query ?? "")”."
        } else {
            summary = "Running: \(run.prefix(12).joined(separator: ", "))" + (notRun.isEmpty ? "" : ". Also installed: \(notRun.prefix(12).joined(separator: ", "))")
        }
        return AgentToolResult(status: (run.isEmpty && notRun.isEmpty) ? .notFound : .ok, summary: summary,
                               verified: true, data: data)
    }

    private func openApp(_ raw: String?) async -> AgentToolResult {
        guard let raw, !raw.isEmpty else { return AgentToolResult(status: .failed, summary: "open_app needs an application name.") }
        guard let name = Self.knownApp(raw) else {
            return AgentToolResult(status: .notFound, summary: "“\(raw)” is not installed or could not be resolved to an application.")
        }
        if let denial = ObservationPolicy.controlDenial(name) {
            return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
        }
        do {
            let ra = try await AXEnvironment.launch(name)
            // Launch Services may return before the process finishes registering.
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if !ra.isTerminated && ra.isFinishedLaunching { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let ok = !ra.isTerminated && ra.isFinishedLaunching && kill(ra.processIdentifier, 0) == 0
            let actual = ra.localizedName ?? name
            return AgentToolResult(status: ok ? .ok : .unverified,
                                   summary: ok ? "Opened \(actual); process is running." : "Asked \(name) to open, but it is not confirmed running.",
                                   verified: ok, app: actual)
        } catch {
            return AgentToolResult(status: .failed, summary: "Could not open \(name): \(error)", app: name)
        }
    }

    private func quitApp(_ raw: String?) async -> AgentToolResult {
        guard let app = try? resolveApp(raw) else {
            return AgentToolResult(status: .failed, summary: "quit_app needs a running application name.")
        }
        if let denial = ObservationPolicy.controlDenial(app.localizedName ?? raw ?? "") {
            return AgentToolResult(status: .permissionRequired, summary: denial, app: app.localizedName)
        }
        let name = app.localizedName ?? raw ?? "the app"
        guard app.terminate() else {
            return AgentToolResult(status: .unverified, summary: "The system did not accept a quit request for \(name).", app: name)
        }
        let deadline = Date().addingTimeInterval(4)
        while Date() < deadline {
            if app.isTerminated || kill(app.processIdentifier, 0) != 0 {
                return AgentToolResult(status: .ok, summary: "Quit \(name); process exit verified.", verified: true, app: name)
            }
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        return AgentToolResult(status: .unverified, summary: "Asked \(name) to quit, but the process is still running; it may be waiting for a save or confirmation.", app: name)
    }

    private func listWindows(_ raw: String?) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        do {
            let app = try resolveApp(raw)
            let name = app.localizedName ?? raw ?? ""
            let windows = Self.windows(of: app)
            let share = ObservationPolicy.shareDenial(name) == nil
            let data: [String: Any] = ["count": windows.count,
                                       "windows": windows.prefix(30).map { w -> [String: Any] in
                var d: [String: Any] = ["title": share ? String(w.title.prefix(160)) : "[withheld: sharing is off]", "focused": w.focused, "main": w.main,
                                        "frame": [w.frame.minX, w.frame.minY, w.frame.width, w.frame.height]]
                if !share { d["note"] = "Turn on Share for \(name) to see window titles." }
                return d
            }]
            return AgentToolResult(status: .ok, summary: "\(name) has \(windows.count) window\(windows.count == 1 ? "" : "s").",
                                   verified: true, app: name, window: windows.first(where: \.focused)?.title, data: data)
        } catch {
            return AgentToolResult(status: .failed, summary: "\(error)")
        }
    }

    private func focusWindow(app raw: String?, title: String?) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        do {
            let app = try resolveApp(raw)
            let name = app.localizedName ?? raw ?? ""
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            guard let pid = Optional(app.processIdentifier), kill(pid, 0) == 0 else {
                return AgentToolResult(status: .notFound, summary: "\(name) is not running.", app: name)
            }
            let root = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(root, 1.0)
            let wins = Self.windowRefs(root)
            guard !wins.isEmpty else { return AgentToolResult(status: .notFound, summary: "\(name) has no open window.", app: name) }
            let wanted = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let chosen: AXUIElement?
            if wanted.isEmpty { chosen = wins.first }
            else {
                let matches = wins.filter { (AXEnvironment.attr($0, kAXTitleAttribute) as String? ?? "").lowercased().contains(wanted) }
                if matches.count > 1 {
                    return AgentToolResult(status: .ambiguous, summary: "\(matches.count) windows match “\(title ?? "")”; be more specific.", app: name)
                }
                chosen = matches.first
            }
            guard let win = chosen else {
                return AgentToolResult(status: .notFound, summary: "No \(name) window matches “\(title ?? "")”.", app: name)
            }
            let targetTitle: String = AXEnvironment.attr(win, kAXTitleAttribute) ?? ""
            // The process is already running and the requested window is already
            // resolved. Re-opening its bundle here can race Launch Services and
            // leave Accessibility reporting the previous focused window.
            app.activate()
            let mainAccepted = AXUIElementSetAttributeValue(win, kAXMainAttribute as CFString, kCFBooleanTrue) == .success
            let focusAccepted = AXUIElementSetAttributeValue(win, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success
            let raiseAccepted = AXUIElementPerformAction(win, kAXRaiseAction as CFString) == .success
            var focusedTitle = ""
            var front = false
            var focusConfirmed = false
            let deadline = Date().addingTimeInterval(3)
            while Date() < deadline {
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard let currentApp = NSRunningApplication(processIdentifier: pid), !currentApp.isTerminated else { break }
                let freshRoot = AXUIElementCreateApplication(pid)
                let focused: AXUIElement? = AXEnvironment.attr(freshRoot, kAXFocusedWindowAttribute) ?? AXEnvironment.attr(freshRoot, kAXMainWindowAttribute)
                focusedTitle = focused.flatMap { AXEnvironment.attr($0, kAXTitleAttribute) } ?? ""
                front = AXEnvironment.isFrontmost(currentApp)
                let titleMatches = wanted.isEmpty || focusedTitle.lowercased().contains(wanted) || focusedTitle == targetTitle
                let isMain: Bool = AXEnvironment.attr(win, kAXMainAttribute) ?? false
                let isFocused: Bool = AXEnvironment.attr(win, kAXFocusedAttribute) ?? false
                focusConfirmed = titleMatches || (wins.count == 1 && (isMain || isFocused || mainAccepted || focusAccepted || raiseAccepted))
                if front && focusConfirmed { break }
                if !front { currentApp.activate() }
            }
            let ok = front && focusConfirmed
            let share = ObservationPolicy.shareDenial(name) == nil
            return AgentToolResult(status: ok ? .ok : .unverified,
                                   summary: ok ? "Focused \(share ? "“\(targetTitle)”" : "the requested window") in \(name); frontmost and focused window verified."
                                                : "Raised the window, but the focused window could not be confirmed.",
                                   verified: ok, app: name, window: share ? focusedTitle : nil)
        } catch {
            return AgentToolResult(status: .failed, summary: "\(error)")
        }
    }

    // MARK: observation

    private func observe(app raw: String?) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        if let raw, !raw.isEmpty, let denial = ObservationPolicy.shareDenial(raw) {
            return AgentToolResult(status: .permissionRequired, summary: denial, app: raw)
        }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.shareDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name, window: obs.window)
            }
            return observedResult(obs, summaryPrefix: "Observed \(name)")
        } catch { return Self.observationFailure(error) }
    }

    private func observedResult(_ obs: Observation, summaryPrefix: String) -> AgentToolResult {
        let focused = Self.focusedControl(obs)
        let digest = Self.digest(obs)
        let budgeted = AgentObservationBudget.budgetedElements(obs.elements.map {
            ($0.id, $0.role, $0.label, $0.enabled, $0.selected, $0.frame, $0.value.map { Redactor.redact($0) })
        }, max: 90)
        let elements = budgeted.elements
        var data: [String: Any] = ["elements": elements, "observation_digest": String(digest),
                                    "control_count": obs.elements.count]
        if budgeted.omitted > 0 { data["omitted_controls"] = budgeted.omitted }
        if let focused { data["focused"] = focused }
        if let dialog = obs.dialog {
            data["dialog"] = ["title": dialog.title, "buttons": dialog.buttons, "has_text_input": dialog.hasTextInput]
        }
        if let path = obs.documentPath { data["document_path"] = path }
        let menuNames = obs.menus.filter { $0.value }.keys.sorted().prefix(60)
        if !menuNames.isEmpty { data["menus_enabled"] = Array(menuNames) }
        let window = obs.window.isEmpty ? "" : " Window “\(obs.window.prefix(80))”."
        return AgentToolResult(status: .ok, summary: summaryPrefix + "." + window + " \(elements.count) controls; focused: \(focused?["role"] ?? "none").",
                               verified: true, app: obs.app, window: obs.window, data: data)
    }

    // MARK: actions

    private func click(app raw: String?, target rawTarget: String?, showOnly: Bool, clicks: Int = 1) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        guard let target = rawTarget, !target.isEmpty else { return AgentToolResult(status: .failed, summary: "click needs a target label.") }
        if let raw, !raw.isEmpty, let denial = ObservationPolicy.controlDenial(raw) {
            return AgentToolResult(status: .permissionRequired, summary: denial, app: raw)
        }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            let share = ObservationPolicy.shareDenial(name) == nil
            // A double-click at an explicit point (inside a text view, where individual words
            // are not separate elements). Ownership is still proven by a live hit-test.
            if clicks >= 2, let point = Self.coordinate(target), !showOnly {
                guard let pid = DesktopClick.pid(of: name), let hit = DesktopClick.hitTest(point), hit.pid == pid else {
                    return AgentToolResult(status: .unverified, summary: "A live hit-test did not confirm the point belongs to \(name); no double-click was sent.", app: name, window: obs.window)
                }
                if let ra = AXEnvironment.app(named: name), !AXEnvironment.isFrontmost(ra) {
                    ra.activate(); try? await Task.sleep(nanoseconds: 150_000_000)
                }
                guard Self.postDoubleClick(at: point) else {
                    return AgentToolResult(status: .failed, summary: "The double-click events could not be created.", app: name)
                }
                let selected = await Self.selectedText(app: name)
                return AgentToolResult(status: selected == nil ? .unverified : .ok,
                                       summary: selected.map { "Double-clicked at \(point) in \(name); selected text: “\($0)”." }
                                           ?? "Double-clicked at \(point) in \(name); the selection could not be read back.",
                                       verified: selected != nil, app: name, window: obs.window,
                                       data: ["method": "pointer", "selected_text": selected ?? ""])
            }
            guard let match = Self.match(target, obs: obs, share: share) else {
                return AgentToolResult(status: .notFound, summary: "No visible enabled control matches “\(target)” in \(name).", app: name, window: obs.window)
            }
            if case .ambiguous(let count) = match {
                return AgentToolResult(status: .ambiguous, summary: "\(count) controls match “\(target)” in \(name); not guessing. Use a more exact label.", app: name)
            }
            guard case .unique(let el) = match else { return AgentToolResult(status: .failed, summary: "Target resolution failed.") }
            onPoint?(el, showOnly)
            if showOnly {
                let shareNote = share ? "“\(el.label)”" : "the requested control"
                return AgentToolResult(status: .ok, summary: "Highlighted \(shareNote) in \(name); nothing was pressed.", verified: true, app: name, window: obs.window)
            }
            if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled before clicking.") }
            if clicks >= 2 {
                // AX exposes no double-click action: dispatch two click events at a live,
                // hit-tested point that still belongs to this app, then read the selection.
                guard let pid = DesktopClick.pid(of: name), el.frame.count == 4 else {
                    return AgentToolResult(status: .unverified, summary: "“\(el.label)” has no known on-screen position, so a double-click was not sent.", app: name, window: obs.window)
                }
                let point = CGPoint(x: el.frame[0] + el.frame[2] / 2, y: el.frame[1] + el.frame[3] / 2)
                guard let hit = DesktopClick.hitTest(point), hit.pid == pid else {
                    return AgentToolResult(status: .unverified, summary: "A live hit-test did not confirm “\(el.label)” belongs to \(name); no double-click was sent.", app: name, window: obs.window)
                }
                if let ra = AXEnvironment.app(named: name), !AXEnvironment.isFrontmost(ra) {
                    ra.activate(); try? await Task.sleep(nanoseconds: 150_000_000)
                }
                onPoint?(el, false)
                guard Self.postDoubleClick(at: point) else {
                    return AgentToolResult(status: .failed, summary: "The double-click events could not be created.", app: name)
                }
                let selected = await Self.selectedText(app: name)
                return AgentToolResult(status: selected == nil ? .unverified : .ok,
                                       summary: selected.map { "Double-clicked “\(el.label)” in \(name); selected text: “\($0)”." }
                                           ?? "Double-clicked “\(el.label)” in \(name); the selection could not be read back, so the effect is unverified.",
                                       verified: selected != nil, app: name, window: obs.window,
                                       data: ["method": "pointer", "selected_text": selected ?? ""])
            }
            let before = DesktopClick.state(obs, pid: DesktopClick.pid(of: name))
            let accepted = try await DesktopClick.press(el, in: obs)
            if let effect = await waitForEffect(before, app: name, target: target, role: el.role, timeout: 1.6) {
                return AgentToolResult(status: .ok, summary: "Clicked “\(el.label)” in \(name); independently confirmed: \(effect).",
                                       verified: true, app: name, window: obs.window, data: ["effect": effect, "method": "accessibility"])
            }
            // AXPress accepted without an observed effect: do not dispatch a second
            // input event to a possibly non-idempotent control.
            guard Self.shouldTryPointerFallback(afterAXPressAccepted: accepted) else {
                return AgentToolResult(status: .unverified,
                                       summary: "Pressed “\(el.label)” in \(name), but no result-bearing change was observed; no second click was sent.",
                                       app: name, window: obs.window, data: ["accepted": true, "method": "accessibility"])
            }
            let after = (try? await freshObservation(app: name)) ?? obs
            if let now = after.elements.first(where: { $0.label == el.label && $0.role == el.role }), !now.enabled {
                return AgentToolResult(status: .failed, summary: "“\(el.label)” is now disabled; something else must happen first.", app: name)
            }
            if !after.elements.contains(where: { $0.label == el.label && $0.role == el.role }), after.elements.count != obs.elements.count {
                return AgentToolResult(status: .unverified, summary: "Pressed “\(el.label)”; it disappeared, but the intended result could not be confirmed.", app: name)
            }
            // One pointer fallback at a freshly hit-tested point (some web/custom controls ignore AXPress).
            if let fresh = try? await freshObservation(app: name),
               case .unique(let current) = DesktopClick.match(target, in: fresh), current.frame.count == 4 {
                let p = CGPoint(x: current.frame[0] + current.frame[2] / 2, y: current.frame[1] + current.frame[3] / 2)
                if let hit = DesktopClick.hitTest(p), hit.pid == DesktopClick.pid(of: name),
                   DesktopClick.hitMatches(target: target, groundedLabel: current.label, hitLabel: hit.label, hitRole: hit.role),
                   !isCancelled() {
                    onPoint?(current, false)
                    let click = await DesktopClick.click(at: p, app: name, isCancelled: isCancelled)
                    if click.ok, let effect = await waitForEffect(before, app: name, target: target, role: current.role, timeout: 1.6) {
                        return AgentToolResult(status: .ok, summary: "Clicked “\(current.label)” in \(name) with a pointer after AXPress had no effect; confirmed: \(effect).",
                                               verified: true, app: name, window: fresh.window, data: ["effect": effect, "method": "pointer"])
                    }
                }
            }
            return AgentToolResult(status: .unverified, summary: "Pressed “\(el.label)” in \(name), but no result-bearing change confirmed the intended effect; not repeating.",
                                   app: name, window: obs.window, data: ["accepted": accepted])
        } catch { return Self.observationFailure(error) }
    }

    private func type(app raw: String?, target: String?, text: String, replace: Bool) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        guard !text.isEmpty else { return AgentToolResult(status: .failed, summary: "type needs text.") }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            var element: UIElement?
            if let target, !target.isEmpty {
                switch DesktopClick.match(target, in: obs) {
                case .unique(let el): element = el
                case .ambiguous(let n): return AgentToolResult(status: .ambiguous, summary: "\(n) fields/controls match “\(target)”; not guessing.", app: name)
                case .none: return AgentToolResult(status: .notFound, summary: "No editable target matches “\(target)” in \(name).", app: name)
                }
            }
            let focusBefore = Self.focusedControl(obs)
            if let element, let pid = DesktopClick.pid(of: name), let ref = AXRefCache.shared.ref(element.id, appPID: pid) {
                let sub: String = AXEnvironment.attr(ref, kAXSubroleAttribute) ?? ""
                guard sub != "AXSecureTextField" else {
                    return AgentToolResult(status: .refused, summary: "Refused to type into a secure password field.", app: name)
                }
                if replace, !AXEnvironment.inWebArea(ref) {
                    let settable: Bool = {
                        var b = DarwinBoolean(false)
                        return AXUIElementIsAttributeSettable(ref, kAXValueAttribute as CFString, &b) == .success && b.boolValue
                    }()
                    if settable, AXUIElementSetAttributeValue(ref, kAXValueAttribute as CFString, text as CFTypeRef) == .success {
                        let after = (try? await freshObservation(app: name)) ?? obs
                        let focusAfter = Self.focusedControl(after)
                        let verified = Self.typeTransitionVerified(before: obs, after: after, target: element,
                                                                   focusBefore: focusBefore, focusAfter: focusAfter, text: text)
                        return AgentToolResult(status: verified ? .ok : .unverified,
                                               summary: verified
                                                ? "Replaced the field “\(element.label)” in \(name); its changed value is visible."
                                                : "A replacement was dispatched to “\(element.label)” in \(name), but a target-specific value change was not confirmed; no second typing attempt was sent.",
                                               verified: verified, app: name, window: after.window)
                    }
                }
            }
            // Real keystrokes replace a selection; for the whole field select all first.
            if replace {
                _ = try? await AXEnvironment().perform(PlanStep(action: "key", target: element == nil ? "cmd+a" : "cmd+a"),
                                                       on: nil, in: obs)
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled before typing.") }
            let ok = try await AXEnvironment().perform(PlanStep(action: "type", target: element?.label ?? "", text: text), on: element, in: obs)
            let after = (try? await freshObservation(app: name)) ?? obs
            let focusAfter = Self.focusedControl(after)
            let exact = Self.typeTransitionVerified(before: obs, after: after, target: element,
                                                    focusBefore: focusBefore, focusAfter: focusAfter, text: text)
            let share = ObservationPolicy.shareDenial(name) == nil
            let summary: String
            if exact { summary = "Typed \(text.count) characters into \(name); the target field changed and contains the text." }
            else if ok { summary = "Typed \(text.count) characters into \(name); the field did not expose the text for independent confirmation." }
            else { summary = "Could not type into \(name); no editable focused field accepted the text." }
            return AgentToolResult(status: exact ? .ok : (ok ? .unverified : .failed), summary: summary,
                                   verified: exact, app: name, window: after.window,
                                   data: share ? ["focused": Self.focusedControl(after) ?? [:]] : [:])
        } catch { return Self.observationFailure(error) }
    }

    private func key(app raw: String?, keys: String?) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        guard let keys, !keys.isEmpty, keys.count <= 80 else { return AgentToolResult(status: .failed, summary: "key needs a key or modifier combo.") }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            let before = DesktopClick.state(obs, pid: DesktopClick.pid(of: name))
            let beforeSaveMtime = obs.documentPath.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate]) as? Date }
            if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled before sending key.") }
            let ok = try await AXEnvironment().perform(PlanStep(action: "key", target: keys), on: nil, in: obs)
            guard ok else { return AgentToolResult(status: .failed, summary: "The key event could not be dispatched to \(name).", app: name) }
            if keys.lowercased() == "cmd+s" {
                guard let docPath = obs.documentPath else {
                    return AgentToolResult(status: .unverified,
                                           summary: "Sent cmd+s, but \(name) does not expose a document path; the write is not verified.",
                                           verified: false, app: name)
                }
                let expected = Self.focusedDocumentText(app: name, window: obs.window) ?? Self.documentText(obs)
                return await verifyDiskSave(path: docPath, beforeMtime: beforeSaveMtime,
                                            expectedText: expected, app: name)
            }
            if keys.lowercased().contains("cmd+q"), let pid = DesktopClick.pid(of: name) {
                for _ in 0..<20 {
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    if kill(pid, 0) != 0 { return AgentToolResult(status: .ok, summary: "Sent \(keys); \(name) quit and process exit was verified.", verified: true, app: name) }
                }
                return AgentToolResult(status: .unverified, summary: "Sent \(keys), but \(name) is still running.", app: name)
            }
            if let effect = await waitForEffect(before, app: name, target: keys, role: "", timeout: 1.5) {
                return AgentToolResult(status: .ok, summary: "Sent \(keys) to \(name); confirmed: \(effect).", verified: true, app: name, data: ["effect": effect])
            }
            return AgentToolResult(status: .unverified, summary: "Sent \(keys) to \(name); no result-bearing change was exposed to confirm its effect.", app: name)
        } catch { return Self.observationFailure(error) }
    }

    private func scroll(app raw: String?, direction: String, amount: Int) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            let dir = ["up", "down", "left", "right"].contains(direction.lowercased()) ? direction.lowercased() : "down"
            let n = max(1, min(amount, 10))
            let before = Self.digest(obs)
            for _ in 0..<n {
                if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled while scrolling.") }
                _ = try? await AXEnvironment().perform(PlanStep(action: "scroll", target: "", text: dir), on: nil, in: obs)
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
            try? await Task.sleep(nanoseconds: 250_000_000)
            let after = (try? await freshObservation(app: name)) ?? obs
            let changed = Self.digest(after) != before
            return AgentToolResult(status: changed ? .ok : .unverified,
                                   summary: changed ? "Scrolled \(dir) \(n)×; the visible content changed." : "Sent \(n) scroll events \(dir), but the visible content did not change.",
                                   verified: changed, app: name, window: after.window)
        } catch { return Self.observationFailure(error) }
    }

    private func menu(app raw: String?, path rawPath: String?) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        guard let rawPath, !rawPath.isEmpty else { return AgentToolResult(status: .failed, summary: "menu needs a path such as File > Save.") }
        let path = rawPath.replacingOccurrences(of: "→", with: ">").replacingOccurrences(of: "›", with: ">")
            .split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        guard path.count >= 2 else { return AgentToolResult(status: .failed, summary: "Menu path must contain at least a menu and an item.") }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            let joined = path.joined(separator: " > ")
            let before = DesktopClick.state(obs, pid: DesktopClick.pid(of: name))
            let documentPath = Self.isSaveMenuPath(path.last ?? "") ? obs.documentPath : nil
            let beforeSaveMtime = documentPath.flatMap { (try? FileManager.default.attributesOfItem(atPath: $0)[.modificationDate]) as? Date }
            if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled before selecting menu.") }
            let ok = try await AXEnvironment().perform(PlanStep(action: "menu", target: joined), on: nil, in: obs)
            guard ok else {
                let enabled = obs.menus[joined] ?? false
                return AgentToolResult(status: enabled ? .unverified : .notFound,
                                       summary: enabled ? "The menu item “\(joined)” exists but could not be pressed." : "No menu item “\(joined)” is available in \(name).",
                                       app: name)
            }
            if let documentPath {
                let expected = Self.focusedDocumentText(app: name, window: obs.window) ?? Self.documentText(obs)
                let save = await verifyDiskSave(path: documentPath, beforeMtime: beforeSaveMtime,
                                                expectedText: expected, app: name)
                return AgentToolResult(status: save.status, summary: "Selected \(joined) in \(name); \(save.summary)",
                                       verified: save.verified, app: name, data: save.data)
            }
            if Self.isSaveMenuPath(path.last ?? "") {
                return AgentToolResult(status: .unverified,
                                       summary: "Selected \(joined) in \(name), but the app does not expose a document path; the save is not verified.",
                                       verified: false, app: name)
            }
            if let effect = await waitForEffect(before, app: name, target: joined, role: "", timeout: 1.8) {
                return AgentToolResult(status: .ok, summary: "Selected \(joined) in \(name); confirmed: \(effect).", verified: true, app: name, data: ["effect": effect])
            }
            return AgentToolResult(status: .unverified, summary: "Selected \(joined) in \(name); no result-bearing change confirmed its effect.", app: name)
        } catch { return Self.observationFailure(error) }
    }

    private func drag(app raw: String?, from: String?, to: String?) async -> AgentToolResult {
        guard AXEnvironment.trusted else { return Self.noAccessibility }
        guard let from, let to, !from.isEmpty, !to.isEmpty else {
            return AgentToolResult(status: .failed, summary: "drag needs from and to visible labels.")
        }
        do {
            let obs = try await freshObservation(app: raw)
            let name = obs.app
            if let denial = ObservationPolicy.controlDenial(name) {
                return AgentToolResult(status: .permissionRequired, summary: denial, app: name)
            }
            // Endpoints may be element labels or explicit "x,y" points. Coordinates are
            // accepted only when a live hit-test proves both ends belong to this app.
            var sourceRole = "point"
            let a: CGPoint
            if let p = Self.coordinate(from) { a = p }
            else if case .unique(let source) = DesktopClick.match(from, in: obs) {
                sourceRole = source.role
                a = CGPoint(x: source.frame[0] + source.frame[2] / 2, y: source.frame[1] + source.frame[3] / 2)
            } else { return AgentToolResult(status: .notFound, summary: "No unique source control matches “\(from)”.", app: name) }
            let b: CGPoint
            if let p = Self.coordinate(to) { b = p }
            else if case .unique(let dest) = DesktopClick.match(to, in: obs) {
                b = CGPoint(x: dest.frame[0] + dest.frame[2] / 2, y: dest.frame[1] + dest.frame[3] / 2)
            } else { return AgentToolResult(status: .notFound, summary: "No unique destination control matches “\(to)”.", app: name) }
            guard let pid = DesktopClick.pid(of: name), let ha = DesktopClick.hitTest(a), let hb = DesktopClick.hitTest(b),
                  ha.pid == pid, hb.pid == pid else {
                return AgentToolResult(status: .unverified, summary: "A live hit-test did not confirm both drag endpoints belong to \(name); nothing was dragged.", app: name)
            }
            if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled before dragging.") }
            if let ra = AXEnvironment.app(named: name), !AXEnvironment.isFrontmost(ra) {
                ra.activate(); try? await Task.sleep(nanoseconds: 180_000_000)
            }
            let before = DesktopClick.state(obs, pid: pid)
            guard Self.postMouseDrag(from: a, to: b) else {
                return AgentToolResult(status: .failed, summary: "The drag events could not be created.", app: name)
            }
            if let selected = await Self.selectedText(app: name, timeout: 1.2) {
                return AgentToolResult(status: .ok, summary: "Dragged from \(from) to \(to) in \(name); the selection is now “\(selected)”. ",
                                       verified: true, app: name, data: ["selected_text": selected])
            }
            if let effect = await waitForEffect(before, app: name, target: from, role: sourceRole, timeout: 2.0) {
                return AgentToolResult(status: .ok, summary: "Dragged “\(from)” to “\(to)” in \(name); confirmed: \(effect).", verified: true, app: name, data: ["effect": effect])
            }
            return AgentToolResult(status: .unverified, summary: "Dragged “\(from)” to “\(to)”, but no result-bearing change confirmed the drop.", app: name)
        } catch { return Self.observationFailure(error) }
    }

    private func wait(seconds: Double) async -> AgentToolResult {
        let s = max(0.2, min(seconds.isFinite ? seconds : 1, 10))
        let deadline = DispatchTime.now().uptimeNanoseconds + UInt64(s * 1_000_000_000)
        while true {
            if isCancelled() || Task.isCancelled {
                return AgentToolResult(status: .cancelled, summary: "Cancelled while waiting.")
            }
            let now = DispatchTime.now().uptimeNanoseconds
            if now >= deadline { break }
            do {
                try await Task.sleep(nanoseconds: min(deadline - now, 100_000_000))
            } catch {
                return AgentToolResult(status: .cancelled, summary: "Cancelled while waiting.")
            }
        }
        if isCancelled() || Task.isCancelled {
            return AgentToolResult(status: .cancelled, summary: "Cancelled while waiting.")
        }
        return AgentToolResult(status: .ok, summary: "Waited \(String(format: "%.1f", s)) s.", verified: true)
    }

    // MARK: helpers

    private func resolveApp(_ raw: String?) throws -> NSRunningApplication {
        let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let name, !name.isEmpty {
            guard let app = AXEnvironment.app(named: name), !app.isTerminated else {
                throw ComputerToolError.notRunning(name)
            }
            return app
        }
        let me = ProcessInfo.processInfo.processIdentifier
        guard let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != me, front.activationPolicy == .regular else {
            throw ComputerToolError.noFrontApp
        }
        return front
    }

    private func freshObservation(app raw: String?) async throws -> Observation {
        let name: String?
        if let raw, !raw.isEmpty { name = raw }
        else {
            let app = try resolveApp(nil)
            name = app.localizedName
        }
        let obs = try await AXEnvironment().observe(app: name)
        if obs.appTerminated == true { throw ComputerToolError.notRunning(name ?? raw ?? "the app") }
        return obs
    }

    private func waitForEffect(_ before: DesktopClick.State, app: String, target: String, role: String, timeout: TimeInterval) async -> String? {
        let toggles = ["checkbox", "radiobutton", "tab", "switch", "menuitem"].contains(role.lowercased())
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            try? await Task.sleep(nanoseconds: 180_000_000)
            guard let o = try? await AXEnvironment().observe(app: app) else { continue }
            let after = DesktopClick.state(o, pid: DesktopClick.pid(of: app))
            if toggles {
                let was = before.selected.contains { $0.hasSuffix(":\(target)") }
                let now = after.selected.contains { $0.hasSuffix(":\(target)") }
                if was != now { return "\(target) is now \(now ? "selected" : "deselected")" }
                continue
            }
            if let d = DesktopClick.effect(before, after) { return d }
        }
        return nil
    }

    enum MatchBox { case unique(UIElement), ambiguous(Int), none }

    enum DocumentFormat { case plain, rich, unsupported }

    /// Plain-text formats whose saved bytes can be compared exactly with the document body.
    static let plainTextExtensions: Set<String> = ["txt", "text", "md", "markdown", "csv", "tsv", "log", "json",
        "swift", "py", "js", "ts", "tsx", "jsx", "c", "h", "cpp", "hpp", "rs", "go", "java", "kt",
        "sh", "yml", "yaml", "toml", "ini", "conf", "sql", "applescript"]

    static func documentFormat(_ path: String) -> DocumentFormat {
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        if plainTextExtensions.contains(ext) { return .plain }
        if ["rtf", "rtfd", "html", "htm", "webarchive"].contains(ext) { return .rich }
        return .unsupported
    }

    /// Document directories that must never be read for verification, even when an app
    /// reports them as its current document. This bounds file access to ordinary documents.
    static func isAuthorizedDocumentPath(_ url: URL) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        let denied = ["/System", "/Library", "/private/etc", "/etc", "/private/var/db",
                      home + "/Library/Keychains", home + "/Library/Cookies", home + "/.ssh",
                      home + "/.aws", home + "/.gnupg"]
        let path = url.standardizedFileURL.path
        return !denied.contains { path == $0 || path.hasPrefix($0 + "/") }
    }

    /// Read a saved document for content verification. Never returns content to the caller;
    /// only an in-process comparison result. Regular files <= 4 MB outside protected
    /// directories only.
    static func readableDocumentText(atPath path: String) -> String? {
        let url = URL(fileURLWithPath: path).standardizedFileURL
        guard isAuthorizedDocumentPath(url) else { return nil }
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              (values.fileSize ?? 0) <= 4_000_000 else { return nil }
        switch documentFormat(path) {
        case .plain:
            return try? String(contentsOf: url, encoding: .utf8)
        case .rich:
            guard let data = try? Data(contentsOf: url), data.count <= 4_000_000 else { return nil }
            if let text = NSAttributedString(rtf: data, documentAttributes: nil)?.string { return text }
            if let text = NSAttributedString(html: data, documentAttributes: nil)?.string { return text }
            return nil
        case .unsupported:
            return nil
        }
    }

    /// Trailing newlines are added by native editors on save; nothing else is normalized,
    /// so leading whitespace and internal line breaks must still match exactly.
    static func normalizedDocumentText(_ text: String) -> String {
        var value = text.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        while value.hasSuffix("\n") { value.removeLast() }
        return value
    }

    static func savedTextMatches(path: String, expected: String) -> Bool? {
        guard documentFormat(path) == .plain else { return nil }
        guard let text = readableDocumentText(atPath: path) else { return false }
        return normalizedDocumentText(text) == normalizedDocumentText(expected)
    }

    /// The actual document body: the explicitly resolved element when one exists, otherwise
    /// exactly one non-empty text area. Never "longest value in the window".
    static func documentText(_ obs: Observation, target: UIElement? = nil) -> String? {
        if let target {
            if let exact = obs.elements.first(where: { $0.id == target.id }), let value = exact.value, !value.isEmpty {
                return value
            }
            let matches = obs.elements.filter {
                $0.role == target.role && $0.label == target.label && !($0.value ?? "").isEmpty
            }
            return matches.count == 1 ? matches[0].value : nil
        }
        let areas = obs.elements.filter { $0.role.lowercased() == "textarea" && !($0.value ?? "").isEmpty }
        return areas.count == 1 ? areas[0].value : nil
    }

    /// Live focused editable value, only when it belongs to the observed document window.
    static func focusedDocumentText(app: String, window: String) -> String? {
        guard let pid = DesktopClick.pid(of: app) else { return nil }
        let root = AXUIElementCreateApplication(pid)
        guard let focused: AXUIElement = AXEnvironment.attr(root, kAXFocusedUIElementAttribute) else { return nil }
        let role: String = AXEnvironment.attr(focused, kAXRoleAttribute) ?? ""
        let sub: String = AXEnvironment.attr(focused, kAXSubroleAttribute) ?? ""
        guard sub != "AXSecureTextField", ["AXTextField", "AXTextArea"].contains(role) else { return nil }
        if !window.isEmpty, let win: AXUIElement = AXEnvironment.attr(focused, kAXWindowAttribute) {
            let title: String = AXEnvironment.attr(win, kAXTitleAttribute) ?? ""
            if !title.isEmpty, !title.contains(window), !window.contains(title) { return nil }
        }
        guard let value: String = AXEnvironment.attr(focused, kAXValueAttribute), !value.isEmpty else { return nil }
        return value
    }

    /// Result of verifying a save once the file has been rewritten. Static so the
    /// plain-text/rich-text/unsupported branches are unit-testable without an app.
    static func diskSaveResult(path: String, expected: String?, app: String) -> AgentToolResult {
        let format = documentFormat(path)
        guard let expected, !expected.isEmpty else {
            return AgentToolResult(status: .ok,
                                   summary: "Saved; the file was rewritten on disk, but the document body was unavailable so its contents were not compared.",
                                   verified: true, app: app,
                                   data: ["document_path": path, "content_verified": false])
        }
        switch format {
        case .plain, .rich:
            guard let saved = readableDocumentText(atPath: path) else {
                return AgentToolResult(status: .unverified,
                                       summary: "The file was rewritten, but its contents could not be read for comparison; the save is not verified.",
                                       verified: false, app: app,
                                       data: ["document_path": path, "content_verified": false])
            }
            if normalizedDocumentText(saved) == normalizedDocumentText(expected) {
                return AgentToolResult(status: .ok, summary: "Saved; the saved document contents match the observed document.",
                                       verified: true, app: app,
                                       data: ["document_path": path, "content_verified": true])
            }
            return AgentToolResult(status: .unverified,
                                   summary: "The file was rewritten, but its saved contents did not match the observed document.",
                                   verified: false, app: app,
                                   data: ["document_path": path, "content_verified": false])
        case .unsupported:
            return AgentToolResult(status: .ok,
                                   summary: "Saved; the file was rewritten on disk. This document format is not compared byte-for-byte.",
                                   verified: true, app: app,
                                   data: ["document_path": path, "content_verified": false])
        }
    }

    /// Preserve typed text exactly. `AgentToolArguments.string` trims whitespace, which
    /// silently removes leading/trailing spaces and newlines from user content.
    static func exactText(_ arguments: AgentToolArguments, _ key: String) -> String? {
        if let text = arguments.raw[key] as? String { return text }
        return arguments.string(key)
    }

    /// Independent post-save verification: wait for the document path to be rewritten,
    /// then report truthfully. Returns `unverified` (never success) when no write is seen.
    private func verifyDiskSave(path: String, beforeMtime: Date?, expectedText: String?, app name: String) async -> AgentToolResult {
        let deadline = Date().addingTimeInterval(2.0)
        while Date() < deadline {
            if isCancelled() { return AgentToolResult(status: .cancelled, summary: "Cancelled while verifying the saved document.", app: name) }
            if let mtime = (try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate]) as? Date,
               beforeMtime.map({ mtime > $0 }) ?? true {
                return Self.diskSaveResult(path: path, expected: expectedText, app: name)
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        // Native editors autosave. A Save with no fresh write is still verified when
        // the file on disk is independently readable and already equals the observed
        // document; the report says no write was needed instead of claiming one.
        if let already = Self.alreadySavedResult(path: path, expected: expectedText, app: name) { return already }
        return Self.saveTimeoutResult(path: path, app: name)
    }

    /// Nil unless the plain/rich document on disk matches the observed body exactly
    /// (normalised only for line endings and trailing newlines).
    static func alreadySavedResult(path: String, expected: String?, app: String) -> AgentToolResult? {
        guard let expected, !expected.isEmpty, savedTextMatches(path: path, expected: expected) == true else { return nil }
        return AgentToolResult(status: .ok,
                               summary: "Saved; the file already matches the observed document, so no new write was needed.",
                               verified: true, app: app,
                               data: ["document_path": path, "content_verified": true, "write_observed": false])
    }

    static func saveTimeoutResult(path: String, app: String) -> AgentToolResult {
        AgentToolResult(status: .unverified,
                        summary: "Sent the save command, but no file write was observed on disk; the save is not verified.",
                        verified: false, app: app, data: ["document_path": path, "content_verified": false])
    }

    static func isSaveMenuPath(_ item: String) -> Bool {
        let normalized = item.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return ["save", "save…", "save..."].contains(normalized)
    }

    static func match(_ target: String, obs: Observation, share: Bool) -> MatchBox? {
        switch DesktopClick.match(target, in: obs) {
        case .unique(let el): return .unique(el)
        case .ambiguous(let list): return .ambiguous(list.count)
        case .none: return nil
        }
    }

    static func focusedControl(_ obs: Observation) -> [String: Any]? {
        guard let pid = DesktopClick.pid(of: obs.app) else { return nil }
        let root = AXUIElementCreateApplication(pid)
        guard let f: AXUIElement = AXEnvironment.attr(root, kAXFocusedUIElementAttribute) else { return nil }
        let role: String = AXEnvironment.attr(f, kAXRoleAttribute) ?? ""
        let sub: String = AXEnvironment.attr(f, kAXSubroleAttribute) ?? ""
        let label: String = AXEnvironment.attr(f, kAXTitleAttribute) ?? AXEnvironment.attr(f, kAXDescriptionAttribute) ?? ""
        var d: [String: Any] = ["role": role.replacingOccurrences(of: "AX", with: "").lowercased(), "label": String(label.prefix(120))]
        if sub != "AXSecureTextField", let v: String = AXEnvironment.attr(f, kAXValueAttribute) {
            d["value"] = Redactor.redact(String(v.prefix(300)))
        }
        if sub == "AXSecureTextField" { d["secure"] = true }
        return d
    }

    /// Two click events with the click-state field set, so native controls treat them as
    /// a real double-click rather than two independent clicks.
    static func postDoubleClick(at p: CGPoint) -> Bool {
        guard let src = CGEventSource(stateID: .hidSystemState) else { return false }
        for count in 1...2 {
            guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: p, mouseButton: .left),
                  let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: p, mouseButton: .left) else { return false }
            for e in [down, up] { e.setIntegerValueField(.mouseEventClickState, value: Int64(count)) }
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
            usleep(40_000)
        }
        return true
    }

    /// "x,y" in global points, used for drags inside a text area where no two distinct
    /// labelled elements exist. Values are range-checked; ownership is still hit-tested.
    static func coordinate(_ raw: String) -> CGPoint? {
        let parts = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let x = Double(parts[0]), let y = Double(parts[1]),
              x.isFinite, y.isFinite, abs(x) < 20_000, abs(y) < 20_000 else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// Selected text in the app's focused editable element, used to confirm double-click
    /// and drag selections without trusting a screen change.
    static func selectedText(app: String, timeout: TimeInterval = 1.2) async -> String? {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if let pid = DesktopClick.pid(of: app) {
                let root = AXUIElementCreateApplication(pid)
                if let focused: AXUIElement = AXEnvironment.attr(root, kAXFocusedUIElementAttribute),
                   let value: String = AXEnvironment.attr(focused, kAXSelectedTextAttribute),
                   !value.isEmpty { return String(value.prefix(120)) }
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        return nil
    }

    static func shouldTryPointerFallback(afterAXPressAccepted accepted: Bool) -> Bool { !accepted }

    static func typeTransitionVerified(before: Observation, after: Observation, target: UIElement?,
                                       focusBefore: [String: Any]?, focusAfter: [String: Any]?, text: String) -> Bool {
        guard !text.isEmpty else { return false }
        let allowed = Set(["textfield", "textarea", "textbox"])
        let oldValue: String?
        let newValue: String?
        if let target {
            guard allowed.contains(target.role.lowercased()) else { return false }
            let beforeMatches = before.elements.filter { $0.role == target.role && $0.label == target.label }
            let afterMatches = after.elements.filter { $0.role == target.role && $0.label == target.label }
            guard beforeMatches.count == 1, afterMatches.count == 1 else { return false }
            // A blank native text control can report AXValue as nil instead of "".
            // Treat that as an empty starting value, but still require a fresh
            // non-empty value change before reporting typing as verified.
            oldValue = beforeMatches[0].value ?? ""
            newValue = afterMatches[0].value
        } else {
            guard let focusBefore, let focusAfter,
                  let oldRole = focusBefore["role"] as? String,
                  let newRole = focusAfter["role"] as? String, oldRole == newRole,
                  allowed.contains(oldRole.lowercased()),
                  let oldLabel = focusBefore["label"] as? String,
                  let newLabel = focusAfter["label"] as? String, oldLabel == newLabel,
                  focusBefore["secure"] as? Bool != true, focusAfter["secure"] as? Bool != true else { return false }
            oldValue = focusBefore["value"] as? String ?? ""
            newValue = focusAfter["value"] as? String
        }
        guard let oldValue, let newValue, oldValue != newValue else { return false }
        return newValue.contains(text)
    }

    static func digest(_ obs: Observation) -> UInt64 {
        var parts: [String] = [obs.app, obs.window, obs.dialog?.title ?? ""]
        for e in obs.elements.prefix(500) {
            parts.append("\(e.role)|\(e.label)|\(e.selected)|\(e.frame.map { Int($0 / 3) })")
        }
        for m in obs.checkedMenus.sorted() { parts.append("checked:\(m)") }
        if let path = obs.documentPath { parts.append("file:\(path)") }
        return AgentToolCallGuard.digest(parts.joined(separator: "\n"))
    }

    static func windows(of app: NSRunningApplication) -> [(title: String, focused: Bool, main: Bool, frame: CGRect)] {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1.0)
        let wins = windowRefs(root)
        let focusedRef: AXUIElement? = AXEnvironment.attr(root, kAXFocusedWindowAttribute)
        let mainRef: AXUIElement? = AXEnvironment.attr(root, kAXMainWindowAttribute)
        func same(_ a: AXUIElement?, _ b: AXUIElement) -> Bool {
            guard let a else { return false }
            return CFEqual(a, b)
        }
        return wins.map { w in
            let title: String = AXEnvironment.attr(w, kAXTitleAttribute) ?? ""
            var frame = CGRect.zero
            if let pv: AXValue = AXEnvironment.attr(w, kAXPositionAttribute), let sv: AXValue = AXEnvironment.attr(w, kAXSizeAttribute) {
                var p = CGPoint.zero, s = CGSize.zero
                AXValueGetValue(pv, .cgPoint, &p); AXValueGetValue(sv, .cgSize, &s)
                frame = CGRect(origin: p, size: s)
            }
            return (title, same(focusedRef, w), same(mainRef, w), frame)
        }
    }

    static func windowRefs(_ root: AXUIElement) -> [AXUIElement] {
        if let wins: [AXUIElement] = AXEnvironment.attr(root, kAXWindowsAttribute), !wins.isEmpty { return wins }
        if let win: AXUIElement = AXEnvironment.attr(root, kAXFocusedWindowAttribute) { return [win] }
        return []
    }

    static func postMouseDrag(from a: CGPoint, to b: CGPoint) -> Bool {
        let src = CGEventSource(stateID: .hidSystemState)
        guard let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: a, mouseButton: .left),
              let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: b, mouseButton: .left) else { return false }
        down.post(tap: .cghidEventTap)
        let steps = 12
        for i in 1...steps {
            let t = CGFloat(i) / CGFloat(steps)
            let p = CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
            guard let move = CGEvent(mouseEventSource: src, mouseType: .leftMouseDragged, mouseCursorPosition: p, mouseButton: .left) else { return false }
            move.post(tap: .cghidEventTap)
            usleep(12_000)
        }
        up.post(tap: .cghidEventTap)
        return true
    }

    static func knownApp(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count < 60 else { return nil }
        if let r = AXEnvironment.app(named: name), !r.isTerminated { return r.localizedName }
        guard let u = AXEnvironment.installedURL(name) ?? AXEnvironment.installedURL(name.capitalized) else { return nil }
        return u.deletingPathExtension().lastPathComponent
    }

    static let noAccessibility = AgentToolResult(status: .permissionRequired,
                                                 summary: "Accessibility permission is off for Thozha. Enable it in System Settings › Privacy & Security › Accessibility.")
    static func observationFailure(_ error: Error) -> AgentToolResult {
        if let e = error as? ObservationError {
            switch e {
            case .accessibilityDenied: return noAccessibility
            case .appNotFound(let n): return AgentToolResult(status: .notFound, summary: "\(n) is not running or not installed.", app: n)
            case .launchFailed(let n): return AgentToolResult(status: .failed, summary: "\(n) could not be launched.", app: n)
            case .notReady(let n): return AgentToolResult(status: .unverified, summary: "\(n) is running but not ready for Accessibility observation.", app: n)
            }
        }
        if let e = error as? ComputerToolError { return AgentToolResult(status: e.status, summary: e.description) }
        return AgentToolResult(status: .failed, summary: "Computer observation failed: \(error)")
    }
}

public enum ComputerToolError: Error, Equatable, CustomStringConvertible {
    case notRunning(String)
    case noFrontApp
    var status: AgentToolStatus { self == .noFrontApp ? .notFound : .notFound }
    public var description: String {
        switch self {
        case .notRunning(let n): "\(n) is not running."
        case .noFrontApp: "No application is in front; name the app to operate."
        }
    }
}
