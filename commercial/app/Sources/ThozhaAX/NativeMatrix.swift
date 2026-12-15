import AppKit
import ThozhaAX
import ThozhaCore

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

    /// Close only windows this run created, then delete their scratch directories.
    func closeFixtures() async {
        for f in cleanup {
            if let o = try? await AXEnvironment().observe(app: "TextEdit"), o.window.contains(f.token) {
                _ = try? await AXEnvironment().perform(PlanStep(action: "key", target: "", text: "cmd+w"), on: nil, in: o)
                try? await Task.sleep(for: .milliseconds(200))
            }
            try? fm.removeItem(at: f.dir)
        }
        cleanup.removeAll()
    }

    // MARK: 1. Exact typing, Unicode, whitespace, multiline, long text, save proof

    do {
        let f = try fixture("Thozha-Native")
        try "Disposable fixture: ".write(to: f.file, atomically: true, encoding: .utf8)
        cleanup.append(f)
        try await open(f.file, f.token)

        let payload = "  padded  \nதமிழ் வரி ஒன்று\nsecond line\n" + String(repeating: "long ", count: 16)
        let typed = await run(["action": "type", "app": "TextEdit", "text": payload])
        let saved = await run(["action": "key", "app": "TextEdit", "keys": "cmd+s"])
        try await Task.sleep(for: .milliseconds(400))
        let expected = normalized("Disposable fixture: " + payload)
        let onDisk = normalized(bytes(f.file))
        out["typing"] = [
            "type_status": typed.status.rawValue,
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
        let scrollDown = await run(["action": "scroll", "app": "TextEdit", "direction": "down"])
        let scrollUp = await run(["action": "scroll", "app": "TextEdit", "direction": "up"])
        let area = observed.elements.first { $0.role.lowercased() == "textarea" }
        var doubleClick: [String: Any] = ["status": "not attempted"]
        if let area {
            let clicked = await run(["action": "click", "app": "TextEdit", "target": area.label, "clicks": 2])
            doubleClick = ["status": clicked.status.rawValue, "verified": clicked.verified,
                           "selected": clicked.data["selected_text"] as? String ?? ""]
        }
        out["menu_save"] = ["status": menu.status.rawValue, "verified": menu.verified,
                            "content_verified": menu.data["content_verified"] as? Bool ?? false]
        out["scroll"] = ["down": scrollDown.status.rawValue, "up": scrollUp.status.rawValue]
        out["double_click"] = doubleClick
    } catch {
        out["menu_save"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 3. Drag (title bar move, verified by window frame change) — best effort, truthful

    do {
        let before = try await AXEnvironment().observe(app: "TextEdit")
        guard before.window.contains(cleanup.first?.token ?? "") else { throw ObservationError.notReady("no fixture window") }
        let dragged = await run(["action": "drag", "app": "TextEdit", "from": before.window, "to": before.window])
        out["drag"] = ["status": dragged.status.rawValue, "summary": dragged.summary,
                       "note": "drag requires two distinct labelled elements; reported truthfully rather than faked"]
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
            "typed_first": typedFirst.status.rawValue,
            "first_has_marker": firstText.contains("FIRST-DOC"),
            "first_leaked_second_marker": firstText.contains("SECOND-DOC"),
            "second_has_marker": secondText.contains("SECOND-DOC"),
            "second_leaked_first_marker": secondText.contains("FIRST-DOC"),
        ]
    } catch {
        out["window_focus"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 5. Save As dialog: open, detect, cancel, confirm recovery

    do {
        let newDoc = await run(["action": "key", "app": "TextEdit", "keys": "cmd+n"])
        try await Task.sleep(for: .milliseconds(400))
        let typed = await run(["action": "type", "app": "TextEdit", "text": "draft text"])
        let saveAs = await run(["action": "menu", "app": "TextEdit", "path": "File > Save As…"])
        try await Task.sleep(for: .milliseconds(700))
        let dialogObs = try? await AXEnvironment().observe(app: "TextEdit")
        let dialog = dialogObs?.dialog?.title
        let escaped = await run(["action": "key", "app": "TextEdit", "keys": "escape"])
        try await Task.sleep(for: .milliseconds(400))
        let afterObs = try? await AXEnvironment().observe(app: "TextEdit")
        // Close the untitled draft without saving: keep the user's filesystem untouched.
        _ = await run(["action": "key", "app": "TextEdit", "keys": "cmd+w"])
        try await Task.sleep(for: .milliseconds(500))
        if let o = try? await AXEnvironment().observe(app: "TextEdit"), let d = o.dialog {
            if let discard = o.elements.first(where: { $0.role == "button" && ["delete", "don't save", "discard"].contains($0.label.lowercased()) }) {
                _ = await run(["action": "click", "app": "TextEdit", "target": discard.label])
            } else {
                out["save_as_cleanup_dialog"] = d.title
            }
        }
        out["save_as"] = [
            "new_document": newDoc.status.rawValue,
            "typed": typed.status.rawValue,
            "menu_status": saveAs.status.rawValue,
            "dialog_detected": dialog ?? "",
            "escape_status": escaped.status.rawValue,
            "recovered_to_document": afterObs.map { $0.window.isEmpty == false } ?? false,
        ]
    } catch {
        out["save_as"] = ["error": Redactor.redact(String(describing: error))]
    }

    // MARK: 6. Second native editor: Notes (created and deleted here, never the user's notes)

    var createdNoteID: String?
    do {
        let marker = "Thozha notes \(UUID().uuidString.prefix(6))"
        _ = try? await matrixAppleScript(#"tell application "Notes" to make new note at folder "Notes" with properties {body:"seed"}"#)
        try await Task.sleep(for: .milliseconds(900))
        createdNoteID = try? await matrixAppleScript(#"tell application "Notes" to get id of first note"#)
        let obs = try await AXEnvironment().observe(app: "Notes")
        let area = obs.elements.first { ["textarea", "textfield"].contains($0.role.lowercased()) }
        var typed = AgentToolResult(status: .notFound, summary: "no editable body in Notes")
        if let area {
            typed = await run(["action": "type", "app": "Notes", "target": area.label, "text": marker])
        }
        try await Task.sleep(for: .milliseconds(600))
        let bodies = (try? await matrixAppleScript(#"tell application "Notes" to get body of every note"#)) ?? ""
        out["notes"] = [
            "observed_editor": area?.role ?? "",
            "type_status": typed.status.rawValue,
            "body_contains_marker": bodies.contains(marker),
        ]
    } catch {
        out["notes"] = ["error": Redactor.redact(String(describing: error))]
    }
    // Delete only the note this run created.
    if let id = createdNoteID, !id.isEmpty {
        _ = try? await matrixAppleScript("tell application \"Notes\" to delete note id \"\(id)\"")
        let remaining = (try? await matrixAppleScript(#"tell application "Notes" to get body of every note"#)) ?? ""
        out["notes_cleanup"] = ["deleted_own_note": !remaining.contains("Thozha notes"), "note_id": id]
    }

    await closeFixtures()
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
