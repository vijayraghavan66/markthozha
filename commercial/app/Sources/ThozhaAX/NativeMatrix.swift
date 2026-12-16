import AppKit
import ThozhaAX
import ThozhaCore

enum NativeMatrixSafety {
    static func includesStickiesPersistenceProbe(environment: [String: String]) -> Bool {
        environment["THOZHA_NATIVE_MATRIX_STICKIES"] == "1"
    }
}

/// Deterministic native-control matrix. Every step goes through `ComputerToolService` — the
/// same production path the planner uses — with fixed inputs and no model calls. Outcomes are
/// checked against the file on disk, not against Thozha's own claims.
public func runNativeMatrix() async -> [String: Any] {
    guard AXEnvironment.trusted else { return ["error": "Accessibility not granted"] }
    let service = ComputerToolService()
    var out: [String: Any] = ["provider_requests": 0]
    let fm = FileManager.default

    func run(_ args: [String: Any]) async -> AgentToolResult {
        await service.execute(AgentToolArguments(args))
    }

    func diagnose(_ app: String) async -> [String: Any] {
        let listing = await run(["action": "list_windows", "app": app])
        let titles = (listing.data["windows"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
        let obs = try? await AXEnvironment().observe(app: app)
        let sample = (obs?.elements ?? []).prefix(24).map { "\($0.role):\($0.label.prefix(28))" }
        return ["windows": titles, "window": obs?.window ?? "", "element_count": obs?.elements.count ?? 0,
                "sample": Array(sample), "dialog": obs?.dialog?.title ?? ""]
    }

    /// Focus a window and confirm the *observed* window is the one we asked for. A raise that
    /// silently leaves another window focused would send the next keystrokes to the wrong place.
    func focusVerified(_ app: String, title: String) async -> Bool {
        NSRunningApplication.runningApplications(withBundleIdentifier: app == "Finder" ? "com.apple.finder" : "")
            .first?.activate()
        for _ in 0..<6 {
            let focused = await run(["action": "focus_window", "app": app, "title": title])
            if focused.status == .ok, let o = try? await AXEnvironment().observe(app: app), o.window.contains(title) {
                return true
            }
            try? await Task.sleep(for: .milliseconds(250))
        }
        return false
    }

    func fixture(_ name: String) throws -> (dir: URL, file: URL, token: String) {
        let dir = fm.temporaryDirectory.appendingPathComponent("thozha-native-\(UUID().uuidString)")
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("\(name)-\(UUID().uuidString.prefix(8)).txt")
        return (dir, file, file.deletingPathExtension().lastPathComponent)
    }

    /// Open a disposable document and confirm the window before anything is typed.
    func open(_ file: URL, _ token: String) async throws {
        guard let url = AXEnvironment.installedURL("TextEdit") else { throw ObservationError.appNotFound("TextEdit") }
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
        cfg.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: cfg)
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            let listing = await run(["action": "list_windows", "app": "TextEdit"])
            let titles = (listing.data["windows"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
            if titles.filter({ $0.contains(token) }).count == 1 {
                let focused = await run(["action": "focus_window", "app": "TextEdit", "title": token])
                if focused.status == .ok { return }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        throw ObservationError.notReady("disposable TextEdit window \(token)")
    }

    func bytes(_ file: URL) -> String {
        (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    }

    func normalized(_ s: String) -> String {
        var v = s.replacingOccurrences(of: "\r\n", with: "\n")
        while v.hasSuffix("\n") { v.removeLast() }
        return v
    }

    var cleanup: [(dir: URL, file: URL, token: String)] = []
    let textEditWasRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.TextEdit" }

    /// Close only windows this run created, then delete their scratch directories. Each window
    /// is re-listed (not assumed) so a failed close is reported instead of silently leaking a
    /// scratch document into the user's session.
    func closeFixtures() async -> [String: Any] {
        var closed = 0, leaked: [String] = []
        for f in cleanup {
            let listing = await run(["action": "list_windows", "app": "TextEdit"])
            let titles = (listing.data["windows"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
            if titles.contains(where: { $0.contains(f.token) }) {
                _ = await focusVerified("TextEdit", title: f.token)
                _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+w"])
                try? await Task.sleep(for: .milliseconds(350))
                if let o = try? await AXEnvironment().observe(app: "TextEdit"), let d = o.dialog {
                    let discard = o.elements.first { $0.role == "button" && ["delete", "don't save", "discard"].contains($0.label.lowercased()) }
                    if let discard { _ = await run(["action": "click", "app": "TextEdit", "target": discard.label]) }
                    _ = d
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            let after = await run(["action": "list_windows", "app": "TextEdit"])
            let remaining = (after.data["windows"] as? [[String: Any]] ?? []).compactMap { $0["title"] as? String }
            if remaining.contains(where: { $0.contains(f.token) }) { leaked.append(f.token) } else { closed += 1 }
            try? fm.removeItem(at: f.dir)
        }
        cleanup.removeAll()
        // Leave TextEdit as we found it: a scratch-only session must not keep the app alive,
        // otherwise the acceptance fixture (which refuses to touch a running TextEdit) skips.
        if !textEditWasRunning, let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first {
            _ = app.terminate()
        }
        return ["windows_closed": closed, "leaked_windows": leaked]
    }

    // MARK: 1. Exact typing, Unicode, whitespace, multiline, long text, save proof

    do {
        let f = try fixture("Thozha-Native")
        try "Disposable fixture: ".write(to: f.file, atomically: true, encoding: .utf8)
        cleanup.append(f)
        try await open(f.file, f.token)

        // The document opens with the insertion point at offset 0; move to the end so the
        // fixture text stays as the prefix and the comparison is deterministic.
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+down"])
        let payload = "  padded \nதமிழ் வரி ஒன்று\nsecond line\n" + String(repeating: "long ", count: 16)
        let typed = await run(["action": "type", "app": "TextEdit", "text": payload])
        let saved = await run(["action": "key", "app": "TextEdit", "keys": "cmd+s"])
        try await Task.sleep(for: .milliseconds(400))
        let expected = normalized("Disposable fixture: " + payload)
        let onDisk = normalized(bytes(f.file))
        if onDisk != expected {
            try? onDisk.write(to: URL(fileURLWithPath: "/tmp/thozha-acceptance/typing-observed.txt"),
                              atomically: true, encoding: .utf8)
            try? expected.write(to: URL(fileURLWithPath: "/tmp/thozha-acceptance/typing-expected.txt"),
                                atomically: true, encoding: .utf8)
        }
        out["typing"] = [
            "type_status": typed.status.rawValue,
            "type_summary": typed.summary,
            "save_status": saved.status.rawValue,
            "save_verified": saved.verified,
            "content_verified_claim": saved.data["content_verified"] as? Bool ?? false,
            "independent_file_match": onDisk == expected,
            "expected_chars": expected.count,
            "observed_chars": onDisk.count,
        ]
    } catch {
        out["typing"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 2. Menu Save + scroll + double-click selection

    do {
        guard let f = cleanup.first else { throw ObservationError.notReady("no fixture for menu test") }
        let observed = try await AXEnvironment().observe(app: "TextEdit")
        guard observed.window.contains(f.token) else { throw ObservationError.notReady("fixture window lost focus") }

        let menu = await run(["action": "menu", "app": "TextEdit", "path": "File > Save"])
        // Make the document taller than the window so scrolling has a real effect.
        let filler = (1...80).map { "line \($0)" }.joined(separator: "\n")
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+down"])
        _ = await run(["action": "type", "app": "TextEdit", "text": "\n" + filler])
        try await Task.sleep(for: .milliseconds(300))
        let scrollUp = await run(["action": "scroll", "app": "TextEdit", "direction": "up"])
        let scrollDown = await run(["action": "scroll", "app": "TextEdit", "direction": "down"])
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+up"])
        try await Task.sleep(for: .milliseconds(300))
        let area = observed.elements.first { $0.role.lowercased() == "textarea" }
        var doubleClick: [String: Any] = ["status": "not attempted"]
        if let area, area.frame.count == 4 {
            let point = "\(area.frame[0] + 90),\(area.frame[1] + 14)"
            let clicked = await run(["action": "click", "app": "TextEdit", "target": point, "clicks": 2])
            doubleClick = ["status": clicked.status.rawValue, "verified": clicked.verified,
                           "selected": clicked.data["selected_text"] as? String ?? "", "point": point]
        }
        out["menu_save"] = ["status": menu.status.rawValue, "verified": menu.verified,
                            "content_verified": menu.data["content_verified"] as? Bool ?? false]
        out["scroll"] = ["down": scrollDown.status.rawValue, "down_summary": scrollDown.summary,
                         "up": scrollUp.status.rawValue, "up_summary": scrollUp.summary]
        out["double_click"] = doubleClick
    } catch {
        out["menu_save"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 3. Drag inside the document, verified by the resulting selection

    do {
        guard let f = cleanup.first else { throw ObservationError.notReady("no fixture for drag") }
        let obs = try await AXEnvironment().observe(app: "TextEdit")
        guard obs.window.contains(f.token),
              let area = obs.elements.first(where: { $0.role.lowercased() == "textarea" }), area.frame.count == 4 else {
            throw ObservationError.notReady("fixture text area for drag")
        }
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+up"])
        try await Task.sleep(for: .milliseconds(300))
        let left = area.frame[0] + 6
        let right = area.frame[0] + max(60, min(area.frame[2] - 12, 320))
        let y = area.frame[1] + 14
        let dragged = await run(["action": "drag", "app": "TextEdit",
                                 "from": "\(left),\(y)", "to": "\(right),\(y)"])
        out["drag"] = ["status": dragged.status.rawValue, "verified": dragged.verified,
                       "selected": dragged.data["selected_text"] as? String ?? "",
                       "summary": dragged.summary]
    } catch {
        out["drag"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 4. Window focus isolation across two documents

    do {
        guard let first = cleanup.first else { throw ObservationError.notReady("no first fixture") }
        let second = try fixture("Thozha-Second")
        try "Second: ".write(to: second.file, atomically: true, encoding: .utf8)
        cleanup.append(second)
        try await open(second.file, second.token)
        let typedSecond = await run(["action": "type", "app": "TextEdit", "text": "SECOND-DOC"])
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+s"])
        try await Task.sleep(for: .milliseconds(300))

        let refocused = await run(["action": "focus_window", "app": "TextEdit", "title": first.token])
        try await Task.sleep(for: .milliseconds(250))
        let typedFirst = await run(["action": "type", "app": "TextEdit", "text": "FIRST-DOC"])
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+s"])
        try await Task.sleep(for: .milliseconds(400))

        let firstText = bytes(first.file)
        let secondText = bytes(second.file)
        out["window_focus"] = [
            "focus_status": refocused.status.rawValue,
            "typed_second": typedSecond.status.rawValue,
            "typed_first": typedFirst.status.rawValue, "typed_first_summary": typedFirst.summary,
            "first_has_marker": firstText.contains("FIRST-DOC"),
            "first_leaked_second_marker": firstText.contains("SECOND-DOC"),
            "second_has_marker": secondText.contains("SECOND-DOC"),
            "second_leaked_first_marker": secondText.contains("FIRST-DOC"),
        ]
    } catch {
        out["window_focus"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 5. Save As sheet: open on a saved document, detect, cancel, confirm recovery

    do {
        guard let doc = cleanup.first else { throw ObservationError.notReady("no saved fixture for Save As") }
        _ = await run(["action": "focus_window", "app": "TextEdit", "title": doc.token])
        try await Task.sleep(for: .milliseconds(400))
        let before = bytes(doc.file)
        let saveAs = await run(["action": "menu", "app": "TextEdit", "path": "File > Save As…"])
        var dialog: String?
        var sheetSeen = false
        var end = Date().addingTimeInterval(7)
        while Date() < end {
            if let o = try? await AXEnvironment().observe(app: "TextEdit") {
                if let d = o.dialog { dialog = d.title; sheetSeen = true; break }
                if o.elements.contains(where: { $0.role.lowercased() == "textfield" && $0.label.lowercased().contains("save as") }) {
                    sheetSeen = true; dialog = "save as field"; break
                }
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        let escaped = await run(["action": "click", "app": "TextEdit", "target": "Cancel"])
        var recovered = false
        end = Date().addingTimeInterval(6)
        while Date() < end {
            if let o = try? await AXEnvironment().observe(app: "TextEdit"), o.dialog == nil,
               o.window.contains(doc.token) {
                recovered = true; break
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        let unchanged = bytes(doc.file) == before
        out["save_as"] = [
            "menu_status": saveAs.status.rawValue,
            "sheet_detected": sheetSeen,
            "dialog": dialog ?? "",
            "cancel_status": escaped.status.rawValue,
            "recovered_to_document": recovered,
            "document_unchanged_by_cancel": unchanged,
            "diagnostics": await diagnose("TextEdit"),
        ]
    } catch {
        out["save_as"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 6. Optional Stickies probe

    // Stickies may restore the user's existing notes when launched. Do not run
    // this persistence probe unless an explicit disposable test profile opts in.
    if !NativeMatrixSafety.includesStickiesPersistenceProbe(environment: ProcessInfo.processInfo.environment) {
        out["stickies"] = ["skipped": "Stickies persistence probe requires an explicit disposable-profile opt-in"]
    } else {
      do {
        if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "Stickies" }) {
            out["stickies"] = ["skipped": "Stickies was already running; its notes were left untouched"]
        } else {
            let app = try await AXEnvironment.ensureReady("Stickies", timeout: 15)
            _ = await run(["action": "key", "app": "Stickies", "keys": "cmd+n"])
            try await Task.sleep(for: .milliseconds(800))
            let marker = "Thozha sticky \(UUID().uuidString.prefix(6))"
            let obs = try await AXEnvironment().observe(app: "Stickies")
            let area = obs.elements.first { ["textarea", "textfield"].contains($0.role.lowercased()) }
            var typed = AgentToolResult(status: .notFound, summary: "no editable sticky")
            if let area {
                typed = await run(["action": "type", "app": "Stickies", "target": area.label, "text": marker])
            } else {
                typed = await run(["action": "type", "app": "Stickies", "text": marker])
            }
            try await Task.sleep(for: .milliseconds(700))
            let after = try await AXEnvironment().observe(app: "Stickies")
            let shown = after.elements.compactMap { $0.value }.joined()
            // Independent of AX: Stickies persists note text in its container database.
            let db = URL(fileURLWithPath: NSHomeDirectory() + "/Library/Containers/com.apple.Stickies/Data/Library/StickiesDatabase")
            let persisted = (try? Data(contentsOf: db)).map { data in
                data.range(of: Data(marker.utf8)) != nil
            } ?? false
            // Clear and close only the sticky this run created.
            _ = await run(["action": "key", "app": "Stickies", "keys": "cmd+a"])
            _ = await run(["action": "key", "app": "Stickies", "keys": "delete"])
            try await Task.sleep(for: .milliseconds(300))
            _ = await run(["action": "key", "app": "Stickies", "keys": "cmd+w"])
            out["stickies"] = [
                "type_status": typed.status.rawValue,
                "type_summary": typed.summary,
                "visible_value_contains_marker": shown.contains(marker),
                "persisted_in_database": persisted,
            ]
            _ = app.terminate()
        }
      } catch {
        out["stickies"] = ["error": Redactor.redact(String(describing: error))]
      }
    }

    out["cleanup"] = await closeFixtures()
    return out
}

private func matrixAppleScript(_ source: String) async throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
    process.arguments = ["-e", source]
    let pipe = Pipe(); process.standardOutput = pipe; process.standardError = Pipe()
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}
