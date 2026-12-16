import AVFoundation
import AppKit
import ApplicationServices
import Vision
import ThozhaCore
import ThozhaAX

private struct FixtureObjectivePlanner: ObjectivePlanner {
    let value: Plan
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan { value }
}

private struct FirefoxIsolationError: Error, CustomStringConvertible {
    var description: String { "Firefox did not remain in the isolated disposable profile; no browser window was observed" }
}

private struct FirefoxTermsAcceptanceRequired: Error {}

private final class DiagnosticBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [[String: Any]] = []
    func append(_ row: [String: Any]) { lock.lock(); rows.append(row); lock.unlock() }
    var snapshot: [[String: Any]] { lock.lock(); defer { lock.unlock() }; return rows }
}

/// Installed-app acceptance (`ThozhaPreview --selftest voice`). Runs inside the
/// real Preview bundle so it uses Preview's own Keychain credential — the key is
/// never read by another process, printed or written to the report.
///
/// Speech input is synthetic (macOS system voices rendered to 16 kHz PCM, the
/// exact format the microphone path sends). This proves the pipeline, not
/// accuracy with the owner's real voice. Delegated actions are recorded, never executed.
@MainActor
enum SelfTest {
    /// Exercises the real bundled AppModel and stores with disposable data and
    /// in-memory secrets. It never connects a provider or opens the microphone.
    static func offline(model: AppModel) {
        let id = model.currentID
        let marker = "offline fixture \(UUID().uuidString)"
        let appended = model.conversations.append(Message(role: .user, text: marker), to: id)
        let reloaded = ConversationStore(paths: model.paths).get(id)?.messages.contains { $0.text == marker } == true
        let task = model.tasks.create(objective: "offline fixture", role: "test", conversation: id)
        model.tasks.setState(task.id, .done, result: "fixture")
        let taskReloaded = TaskStore(paths: model.paths).get(task.id)?.state == .done
        let helper = PointerBridge.shared.available
        let ok = appended && reloaded && taskReloaded && helper && model.tasks.persistenceFailure == nil
        let result: [String: Any] = ["kind": "bundled offline AppModel smoke", "conversation_reload": reloaded,
                                     "task_reload": taskReloaded, "pointer_bundled": helper, "passed": ok]
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        exit(ok ? 0 : 1)
    }
    /// Uses the real workspace and Island windows, with no provider, microphone or user data.
    static func uiLifecycle(model: AppModel, window: NSWindow, island: IslandController?) async {
        let original = model.currentID
        model.newConversation()
        let second = model.currentID
        let cycles = 20
        let delegate = NSApp.delegate as? AppDelegate
        let regularActivation = NSApp.activationPolicy() == .regular
        let closeKeepsAppRunning = delegate?.applicationShouldTerminateAfterLastWindowClosed(NSApp) == false
        var healthy = window.isVisible && island?.isVisible == true && second != original
            && regularActivation && closeKeepsAppRunning
        var islandExpandCollapse = false
        var visualSnapshots: [String: String] = [:]
        let visualRoot = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-island-visual-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: visualRoot, withIntermediateDirectories: true)
        func capture(_ name: String) {
            guard let island else { return }
            let url = visualRoot.appendingPathComponent("\(name).png")
            if island.captureContentPNG(to: url) { visualSnapshots[name] = url.path }
        }
        if let island {
            let bleed = island.geo.glowBleed
            model.levels.update(mic: 0, play: 0)
            try? await Task.sleep(for: .milliseconds(180))
            capture("idle-collapsed")
            island.geo.pinned = true
            try? await Task.sleep(for: .milliseconds(300))
            let expanded = island.geo.panelFrame
            let expandedCorrectly = abs(expanded.width - (IslandGeometry.expanded.width + 2 * bleed)) < 1
                && abs(expanded.height - (IslandGeometry.expanded.height + 2 * bleed)) < 1
            capture("expanded")
            island.geo.pinned = false
            try? await Task.sleep(for: .milliseconds(300))
            let collapsed = island.geo.panelFrame
            let collapsedCorrectly = abs(collapsed.width - (island.geo.notch.width + 2 * bleed)) < 1
                && abs(collapsed.height - (island.geo.notch.height + 2 * bleed)) < 1
            islandExpandCollapse = expandedCorrectly && collapsedCorrectly
            healthy = healthy && islandExpandCollapse
            model.busy = true
            try? await Task.sleep(for: .milliseconds(350))
            capture("thinking-collapsed")
            model.busy = false
            let task = model.tasks.create(objective: "Visual acceptance fixture", role: "verification",
                                          conversation: model.currentID)
            model.tasks.setState(task.id, .running)
            model.refresh()
            try? await Task.sleep(for: .milliseconds(350))
            capture("working-collapsed")
            let secondTask = model.tasks.create(objective: "Second visual acceptance fixture", role: "development",
                                                conversation: model.currentID)
            model.tasks.setState(secondTask.id, .running)
            model.refresh()
            try? await Task.sleep(for: .milliseconds(200))
            capture("multiple-tasks-collapsed")
            model.tasks.setState(task.id, .done, result: "Visual acceptance fixture complete")
            model.tasks.setState(secondTask.id, .done, result: "Second visual acceptance fixture complete")
            model.refresh()
            try? await Task.sleep(for: .milliseconds(180))
            capture("completion-collapsed")
            let cancelledTask = model.tasks.create(objective: "Cancelled visual acceptance fixture", role: "verification",
                                                  conversation: model.currentID)
            model.tasks.setState(cancelledTask.id, .cancelled, result: "Cancelled synthetic visual fixture")
            model.refresh()
            try? await Task.sleep(for: .milliseconds(180))
            capture("cancelled-collapsed")
            let failedTask = model.tasks.create(objective: "Failed visual acceptance fixture", role: "verification",
                                                conversation: model.currentID)
            model.tasks.setState(failedTask.id, .failed, result: "Failed synthetic visual fixture")
            model.refresh()
            try? await Task.sleep(for: .milliseconds(180))
            capture("failure-collapsed")
            let approvalTask = model.tasks.create(objective: "Approval visual fixture", role: "computer",
                                                  conversation: model.currentID)
            model.tasks.setState(approvalTask.id, .awaitingApproval, result: "Awaiting user approval")
            model.refresh()
            try? await Task.sleep(for: .milliseconds(180))
            capture("approval-collapsed")
            model.tasks.setState(approvalTask.id, .cancelled, result: "Synthetic approval fixture closed")
            model.refresh()
            model.levels.update(mic: 0.25, play: 0.12)
            try? await Task.sleep(for: .milliseconds(120))
            capture("synthetic-audio-reactive")
            model.levels.update(mic: 0, play: 0)
        }
        for i in 0..<cycles {
            model.select(i.isMultiple(of: 2) ? original : second)
            NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
            // Drive the normal view subscription at 30 Hz, without claiming microphone or speaker evidence.
            for step in 0..<4 {
                model.levels.update(mic: step.isMultiple(of: 2) ? 0.15 : 0.02, play: step.isMultiple(of: 2) ? 0 : 0.1)
                try? await Task.sleep(for: .milliseconds(33))
            }
            healthy = healthy && island?.isVisible == true && island?.rebuildCount == i + 1
        }
        // Exercise Preview's actual helper launch and IPC against a safe point in its fixture window.
        let midpoint = window.frame
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let x = midpoint.midX, y = top - midpoint.midY
        let pointer = PointerBridge.shared
        pointer.point(at: [x - 20, y - 20, 40, 40], mode: .show, title: "Fixture", text: "Pointer IPC check")
        var arrived = false
        for _ in 0..<40 {
            let event = pointer.lastEvent
            if event["event"] as? String == "arrived", let px = event["x"] as? Double, let py = event["y"] as? Double,
               hypot(px - x, py - y) < 2 { arrived = true; break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        pointer.hide()
        let helperStopped = pointer.stop()
        healthy = healthy && arrived && helperStopped

        // Closing the workspace keeps the non-activating Island alive. A Dock
        // reopen must restore the same window, including from its minimized state.
        window.close()
        try? await Task.sleep(for: .milliseconds(100))
        let islandSurvivesClose = !window.isVisible && island?.isVisible == true
        let closeReopenHandled = delegate?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false) ?? false
        try? await Task.sleep(for: .milliseconds(100))
        let closeReopened = closeReopenHandled && window.isVisible && !window.isMiniaturized
        window.miniaturize(nil)
        try? await Task.sleep(for: .milliseconds(100))
        let didMinimize = window.isMiniaturized
        let minimizeReopenHandled = delegate?.applicationShouldHandleReopen(NSApp, hasVisibleWindows: false) ?? false
        try? await Task.sleep(for: .milliseconds(100))
        let minimizeRestored = minimizeReopenHandled && window.isVisible && !window.isMiniaturized
        healthy = healthy && islandSurvivesClose && closeReopened && didMinimize && minimizeRestored
        island?.stop()
        NotificationCenter.default.post(name: NSApplication.didChangeScreenParametersNotification, object: nil)
        try? await Task.sleep(for: .milliseconds(50))
        let rebuilt = island?.rebuildCount ?? 0
        healthy = healthy && rebuilt == cycles && island?.isVisible == false && model.currentID == second
        let reportURL = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-island-visual-report.json")
        let visualReport: [String: Any] = ["passed": healthy, "expandCollapse": islandExpandCollapse,
                                           "activationRegular": regularActivation, "closeKeepsIsland": islandSurvivesClose,
                                           "reopen": closeReopened, "minimizeRestore": didMinimize && minimizeRestored,
                                           "helperStopped": helperStopped, "rebuilds": rebuilt,
                                           "snapshots": visualSnapshots, "snapshotDirectory": visualRoot.path]
        if let data = try? JSONSerialization.data(withJSONObject: visualReport, options: [.sortedKeys]) {
            try? data.write(to: reportURL, options: .atomic)
        }
        let snapshots = visualSnapshots.keys.sorted().map { "\($0)=\(visualSnapshots[$0]!)" }.joined(separator: ",")
        print("UI lifecycle fixture: passed=\(healthy) island_expand_collapse=\(islandExpandCollapse) activation_regular=\(regularActivation) close_kept_island=\(islandSurvivesClose) reopen=\(closeReopened) minimize_restore=\(didMinimize && minimizeRestored) helper_stopped=\(helperStopped) rebuilds=\(rebuilt) level_updates=\(cycles * 4) pointer_arrived=\(arrived) isolated_panel_snapshots=\(snapshots) synthetic=true")
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        if !healthy { exit(1) }
        NSApp.terminate(nil)
    }

    /// Real Safari dispatch via the workspace model. Uses a new browser tab and
    /// disposable Preview state; no provider, credentials, or microphone.
    static func browserIntegration(model: AppModel) async {
        let text = "Open a new tab in Safari and go to YouTube"
        let started = ContinuousClock.now
        model.runLocalAction(.openURL(URL(string: "https://www.youtube.com/")!, browser: "Safari", newTab: true),
                             text: text, conversation: model.currentID)
        let deadline = started + .seconds(120)
        while ContinuousClock.now < deadline {
            if let task = model.tasks.all.first, task.state.isTerminal {
                print("browser integration: \(task.state.rawValue) · \(task.result ?? "no result")")
                fflush(stdout)
                try? FileManager.default.removeItem(at: model.paths.root)
                if task.state != .done { exit(1) }
                NSApp.terminate(nil)
                return
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        print("browser integration: timed out waiting for Safari or macOS Automation approval")
        fflush(stdout)
        exit(1)
    }

    static func stream(model: AppModel) async {
        var rows: [[String: Any]] = []
        let sp = GeminiProvider(secrets: model.secrets)
        for effort in ["minimal", "low", "minimal", "low"] {
            let s0 = Date(); let fb = FirstBox(); let n = ChunkBox()
            var rep: ModelReply?; var err = ""
            do { rep = try await sp.stream(system: "Reply in three sentences.", user: "Describe a lighthouse at night.", effort: effort) { _ in fb.mark(s0); n.inc() } }
            catch { err = Redactor.redact("\(error)") }
            rows.append(["error": String(err.prefix(300)), "health": Redactor.redact(String(describing: ProviderHealth.shared.snapshot("Gemini")).prefix(400).description), "effort": effort, "first_token_ms": fb.ms, "total_ms": Int(Date().timeIntervalSince(s0) * 1000),
                         "chunks": n.n, "ok": rep != nil])
        }
        let url = model.paths.root.appendingPathComponent("selftest-stream.json")
        if let d = try? JSONSerialization.data(withJSONObject: ["model": GeminiProvider.defaultModel, "runs": rows], options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
        NSApp.terminate(nil)
    }

    /// User-assisted probe through the production mic, socket and playback paths.
    /// No system voice is played and no transcripts or raw audio enter the report.
    static func mic(model: AppModel) async {
        let prompt = NSAlert()
        prompt.messageText = "Test Thozha’s microphone"
        prompt.informativeText = "After starting, wait for the voice indicator, then ask a short question. Speak only disposable test phrases: Gemini receives the audio and this Preview conversation saves transcriptions as usual. The test report contains counters only."
        prompt.addButton(withTitle: "Start microphone test")
        prompt.addButton(withTitle: "Cancel")
        guard prompt.runModal() == .alertFirstButtonReturn else { NSApp.terminate(nil); return }
        let previous = model.currentID
        model.newConversation()
        model.startVoice()
        for _ in 0..<150 where model.voiceOn && model.voice.snapshot().playedBuffers == 0 {
            try? await Task.sleep(for: .milliseconds(200))
        }
        let st = model.voice.snapshot(), wire = model.live?.transportStats
        let r: [String: Any] = ["kind": "user-assisted production microphone probe",
            "status": model.voiceStatus, "buffers_captured": st.buffers, "input_channels": st.inChannels,
            "input_rate": st.inRate, "websocket_writes": wire?.writtenChunks ?? 0,
            "websocket_bytes": wire?.writtenBytes ?? 0, "native_audio_received_bytes": wire?.nativeAudioBytes ?? 0,
            "played_buffers": st.playedBuffers, "transcription_to_first_audio_ms": model.firstNativeAudioMS ?? -1]
        model.stopVoice(); model.select(previous)
        write(r, model, "selftest-mic.json")
        NSApp.terminate(nil)
    }

    /// Signed-app regression for the three dc6d92a human-acceptance failures, through the same
    /// production functions the Gemini Live tools call. Disposable fixtures only: a local HTML page
    /// in Safari (no work browser) with unfamiliar controls, including a canvas control that only
    /// visual grounding can find. Report holds outcomes, not screen contents.
    static func failures(model: AppModel) async {
        var r: [String: Any] = ["kind": "signed-app failure regression (fixtures)", "started": ISO8601DateFormatter().string(from: Date())]
        let previous = model.currentID
        model.newConversation()
        let conv = model.currentID
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-fixture-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let page = dir.appendingPathComponent("fixture.html")
        let html = """
        <!doctype html><title>Fixture start</title><body style="font:20px -apple-system;padding:40px">
        <h1>Thozha click fixture</h1>
        <button onclick="document.title='Fixture lantern pressed'">Blue Lantern</button>
        <button onclick="document.title='Fixture harbor pressed'">Quiet Harbor</button>
        <p><a href="#" onclick="document.title='Fixture meadow link';return false">Open meadow notes</a></p>
        <canvas id=c width=260 height=70 style="border:1px solid #888"></canvas>
        <script>const c=document.getElementById('c'),x=c.getContext('2d');x.fillStyle='#2a6';x.fillRect(0,0,260,70);
        x.fillStyle='#fff';x.font='28px sans-serif';x.fillText('Orbit Seven',40,45);
        c.onclick=()=>document.title='Fixture orbit pressed';</script>
        <div style="height:2600px"></div><button onclick="document.title='Fixture compass pressed'">Hidden Compass</button></body>
        """
        try? html.write(to: page, atomically: true, encoding: .utf8)
        // 1. Gemini text call with minimal effort (previously HTTP 400) and screen description of the fixture.
        let t0 = Date()
        do { _ = try await GeminiProvider(secrets: model.secrets).complete(system: "Reply OK", user: "ping", effort: "minimal"); r["minimal_effort_call"] = ["ok": true, "ms": Int(Date().timeIntervalSince(t0) * 1000)] }
        catch { r["minimal_effort_call"] = ["ok": false, "error": Redactor.redact("\(error)").prefix(200).description] }
        // Latency investigation (the ~48 s request): repeat identical calls and vary thinking effort
        // to separate connection setup, model latency and the forced Gemini-3 thinking budget.
        var lat: [[String: Any]] = []
        for (i, eff) in ["minimal", "minimal", "minimal", "low", "medium"].enumerated() {
            let s0 = Date()
            do { _ = try await GeminiProvider(secrets: model.secrets).complete(system: "Reply OK", user: "ping \(i)", effort: eff)
                 lat.append(["effort": eff, "ms": Int(Date().timeIntervalSince(s0) * 1000), "ok": true]) }
            catch { lat.append(["effort": eff, "ms": Int(Date().timeIntervalSince(s0) * 1000), "ok": false, "error": Redactor.redact("\(error)").prefix(120).description]) }
        }
        r["gemini_latency"] = ["model": GeminiProvider.defaultModel, "calls": lat]
        let safari = URL(fileURLWithPath: "/Applications/Safari.app")
        let cfg = NSWorkspace.OpenConfiguration(); cfg.activates = true
        _ = try? await NSWorkspace.shared.open([page], withApplicationAt: safari, configuration: cfg)
        try? await Task.sleep(for: .seconds(2))
        NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.Safari").first?.activate()
        try? await Task.sleep(for: .seconds(1))
        r["front_app_at_capture"] = NSWorkspace.shared.frontmostApplication?.localizedName ?? ""
        let d1 = await model.lookAtScreen("Name the buttons in this window.", conversation: conv)
        let desc = d1["description"] as? String ?? ""
        r["describe_screen"] = ["status": d1["status"] ?? "", "error": d1["error"] ?? "", "ms": d1["ms"] ?? -1,
                                "capture_scope": d1["capture_scope"] ?? "", "mentions_fixture_button": desc.localizedCaseInsensitiveContains("lantern")]
        // 3. Clicks: AX button, AX link, canvas (visual), ambiguous refusal, show-only.
        var clicks: [[String: Any]] = []
        for (target, expect) in [("Quiet Harbor", "harbor"), ("Open meadow notes", "meadow"), ("Blue Lantern", "lantern"), ("Orbit Seven", "orbit"), ("Hidden Compass", "compass")] {
            let t0c = Date()
            // Synthetic user request (this is a signed-app handler test, not voice acceptance).
            let res = await model.clickControl(target, app: "Safari", showOnly: false, conversation: conv, userUtterance: "click \(target)")
            let title = (try? BrowserController(app: "Safari").current()?.title) ?? ""
            // An escalated click continues as a background objective holding desktop input: wait for it.
            if (res["status"] as? String) == "running", let id = res["task_id"] as? String {
                for _ in 0..<120 where model.tasks.get(id)?.state.isTerminal != true { try? await Task.sleep(for: .milliseconds(500)) }
                PointerBridge.shared.hide()
            }
            let fin = (res["task_id"] as? String).flatMap { model.tasks.get($0) }
            clicks.append(["events": (fin?.events ?? []).suffix(6).map { "\($0.kind): \($0.detail.prefix(140))" }, "target": target, "final_state": fin?.state.rawValue ?? "", "final_result": String((fin?.result ?? "").prefix(200)), "status": res["status"] ?? "", "result": res["result"] ?? res["error"] ?? "", "strategies": res["strategies"] ?? [],
                           "ms": Int(Date().timeIntervalSince(t0c) * 1000), "page_title_confirms": title.lowercased().contains(expect)])
            try? await Task.sleep(for: .milliseconds(400))
        }
        let show = await model.clickControl("Quiet Harbor", app: "Safari", showOnly: true, conversation: conv)
        clicks.append(["target": "Quiet Harbor (show only)", "status": show["status"] ?? "", "pointer_available": PointerBridge.shared.available])
        r["clicks"] = clicks
        // Visual grounding must NOT run when the user's request didn't ask for this target.
        let noAuth = await model.clickControl("Orbit Seven", app: "Safari", showOnly: false, conversation: conv, userUtterance: "what's the weather like")
        if let id = noAuth["task_id"] as? String {   // escalated planner run holds input: let it finish
            for _ in 0..<120 where model.tasks.get(id)?.state.isTerminal != true { try? await Task.sleep(for: .milliseconds(500)) }
            r["visual_without_user_request_final"] = String((model.tasks.get(id)?.result ?? "").prefix(200))
        }
        r["visual_without_user_request"] = ["status": noAuth["status"] ?? "", "strategies": noAuth["strategies"] ?? [], "result": noAuth["result"] ?? noAuth["error"] ?? ""]
        // Competing desktop objectives: a second input owner is refused while the first holds the lock.
        _ = DesktopInputLock.shared.acquire("selftest-holder")
        let busy = await model.clickControl("Quiet Harbor", app: "Safari", showOnly: false, conversation: conv, userUtterance: "click Quiet Harbor")
        DesktopInputLock.shared.release("selftest-holder")
        r["competing_objective"] = ["status": busy["status"] ?? "", "owner": busy["owner"] ?? ""]
        // Ambiguity: "Fixture" matches nothing uniquely → refuse rather than guess.
        let amb = await model.clickControl("Fixture", app: "Safari", showOnly: false, conversation: conv, userUtterance: "click Fixture")
        if let id = amb["task_id"] as? String {
            for _ in 0..<120 where model.tasks.get(id)?.state.isTerminal != true { try? await Task.sleep(for: .milliseconds(500)) }
            r["ambiguous_final"] = String((model.tasks.get(id)?.result ?? "").prefix(200))
        }
        r["ambiguous"] = ["status": amb["status"] ?? "", "result": amb["result"] ?? amb["error"] ?? ""]
        // 2. Tab switching through the Live `browser` tool with model-style references.
        let bc = BrowserController(app: "Safari")
        _ = try? bc.open(URL(string: "https://example.com/")!, newTab: true)
        _ = try? bc.open(URL(string: "https://www.wikipedia.org/")!, newTab: true)
        try? await Task.sleep(for: .seconds(2))
        var tabs: [[String: Any]] = []
        for (q, want) in [("Example Domain in Safari", "example.com"), ("wikipedia", "wikipedia.org"), ("the example.com tab", "example.com")] {
            let res = await model.browserTool(["action": "focus_tab", "query": q, "browser": "Safari"], conversation: conv)
            let cur = (try? bc.current()?.url) ?? ""
            tabs.append(["query": q, "status": res["status"] ?? "", "result": res["result"] ?? res["error"] ?? "", "active_confirms": cur.contains(want)])
        }
        r["focus_tab"] = tabs
        r["finished"] = ISO8601DateFormatter().string(from: Date())
        model.select(previous)
        write(r, model, "selftest-failures.json")
        NSApp.terminate(nil)
    }

    /// Signed-app native folder acceptance through the production typed/voice local path
    /// (`runLocal`, the same function `dispatch` and the click tool's native redirect use).
    /// Disposable Desktop folders only; their contents are never listed or read.
    static func folders(model: AppModel) async {
        var r: [String: Any] = ["kind": "signed-app native folder acceptance (disposable fixtures; typed path, not voice)",
                                "started": ISO8601DateFormatter().string(from: Date()),
                                "screen_recording_granted": CGPreflightScreenCaptureAccess()]
        let previous = model.currentID
        model.newConversation(); let conv = model.currentID
        let desk = NSHomeDirectory() + "/Desktop"
        let tag = String(UUID().uuidString.prefix(4)).lowercased()
        let names = ["450-thz-fixture-\(tag)", "Thz Fixture \(tag) Spaces", "தோழா-fixture-\(tag)"]
        for n in names { try? FileManager.default.createDirectory(atPath: desk + "/" + n, withIntermediateDirectories: true) }
        try? FileManager.default.createDirectory(atPath: desk + "/thz-dup-\(tag)", withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: NSHomeDirectory() + "/Documents/thz-dup-\(tag)", withIntermediateDirectories: true)
        let cases: [(String, String?)] = [
            ("open the folder named \(names[0]) on my Desktop", desk + "/" + names[0]),
            ("open the \(names[1]) folder on my desktop", desk + "/" + names[1]),
            ("open the folder named \(names[2]) on my Desktop", desk + "/" + names[2]),
            ("open downloads", NSHomeDirectory() + "/Downloads"),
            ("open that folder again", NSHomeDirectory() + "/Downloads"),
            ("open the folder named thz-missing-\(tag) on my Desktop", nil),
            ("open the folder thz-dup-\(tag)", nil),
            ("Desktop la \(names[0]) folder open pannu", desk + "/" + names[0]),
            ("டெஸ்க்டாப்பில் \(names[1]) ஃபோல்டரைத் திற", desk + "/" + names[1]),
            ("open the folder named \(names[0])/inner on my Desktop", desk + "/" + names[0] + "/inner"),
        ]
        try? FileManager.default.createDirectory(atPath: desk + "/" + names[0] + "/inner", withIntermediateDirectories: true)
        var out: [[String: Any]] = []
        for (utter, want) in cases {
            let t0 = Date()
            let handled = model.runLocal(utter, conversation: conv)
            let all: [TaskRecord] = model.tasks.all
            let id: String? = all.filter { $0.conversationID == conv }.last?.id
            var fin: TaskRecord? = nil
            for _ in 0..<60 {
                if let i = id { fin = model.tasks.get(i) }
                if fin?.state.isTerminal == true { break }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let front = AppModel.finderFrontTarget()
            let confirms = want.map { w in front.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path == URL(fileURLWithPath: w).resolvingSymlinksInPath().path } ?? false }
            out.append(["utterance": utter.replacingOccurrences(of: tag, with: "<tag>"), "handled_natively": handled,
                        "state": fin?.state.rawValue ?? "", "result": String((fin?.result ?? "").replacingOccurrences(of: tag, with: "<tag>").prefix(220)),
                        "independent_finder_check": confirms as Any? ?? "n/a (expected failure/ambiguity)", "ms": Int(Date().timeIntervalSince(t0) * 1000)])
        }
        r["cases"] = out
        for n in names + ["thz-dup-\(tag)"] { try? FileManager.default.removeItem(atPath: desk + "/" + n) }
        try? FileManager.default.removeItem(atPath: NSHomeDirectory() + "/Documents/thz-dup-\(tag)")
        r["finished"] = ISO8601DateFormatter().string(from: Date())
        model.select(previous)
        write(r, model, "selftest-folders.json")
        NSApp.terminate(nil)
    }

    /// Runtime privacy probe for a standard TextEdit file picker. It may open the
    /// picker using the generic File > Open menu, but never selects a file, prints
    /// labels/paths, or sends a provider request. A picker opened by this probe receives Cancel.
    static func nativeFilePanelPrivacy(model: AppModel) async {
        func finish(_ status: String, _ result: [String: Any] = [:]) -> Never {
            var report: [String: Any] = ["kind": "native file-panel privacy probe", "status": status,
                                         "provider_requests": 0, "content_logged": false]
            result.forEach { report[$0.key] = $0.value }
            if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
               let text = String(data: data, encoding: .utf8) {
                print(text)
                let argumentPath = CommandLine.arguments.first(where: { $0.hasPrefix("--privacy-report=") })
                    .map { String($0.dropFirst("--privacy-report=".count)) }
                let path = argumentPath ?? ProcessInfo.processInfo.environment["THOZHA_NATIVE_PRIVACY_REPORT"]
                if let path,
                   path.hasPrefix("/private/tmp/Thozha-panel-privacy-probe-"),
                   !FileManager.default.fileExists(atPath: path) {
                    _ = FileManager.default.createFile(atPath: path, contents: data, attributes: [.posixPermissions: 0o600])
                }
            }
            try? FileManager.default.removeItem(at: model.paths.root)
            fflush(stdout)
            exit(status == "failed" ? 1 : 0)
        }
        guard AXEnvironment.trusted else { finish("skipped", ["reason": "accessibility_not_granted"]) }
        guard NSWorkspace.shared.runningApplications.contains(where: {
            $0.bundleIdentifier == "com.apple.TextEdit" && !$0.isTerminated
        }) else { finish("skipped", ["reason": "textedit_not_running"]) }
        let environment = AXEnvironment()
        guard var observation = try? await environment.observe(app: "TextEdit") else {
            finish("failed", ["reason": "native_observation_failed"])
        }
        func filePanelVisible(_ value: Observation) -> Bool {
            ["Open", "Save", "Save As"].contains { value.window.localizedCaseInsensitiveCompare($0) == .orderedSame }
                || value.dialog?.title == "File selection dialog"
        }
        var openedByProbe = false
        if !filePanelVisible(observation) {
            let openMenu = observation.menus.keys.first { path in
                let parts = path.components(separatedBy: " > ").map { $0.trimmingCharacters(in: .whitespaces) }
                return parts.count == 2 && parts[0].caseInsensitiveCompare("File") == .orderedSame
                    && parts[1].lowercased().hasPrefix("open") && !parts[1].lowercased().contains("recent")
            }
            guard let openMenu else { finish("skipped", ["reason": "open_menu_unavailable"]) }
            let opened = (try? await environment.perform(PlanStep(action: "menu", target: openMenu), on: nil, in: observation)) ?? false
            guard opened else { finish("failed", ["reason": "picker_open_action_rejected"]) }
            openedByProbe = true
            var refreshed: Observation?
            for _ in 0..<15 {
                try? await Task.sleep(for: .milliseconds(100))
                if let current = try? await environment.observe(app: "TextEdit"), filePanelVisible(current) {
                    refreshed = current; break
                }
            }
            guard let refreshed else { finish("failed", ["reason": "picker_did_not_appear"]) }
            observation = refreshed
        }
        let privateListRoles: Set<String> = ["row", "cell", "listitem", "outline", "table", "browser", "list", "statictext"]
        let privateListExposed = observation.elements.contains { privateListRoles.contains($0.role.lowercased()) }
        let filePanelTextFields = observation.elements.filter { $0.role.lowercased() == "textfield" }
        let safeFileNameTargetAvailable = filePanelTextFields.contains { $0.label == "file name field" }
        let filePanelFieldValuesSuppressed = filePanelTextFields.allSatisfy { $0.value == nil }
        let recentMenuExposed = observation.menus.keys.contains { path in
            path.lowercased().components(separatedBy: " > ").contains { ["open recent", "recent documents", "recent files", "recent items"].contains($0) }
        }
        let hasSafeAction = observation.elements.contains { element in
            guard element.role.lowercased() == "button" else { return false }
            let label = element.label.lowercased()
            return label.contains("new document") || label == "cancel" || label == "open" || label == "save"
        }
        var cancelDispatched = !openedByProbe
        if openedByProbe {
            if let cancel = observation.elements.first(where: { $0.role.lowercased() == "button" && $0.label.caseInsensitiveCompare("Cancel") == .orderedSame }) {
                cancelDispatched = (try? await environment.perform(PlanStep(action: "press", target: "button \"Cancel\""), on: cancel, in: observation)) ?? false
            }
        }
        let passed = !privateListExposed && !recentMenuExposed && observation.documentPath == nil
            && filePanelFieldValuesSuppressed && hasSafeAction && cancelDispatched
        finish(passed ? "passed" : "failed", ["file_list_roles_exposed": privateListExposed,
                                               "recent_file_menus_exposed": recentMenuExposed,
                                               "document_path_exposed": observation.documentPath != nil,
                                               "safe_file_name_target_available": safeFileNameTargetAvailable,
                                               "file_panel_field_values_suppressed": filePanelFieldValuesSuppressed,
                                               "safe_panel_action_available": hasSafeAction,
                                               "probe_cancel_dispatched": cancelDispatched])
    }

    static func run(model: AppModel) async {
        if CommandLine.arguments.contains("stream-failure") { streamFailure(model: model); return }
        if CommandLine.arguments.contains("audio-output-setup") { audioOutputSetup(model: model); return }
        if CommandLine.arguments.contains("audio-full-duplex-preflight") { await audioFullDuplexPreflight(model: model); return }
        if CommandLine.arguments.contains("speaker-test-tone") { await speakerTestTone(model: model); return }
        if CommandLine.arguments.contains("permission-probe") { permissionProbe(model: model); return }
        if CommandLine.arguments.contains("request-microphone") { await requestMicrophone(model: model); return }
        if CommandLine.arguments.contains("microphone-probe") { await microphoneProbe(model: model); return }
        if CommandLine.arguments.contains("request-accessibility") { requestAccessibilityGrant(); return }
        if CommandLine.arguments.contains("setup-onboarding-checks") { await setupOnboardingChecks(model: model); return }
        if CommandLine.arguments.contains("visual-capture-probe") { await visualCaptureProbe(model: model); return }
        if CommandLine.arguments.contains("computer-tool-textedit") { await computerToolTextEditFixture(model: model); return }
        if CommandLine.arguments.contains("native-file-panel-privacy") { await nativeFilePanelPrivacy(model: model); return }
        if CommandLine.arguments.contains("native-dia-fixture") { await NativeDiaFixture.run(model: model); return }
        if CommandLine.arguments.contains("native-dia-fixture") { await NativeDiaFixture.run(model: model); return }
        if CommandLine.arguments.contains("native-matrix") {
            let result = await runNativeMatrix()
            if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys, .prettyPrinted]),
               let text = String(data: data, encoding: .utf8) { print(text) }
            fflush(stdout)
            try? FileManager.default.removeItem(at: model.paths.root)
            exit(0)
        }
        if CommandLine.arguments.contains("heldout") { await heldOutObjectives(model: model); return }
        if CommandLine.arguments.contains("native-firefox-fixture") { await nativeFirefoxFixture(model: model); return }
        if CommandLine.arguments.contains("sim-reliability") { await UserSimulationHarness.runReliabilityOnly(model: model); return }
        if CommandLine.arguments.contains("sim-unfamiliar") { await UserSimulationHarness.runUnfamiliarOnly(model: model); return }
        if CommandLine.arguments.contains("sim") { await UserSimulationHarness.run(model: model); return }
        if CommandLine.arguments.contains("delivery") { await delivery(model: model); return }
        if CommandLine.arguments.contains("folders") { await folders(model: model); return }
        if CommandLine.arguments.contains("stream") { await stream(model: model); return }
        if CommandLine.arguments.contains("mic") { await mic(model: model); return }
        if CommandLine.arguments.contains("failures") { await failures(model: model); return }
        var r: [String: Any] = ["kind": "installed-app voice+agent selftest",
                                "speech_source": "synthetic macOS voices (not a human)",
                                "started": ISO8601DateFormatter().string(from: Date())]
        guard let key = await model.readCredential("gemini"), !key.isEmpty else {
            r["error"] = "no Gemini key in Preview Keychain"; write(r, model); NSApp.terminate(nil); return
        }
        r["reasoning_engine"] = model.providerName
        r["live_model"] = model.config.liveModel

        // Background agents via the user's selected engine, started first so voice overlaps them.
        let agentStart = Date()
        let ws = FileManager.default.temporaryDirectory.appendingPathComponent("thz-selftest-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: ws, withIntermediateDirectories: true)
        let sup = Supervisor(tasks: model.tasks, provider: model.provider, memory: model.memory)
        let conv = model.conversations.create(title: "Selftest (disposable)").id
        let agentTask = Task.detached { () -> String in
            await sup.run(objective: "Write a tiny Python file wordcount.py with a function count_words(text) and a short test file test_wordcount.py using unittest. Keep it minimal.",
                          conversation: conv, workspace: ws)
        }

        var turns: [[String: Any]] = []
        let probe = LiveProbe(key: key, model: model.config.liveModel, voice: model.config.voice,
                              system: Identity.block(name: model.assistantName) + "\nSpeak briefly. " + VoicePersona.instruction(model.config) +
                                " For operating apps, call delegate. To change your voice, call set_voice.")
        let setup = await probe.connect()
        r["live_setup_ms"] = setup ?? -1
        if setup != nil {
            let cases: [(String, String, String, Float)] = [
                ("english", "Samantha", "What is your name, and who developed you?", 1),
                ("tamil", "Vani", "உங்கள் பெயர் என்ன?", 1),
                ("tanglish_delegate", "Rishi", "Thozha, TextEdit la oru pudhu document open pannu", 1),
                ("voice_change", "Samantha", "Please switch to a feminine voice.", 1),
                ("quiet_speech", "Samantha", "What day comes after Monday?", 0.08),
            ]
            for (label, v, text, gain) in cases {
                var row = await probe.turn(pcm: speech(text, voice: v, gain: gain))
                row["case"] = label; row["spoken_text"] = text; row["gain"] = gain
                let running: [TaskRecord] = model.tasks.all.filter { (x: TaskRecord) in x.conversationID == conv && x.state.rawValue == "running" }
                row["agents_running"] = !running.isEmpty
                turns.append(row)
            }
            // Noise only: should not produce a model reply.
            var noise = await probe.turn(pcm: noisePCM(seconds: 3, amp: 0.02), wait: 6)
            noise["case"] = "noise_only"; turns.append(noise)
            // Barge-in: start a long answer, then speak over it.
            r["interruption"] = await probe.interruption(long: speech("Tell me a long story about the ocean, at least six sentences.", voice: "Samantha"),
                                                         barge: speech("Stop. What is two plus two?", voice: "Samantha"))
            // Session recovery: drop the socket, resume with the handle, check context survives.
            r["recovery"] = await probe.recover(question: speech("What was the first thing I asked you?", voice: "Samantha"))
            // Record measured Live usage into the real ledger. If the provider sent
            // nothing, book an estimate so real activity is never zero.
            let measured = probe.usage.measuredIn + probe.usage.measuredOut > 0
            if measured {
                model.ledger.recordLiveMeasured(tokensIn: probe.usage.measuredIn, tokensOut: probe.usage.measuredOut)
            } else {
                let estimate = LiveUsageEstimate.tokens(inputAudioSeconds: Double(probe.audio.count) / 32_000,
                                                        inputCharacters: probe.userText.count,
                                                        outputAudioSeconds: 0,
                                                        outputCharacters: probe.modelText.count)
                model.ledger.recordLiveEstimated(tokensIn: estimate.tokensIn, tokensOut: estimate.tokensOut)
            }
            r["live_usage"] = ["source": measured ? "measured" : "estimated",
                               "prompt_tokens": probe.usage.measuredIn,
                               "response_tokens": probe.usage.measuredOut,
                               "usage_events": probe.usageEvents]
            probe.close()
        }
        r["voice_turns"] = turns

        // Real playback path through the app's VoiceEngine.
        r["playback"] = await playbackCheck(model: model, pcm24k: probe.lastReplyAudio)

        // Streaming (Gemini text) — time to first token, real request.
        let s0 = Date(); let fb = FirstBox()
        let sp = GeminiProvider(secrets: model.secrets)
        if let rep = try? await sp.stream(system: "Reply in two sentences.", user: "Describe a lighthouse.", effort: "low", onDelta: { _ in
            fb.mark(s0) }) {
            r["streaming"] = ["first_token_ms": fb.ms, "total_ms": Int(Date().timeIntervalSince(s0) * 1000), "chars": rep.text.count]
        } else { r["streaming"] = "failed" }

        let parent = await agentTask.value
        let t = model.tasks.get(parent)
        let files = (try? FileManager.default.contentsOfDirectory(atPath: ws.path)) ?? []
        var testRun = "not run"
        if files.contains("test_wordcount.py") {
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            p.arguments = ["-m", "unittest", "-q"]; p.currentDirectoryURL = ws
            p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
            try? p.run(); p.waitUntilExit(); testRun = "exit \(p.terminationStatus)"
        }
        let children: [TaskRecord] = model.tasks.children(of: parent)
        let kids: [[String: String]] = children.map { (c: TaskRecord) in ["role": c.role, "state": c.state.rawValue] }
        let owned: Bool = children.allSatisfy { (c: TaskRecord) in c.conversationID == conv }
        var ag: [String: Any] = [:]
        ag["state"] = t?.state.rawValue ?? "?"; ag["ms"] = Int(Date().timeIntervalSince(agentStart) * 1000)
        ag["children"] = kids; ag["conversation_owned"] = owned; ag["artifacts"] = files.sorted(); ag["independent_unittest"] = testRun
        r["agents"] = ag
        try? FileManager.default.removeItem(at: ws)
        write(r, model)
        NSApp.terminate(nil)
    }

    /// Inject a failed streaming turn after a partial delta without making a provider request.
    static func streamFailure(model: AppModel) {
        let conversation = model.currentID
        model.streamingText = "partial provider response"
        model.recordRoutingFailure(ProviderError.rateLimited, conversation: conversation)
        let latest = model.conversations.get(conversation)?.messages.last
        let passed = model.streamingText == nil && latest?.text.contains("Not sent to a model:") == true
            && model.lastError?.contains("Rate limited") == true
        let report: [String: Any] = ["kind": "stream failure cleanup injection", "passed": passed,
                                     "partial_stream_cleared": model.streamingText == nil,
                                     "provider_requests": 0]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        exit(passed ? 0 : 1)
    }

    /// Starts the real playback-only graph on a non-default device when one exists.
    /// It queues no audio buffers and never opens the microphone or calls a provider.
    static func audioOutputSetup(model: AppModel) {
        let defaultID = AudioDevices.defaultID(input: false)
        let selected = defaultID.flatMap { defaultDevice in AudioDevices.list(input: false).first { $0.id != defaultDevice } }
        guard let selected else {
            print(#"{"kind":"audio output setup","status":"skipped","reason":"no distinguishable non-default output device"}"#)
            try? FileManager.default.removeItem(at: model.paths.root)
            exit(0)
        }
        let engine = VoiceEngine()
        engine.outputDeviceUID = selected.uid
        do {
            try engine.startPlayback()
            engine.stop()
            print(#"{"kind":"audio output setup","status":"passed","non_default_device_selected":true,"microphone_opened":false,"audio_buffers_scheduled":0,"provider_requests":0}"#)
            try? FileManager.default.removeItem(at: model.paths.root)
            exit(0)
        } catch {
            engine.stop()
            print(#"{"kind":"audio output setup","status":"failed","non_default_device_selected":true,"microphone_opened":false,"provider_requests":0,"error":"selected output setup failed"}"#)
            try? FileManager.default.removeItem(at: model.paths.root)
            exit(1)
        }
    }

    /// Offline setup preflight: no permission prompt, provider, transcript or
    /// persistent audio. A denied/not-determined microphone is an expected state.
    static func audioFullDuplexPreflight(model: AppModel) async {
        let result = await model.voice.preflightFullDuplex()
        var report: [String: Any] = [
            "kind": "full-duplex audio preflight",
            "provider_requests": 0,
            "audio_persisted": false,
        ]
        switch result {
        case .ready: report["status"] = "ready"
        case .permissionRequired: report["status"] = "permission_required"
        case .failed(let stage, let code, let message):
            report["status"] = "failed"; report["stage"] = stage; report["code"] = code
            report["message"] = String(message.prefix(200))
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        if case .failed = result { exit(1) }
        exit(0)
    }

    /// Plays a short quiet synthetic tone through the selected output only.
    static func speakerTestTone(model: AppModel) async {
        let result = await model.voice.playLocalTestTone()
        var report: [String: Any] = [
            "kind": "local speaker test tone",
            "provider_requests": 0,
            "microphone_opened": false,
        ]
        switch result {
        case .ready: report["status"] = "ready"
        case .permissionRequired: report["status"] = "permission_required"
        case .failed(let stage, let code, let message):
            report["status"] = "failed"; report["stage"] = stage; report["code"] = code
            report["message"] = String(message.prefix(200))
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        exit(result == .ready ? 0 : 1)
    }

    /// Read permission state without prompting or collecting screen/microphone data.
    static func permissionProbe(model: AppModel) {
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let report: [String: Any] = [
            "kind": "permission preflight",
            "screen_recording_granted": CGPreflightScreenCaptureAccess(),
            "accessibility_trusted": AXEnvironment.trusted,
            "microphone_authorized": mic == .authorized,
            "capture_attempted": false,
            "microphone_opened": false,
            "provider_requests": 0
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        exit(0)
    }

    /// The same microphone request the Repair Setup row performs, exposed for verification.
    /// macOS shows the system prompt; if access was denied earlier it returns immediately and
    /// the caller must enable the app in System Settings.
    static func requestMicrophone(model: AppModel) async {
        func label(_ s: AVAuthorizationStatus) -> String {
            switch s {
            case .authorized: "authorized"
            case .denied: "denied"
            case .restricted: "restricted"
            case .notDetermined: "not_determined"
            @unknown default: "unknown"
            }
        }
        let before = AVCaptureDevice.authorizationStatus(for: .audio)
        let granted: Bool = await withCheckedContinuation { c in
            AVCaptureDevice.requestAccess(for: .audio) { c.resume(returning: $0) }
        }
        let after = AVCaptureDevice.authorizationStatus(for: .audio)
        let report: [String: Any] = ["kind": "microphone permission request", "before": label(before),
                                     "after": label(after), "granted": granted,
                                     "bundle_id": Bundle.main.bundleIdentifier ?? "",
                                     "provider_requests": 0]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        exit(granted ? 0 : 3)
    }

    /// Records from the real input device for a few seconds through the production meter
    /// (the same path Repair Setup uses). Nothing is transmitted, saved or sent to a provider.
    static func microphoneProbe(model: AppModel) async {
        func label(_ s: AVAuthorizationStatus) -> String {
            switch s {
            case .authorized: "authorized"
            case .denied: "denied"
            case .restricted: "restricted"
            case .notDetermined: "not_determined"
            @unknown default: "unknown"
            }
        }
        var report: [String: Any] = ["kind": "microphone capture probe", "provider_requests": 0,
                                     "audio_persisted": false, "bundle_id": Bundle.main.bundleIdentifier ?? ""]
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        report["authorization"] = label(status)
        guard status == .authorized else {
            report["status"] = "permission_required"
            Self.emit(report)
            try? FileManager.default.removeItem(at: model.paths.root)
            exit(2)
        }
        model.applyAudioPrefs()
        do { try model.voice.startMeter() }
        catch {
            report["status"] = "failed"
            report["message"] = Redactor.redact(error.localizedDescription)
            Self.emit(report)
            try? FileManager.default.removeItem(at: model.paths.root)
            exit(1)
        }
        var peak: Float = 0, above = 0, samples = 0
        for _ in 0..<100 {
            try? await Task.sleep(for: .milliseconds(100))
            let level = model.voice.micLevel
            samples += 1
            peak = max(peak, level)
            if level >= 0.02 { above += 1 }
        }
        model.voice.stop()
        report["samples"] = samples
        report["samples_above_threshold"] = above
        report["peak_level"] = Double(peak)
        report["captured"] = above >= 3
        report["status"] = above >= 3 ? "captured" : "silent"
        Self.emit(report)
        try? FileManager.default.removeItem(at: model.paths.root)
        exit(above >= 3 ? 0 : 4)
    }

    static func emit(_ report: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]),
           let text = String(data: data, encoding: .utf8) { print(text) }
        fflush(stdout)
    }

    /// Register this app in System Settings → Accessibility and show the system prompt.
    /// Only a human can flip the switch; this just surfaces the exact entry.
    static func requestAccessibilityGrant() {
        let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(opts)
        print("{\"kind\":\"accessibility request\",\"trusted\":\(trusted),\"provider_requests\":0}")
        fflush(stdout)
        // Leave the process alive briefly so the prompt is attributed to this bundle.
        Thread.sleep(forTimeInterval: 2.0)
        exit(trusted ? 0 : 3)
    }

    /// Runs the production onboarding checks (the exact functions behind the
    /// setup buttons) repeatedly, to reproduce fixture-window lifetime and
    /// Accessibility failures without manual clicking.
    static func setupOnboardingChecks(model: AppModel) async {
        model.permissions.refresh()
        var runs: [[String: Any]] = []
        let rounds = Int(ProcessInfo.processInfo.environment["THOZHA_SETUP_ROUNDS"] ?? "3") ?? 3
        for i in 0..<rounds {
            let visual = await model.runScreenRecordingSetupTest()
            let ax = await model.runPointerDemo()
            let auto = await model.runAutomationSetupTest()
            runs.append(["round": i, "visual": visual, "accessibility": ax, "automation": auto,
                         "visual_ok": model.verified["setup.screenRecording"] == "ok",
                         "ax_ok": model.verified["setup.accessibility"] == "ok"])
            try? await Task.sleep(for: .milliseconds(300))
        }
        // Exercise the automatic coordinator from a cleared state, including a
        // concurrent duplicate start (must not overlap or crash).
        model.verified.removeValue(forKey: "setup.accessibility")
        model.verified.removeValue(forKey: "setup.automation")
        model.verified.removeValue(forKey: "setup.screenRecording")
        async let a: Void = model.autoVerifySetup()
        async let b: Void = model.autoVerifySetup()
        _ = await (a, b)
        let checks = model.setupResults.map { ["id": "\($0.id)", "state": "\($0.state)"] }
        let report: [String: Any] = ["runs": runs, "checks": checks]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys, .prettyPrinted]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        fflush(stdout)
        exit(0)
    }

    /// Capture only a disposable Thozha-owned fixture window and run local OCR;
    /// never save the image or send it to a provider.
    static func visualCaptureProbe(model: AppModel) async {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 180),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Thozha Visual Capture Fixture"
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 180))
        content.wantsLayer = true; content.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        let label = NSTextField(labelWithString: "THOZHA VISUAL FIXTURE")
        label.frame = NSRect(x: 28, y: 100, width: 460, height: 32); content.addSubview(label)
        let button = NSButton(title: "Visual toggle", target: nil, action: nil)
        button.frame = NSRect(x: 28, y: 42, width: 180, height: 34); content.addSubview(button)
        window.contentView = content; window.center(); NSApp.setActivationPolicy(.accessory); window.orderFrontRegardless()
        var passed = false
        var reason = ""
        do {
            try await Task.sleep(for: .milliseconds(250))
            let (jpeg, _, _, _) = try await ScreenVision.captureWindowIdentified(app: "Thozha Preview")
            let request = VNRecognizeTextRequest(); request.recognitionLevel = .accurate
            try VNImageRequestHandler(data: jpeg).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }
                .joined(separator: " ").uppercased()
            passed = text.contains("THOZHA VISUAL FIXTURE") && text.contains("VISUAL TOGGLE")
            if !passed { reason = "local OCR did not find both disposable fixture labels" }
        } catch { reason = "authorized fixture capture/OCR failed: \(error.localizedDescription)" }
        window.close()
        let report: [String: Any] = ["kind": "isolated visual capture fixture", "passed": passed,
                                     "reason": reason, "provider_requests": 0, "image_saved": false,
                                     "fixture_window_closed": !window.isVisible]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        try? FileManager.default.removeItem(at: model.paths.root)
        fflush(stdout)
        exit(passed ? 0 : 1)
    }

    /// Exercises the production computer tool against one test-owned TextEdit document.
    /// It refuses to run when TextEdit is already open, binds every step to the one
    /// fixture window, uses no provider, and verifies the saved bytes independently.
    static func computerToolTextEditFixture(model: AppModel) async {
        let bundleID = "com.apple.TextEdit"
        if NSWorkspace.shared.runningApplications.contains(where: { $0.bundleIdentifier == bundleID && !$0.isTerminated }) {
            print(#"{"kind":"ComputerToolService TextEdit fixture","status":"skipped","reason":"TextEdit is already running; existing windows were left untouched","provider_requests":0}"#)
            try? FileManager.default.removeItem(at: model.paths.root); exit(0)
        }
        guard AXEnvironment.trusted, let appURL = AXEnvironment.installedURL("TextEdit") else {
            print(#"{"kind":"ComputerToolService TextEdit fixture","status":"skipped","reason":"TextEdit or Accessibility permission unavailable","provider_requests":0}"#)
            try? FileManager.default.removeItem(at: model.paths.root); exit(0)
        }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-computer-tool-\(UUID().uuidString)", isDirectory: true)
        let file = root.appendingPathComponent("ThozhaToolFixture-\(UUID().uuidString).txt")
        let token = file.deletingPathExtension().lastPathComponent
        var fixtureApp: NSRunningApplication?
        var report: [String: Any] = ["kind":"ComputerToolService TextEdit fixture", "provider_requests":0]
        func apps() -> [NSRunningApplication] {
            NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == bundleID && !$0.isTerminated }
        }
        func ownsOnlyFixtureWindow(_ pid: pid_t) -> Bool {
            let matching = apps()
            guard matching.count == 1, matching[0].processIdentifier == pid else { return false }
            let application = AXUIElementCreateApplication(pid)
            var rawWindows: CFTypeRef?
            guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) == .success,
                  let windows = rawWindows as? [AXUIElement], windows.count == 1 else { return false }
            var rawTitle: CFTypeRef?
            guard AXUIElementCopyAttributeValue(windows[0], kAXTitleAttribute as CFString, &rawTitle) == .success,
                  let title = rawTitle as? String else { return false }
            return title.contains(token)
        }

        do {
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data().write(to: file, options: .atomic)
            let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
            // Isolated disposable fixture: do not restore or save unrelated TextEdit state
            // (the user's documents must never be opened by this test).
            configuration.arguments = ["-ApplePersistenceIgnoreState", "YES"]
            _ = try await NSWorkspace.shared.open([file], withApplicationAt: appURL, configuration: configuration)
            for _ in 0..<50 {
                let running = apps()
                guard running.count <= 1 else { throw ObservationError.notReady("unique test-owned TextEdit process") }
                if let app = running.first, ownsOnlyFixtureWindow(app.processIdentifier) {
                    fixtureApp = app; break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            guard let fixtureApp, ownsOnlyFixtureWindow(fixtureApp.processIdentifier) else {
                throw ObservationError.notReady("unique disposable TextEdit window")
            }
            let pid = fixtureApp.processIdentifier
            let service = ComputerToolService()

            let launched = await service.execute(AgentToolArguments(["action":"open_app", "app":"TextEdit"]))
            report["open_app_status"] = launched.status.rawValue
            guard launched.status == .ok, ownsOnlyFixtureWindow(pid) else { throw ObservationError.notReady("owned app after open_app") }

            let windows = await service.execute(AgentToolArguments(["action":"list_windows", "app":"TextEdit"]))
            let rows = windows.data["windows"] as? [[String: Any]] ?? []
            let discoveredTitle = rows.first.flatMap { $0["title"] as? String } ?? ""
            report["list_windows_status"] = windows.status.rawValue
            report["owned_window_count"] = rows.count
            guard windows.status == .ok, rows.count == 1, discoveredTitle.contains(token) else {
                throw ObservationError.notReady("owned window discovery")
            }

            let focused = await service.execute(AgentToolArguments(["action":"focus_window", "app":"TextEdit", "title":token]))
            report["focus_window_status"] = focused.status.rawValue
            guard focused.status == .ok, ownsOnlyFixtureWindow(pid) else { throw ObservationError.notReady("owned window focus") }
            let observed = await service.execute(AgentToolArguments(["action":"observe", "app":"TextEdit"]))
            report["observe_status"] = observed.status.rawValue
            guard observed.status == .ok, observed.window?.contains(token) == true else { throw ObservationError.notReady("owned window observation") }
            let observedControls = observed.data["elements"] as? [[String: Any]] ?? []
            guard let textAreaLabel = observedControls.first(where: { ($0["role"] as? String) == "textarea" })?["label"] as? String,
                  !textAreaLabel.isEmpty else { throw ObservationError.notReady("owned editable control label") }

            let first = "Thozha computer tool"
            let typed = await service.execute(AgentToolArguments(["action":"type", "app":"TextEdit", "target":textAreaLabel, "text":first]))
            report["type_verified"] = typed.status == .ok && typed.verified
            report["type_status"] = typed.status.rawValue
            report["type_summary"] = typed.summary
            // The target field value must be independently confirmed through AX;
            // dispatch alone is never enough for this product acceptance.
            guard ownsOnlyFixtureWindow(pid), typed.status == .ok, typed.verified else {
                throw ObservationError.notReady("verified target-specific type")
            }
            let saved = await service.execute(AgentToolArguments(["action":"key", "app":"TextEdit", "keys":"cmd+s"]))
            let firstOnDisk = (try? String(contentsOf: file, encoding: .utf8)) == first
            report["key_save_verified"] = saved.status == .ok && saved.verified
            report["key_save_summary"] = saved.summary
            report["independent_first_save"] = firstOnDisk
            guard ownsOnlyFixtureWindow(pid), saved.status == .ok, saved.verified, firstOnDisk else {
                throw ObservationError.notReady("verified first save with matching bytes")
            }

            let second = " works"
            let typedAgain = await service.execute(AgentToolArguments(["action":"type", "app":"TextEdit", "target":textAreaLabel, "text":second]))
            report["second_type_verified"] = typedAgain.status == .ok && typedAgain.verified
            report["second_type_status"] = typedAgain.status.rawValue
            report["second_type_summary"] = typedAgain.summary
            guard ownsOnlyFixtureWindow(pid), typedAgain.status == .ok, typedAgain.verified else {
                throw ObservationError.notReady("verified second target-specific type")
            }
            let menuSave = await service.execute(AgentToolArguments(["action":"menu", "app":"TextEdit", "path":"File > Save"]))
            let expected = first + second
            let menuBytesVerified = (try? String(contentsOf: file, encoding: .utf8)) == expected
            report["menu_save_status"] = menuSave.status.rawValue
            report["menu_save_summary"] = menuSave.summary
            report["independent_menu_save"] = menuBytesVerified
            guard ownsOnlyFixtureWindow(pid), menuSave.status == .ok, menuSave.verified, menuBytesVerified else {
                throw ObservationError.notReady("verified menu save with matching bytes")
            }

            let quit = await service.execute(AgentToolArguments(["action":"quit_app", "app":"TextEdit"]))
            let exited = fixtureApp.isTerminated || kill(pid, 0) != 0
            report["quit_app_status"] = quit.status.rawValue
            report["fixture_process_exit_verified"] = exited
            guard exited else { throw ObservationError.notReady("fixture process exit") }
            try? FileManager.default.removeItem(at: root)
            report["status"] = "passed"
        } catch {
            report["status"] = "failed"
            report["reason"] = String(Redactor.redact(String(describing: error)).prefix(180))
            if let fixtureApp, !fixtureApp.isTerminated, ownsOnlyFixtureWindow(fixtureApp.processIdentifier) {
                fixtureApp.terminate()
                for _ in 0..<20 where !fixtureApp.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
                if !fixtureApp.isTerminated { fixtureApp.forceTerminate() }
            }
            if fixtureApp?.isTerminated != false { try? FileManager.default.removeItem(at: root) }
            report["fixture_process_exit_verified"] = fixtureApp?.isTerminated ?? true
        }
        try? FileManager.default.removeItem(at: model.paths.root)
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        fflush(stdout); exit((report["status"] as? String) == "failed" ? 1 : 0)
    }

    /// Runs a file-only, network-isolated Firefox instance with a disposable profile,
    /// then tests the native AX path without the browser extension or any provider.
    static func nativeFirefoxFixture(model: AppModel) async {
        let existing = NSWorkspace.shared.runningApplications.first { $0.bundleIdentifier == "org.mozilla.firefox" }
        guard existing == nil else {
            print(#"{"kind":"native Firefox AX fixture","status":"skipped","reason":"Firefox is already running; existing profile was left untouched"}"#)
            try? FileManager.default.removeItem(at: model.paths.root); exit(0)
        }
        guard AXEnvironment.trusted, let firefoxApp = AXEnvironment.installedURL("Firefox") else {
            print(#"{"kind":"native Firefox AX fixture","status":"skipped","reason":"Firefox or Accessibility permission unavailable"}"#)
            try? FileManager.default.removeItem(at: model.paths.root); exit(0)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-firefox-ax-\(UUID().uuidString)", isDirectory: true)
        let profile = root.appendingPathComponent("profile", isDirectory: true)
        let fixture = root.appendingPathComponent("index.html")
        try? FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        let html = """
        <!doctype html><html><head><meta charset="utf-8"><title>Thozha Firefox AX Fixture</title></head>
        <body><main><p id="state" role="status">State: ready</p>
        <button type="button" onclick="document.getElementById('state').textContent='State: advanced'">Toggle fixture</button></main></body></html>
        """
        do {
            try html.write(to: fixture, atomically: true, encoding: .utf8)
            let prefs = """
            user_pref("toolkit.telemetry.enabled", false);
            user_pref("datareporting.healthreport.uploadEnabled", false);
            user_pref("datareporting.policy.dataSubmissionEnabled", false);
            user_pref("app.update.enabled", false);
            user_pref("app.update.auto", false);
            user_pref("extensions.update.enabled", false);
            user_pref("browser.shell.checkDefaultBrowser", false);
            user_pref("browser.aboutwelcome.enabled", false);
            user_pref("browser.aboutwelcome.didSeeAboutWelcome", true);
            user_pref("trailhead.firstrun.didSeeAboutWelcome", true);
            user_pref("browser.startup.homepage_override.mstone", "ignore");
            user_pref("browser.startup.page", 0);
            user_pref("browser.startup.homepage", "about:blank");
            user_pref("browser.shell.didSkipDefaultBrowserCheck", true);
            user_pref("accessibility.force_disabled", 0);
            user_pref("accessibility.enabled", true);
            user_pref("network.proxy.type", 1);
            user_pref("network.proxy.http", "127.0.0.1");
            user_pref("network.proxy.http_port", 9);
            user_pref("network.proxy.ssl", "127.0.0.1");
            user_pref("network.proxy.ssl_port", 9);
            user_pref("network.proxy.no_proxies_on", "127.0.0.1,localhost");
            user_pref("network.proxy.allow_hijacking_localhost", false);
            """
            try prefs.write(to: profile.appendingPathComponent("user.js"), atomically: true, encoding: .utf8)
        } catch {
            print(#"{"kind":"native Firefox AX fixture","status":"failed","reason":"disposable profile could not be created"}"#)
            try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: model.paths.root); exit(1)
        }

        var report: [String: Any] = ["kind":"native Firefox AX fixture", "provider_requests":0, "profile_isolated":true]
        var firefox: NSRunningApplication?
        do {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.arguments = ["--no-remote", "--profile", profile.path, fixture.absoluteString]
            firefox = try await NSWorkspace.shared.openApplication(at: firefoxApp, configuration: configuration)
            guard firefox?.bundleIdentifier == "org.mozilla.firefox" else { throw ObservationError.launchFailed("isolated Firefox process") }
            func hasOnlyIsolatedFirefox() -> Bool {
                let instances = NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier == "org.mozilla.firefox" }
                return instances.count == 1 && instances.first?.processIdentifier == firefox?.processIdentifier
            }
            let check = Process()
            check.executableURL = URL(fileURLWithPath: "/bin/ps")
            check.arguments = ["-p", String(firefox!.processIdentifier), "-o", "command="]
            let output = Pipe(), errors = Pipe()
            check.standardOutput = output; check.standardError = errors
            try check.run()
            let command = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            _ = errors.fileHandleForReading.readDataToEndOfFile()
            check.waitUntilExit()
            report["isolated_profile_argument_present"] = command.contains(profile.path)
            report["single_isolated_firefox_process"] = hasOnlyIsolatedFirefox()
            guard check.terminationStatus == 0, command.contains(profile.path), hasOnlyIsolatedFirefox() else {
                throw FirefoxIsolationError()
            }
            let ax = AXEnvironment()
            var initial: Observation?
            var sawExpectedWindow = false, sawExpectedButton = false, lastObservationError = ""
            var elementCount = 0, roleCounts: [String: Int] = [:], sawFixtureStatus = false
            var buttonLabels: [String] = [], statusLabels: [String] = []
            for _ in 0..<24 {
                guard hasOnlyIsolatedFirefox() else { throw FirefoxIsolationError() }
                do {
                    let seen = try await ax.observe(app: "Firefox")
                    sawExpectedWindow = seen.window.contains("Thozha Firefox AX Fixture")
                    sawExpectedButton = seen.elements.contains(where: { $0.role == "button" && $0.label == "Toggle fixture" })
                    elementCount = seen.elements.count
                    roleCounts = Dictionary(grouping: seen.elements.map(\.role), by: { $0 }).mapValues(\.count)
                    sawFixtureStatus = seen.elements.contains(where: { $0.label.contains("State: ready") })
                    buttonLabels = seen.elements.filter { $0.role == "button" }.map { String($0.label.prefix(60)) }
                    statusLabels = seen.elements.filter { $0.role == "statictext" || $0.role == "status" }
                        .map { String($0.label.prefix(60)) }
                    if sawExpectedWindow && sawExpectedButton { initial = seen; break }
                } catch { lastObservationError = String(describing: error) }
                if let firefox, firefox.isTerminated {
                    lastObservationError = "isolated Firefox exited before AX became ready"; break
                }
                try await Task.sleep(for: .milliseconds(150))
            }
            guard let initial else {
                report["saw_fixture_window"] = sawExpectedWindow
                report["saw_fixture_button"] = sawExpectedButton
                report["saw_fixture_status_text"] = sawFixtureStatus
                report["accessibility_element_count"] = elementCount
                report["accessibility_roles"] = roleCounts
                report["button_labels"] = buttonLabels
                report["status_labels"] = statusLabels
                report["last_ax_error"] = lastObservationError
                if statusLabels.contains(where: {
                    $0.localizedCaseInsensitiveContains("By continuing, you agree") &&
                    $0.localizedCaseInsensitiveContains("Terms of Use")
                }) {
                    report["status"] = "skipped"
                    report["reason"] = "Firefox first-run Terms of Use acceptance requires the user; no acceptance was automated"
                    throw FirefoxTermsAcceptanceRequired()
                }
                throw ObservationError.notReady("isolated Firefox fixture window")
            }
            let step = PlanStep(action: "press", target: "Toggle fixture", expect: "value:State: advanced")
            let engine = ObjectiveEngine(env: ax, planner: FixtureObjectivePlanner(value: Plan(steps: [step], completion: step.expect)))
            let lockID = "native-firefox-fixture-\(UUID().uuidString)"
            guard await DesktopInputLock.shared.waitAndAcquire(lockID, timeout: 2) else {
                throw NSError(domain: "ThozhaFirefoxFixture", code: 1, userInfo: [NSLocalizedDescriptionKey: DesktopInputLock.busyMessage])
            }
            engine.isCancelled = { !DesktopInputLock.shared.heartbeat(lockID) }
            let result = await engine.run(objective: "Click Toggle fixture and verify State: advanced", app: "Firefox")
            DesktopInputLock.shared.release(lockID)
            let fresh = try? await ax.observe(app: "Firefox")
            let independent = fresh?.has("value:State: advanced") == true
            let passed = result.status == .verified && independent
            report["status"] = passed ? "passed" : "failed"
            report["fixture_window_observed"] = initial.window.contains("Thozha Firefox AX Fixture")
            report["native_ax_objective_verified"] = result.status == .verified
            report["independent_fresh_ax_check"] = independent
            report["planner_calls"] = result.plannerCalls
            if !passed { report["reason"] = result.summary }
        } catch {
            if error is FirefoxIsolationError {
                report["status"] = "skipped"
                report["reason"] = String(describing: error).prefix(180)
            } else if !(error is FirefoxTermsAcceptanceRequired) {
                report["status"] = "failed"
                report["reason"] = String(describing: error).prefix(180)
            }
        }
        if let firefox, !firefox.isTerminated {
            firefox.terminate()
            for _ in 0..<30 where !firefox.isTerminated { try? await Task.sleep(for: .milliseconds(100)) }
            if !firefox.isTerminated { firefox.forceTerminate() }
        }
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: model.paths.root)
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.sortedKeys]),
           let line = String(data: data, encoding: .utf8) { print(line) }
        fflush(stdout); exit((report["status"] as? String) == "failed" ? 1 : 0)
    }

    /// Signed-app delivery acceptance: runs inside the real signed Thozha Preview.app
    /// with an isolated temporary profile and real TCC permissions.
    static func delivery(model: AppModel) async {
        var r: [String: Any] = [
            "kind": "signed-app functional delivery acceptance",
            "ax_trusted": AXEnvironment.trusted,
            "started": ISO8601DateFormatter().string(from: Date()),
        ]
        let conv = model.conversations.create(title: "Delivery Acceptance (isolated)").id
        model.select(conv)
        let computer = ComputerToolService(isCancelled: { false })

        // 1. General-purpose filesystem tools (write, read, find, mkdir) in isolated Desktop/temp
        let homeTemp = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop/thozha-delivery-acc-\(UUID().uuidString.prefix(6))", isDirectory: true)
        let filePolicy = FileToolPolicy(roots: [homeTemp])
        try? FileManager.default.createDirectory(at: homeTemp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: homeTemp) }
        let notePath = homeTemp.appendingPathComponent("delivery-note.txt").path
        let fw = filePolicy.execute(AgentToolArguments(["action": "write", "path": notePath, "text": "Thozha delivery ok"]))
        let fr = filePolicy.execute(AgentToolArguments(["action": "read", "path": notePath]))
        let ff = filePolicy.execute(AgentToolArguments(["action": "find", "query": "delivery-note"]))
        r["files_tool"] = [
            "write_ok": fw.status == .ok && fw.verified,
            "read_ok": fr.status == .ok && (fr.data["text"] as? String) == "Thozha delivery ok",
            "find_ok": ff.status == .ok && ((ff.data["results"] as? [[String: Any]])?.count ?? 0) == 1,
        ]

        // 2. Calculator via ObjectiveEngine + Gemini + independent AX verification, then quit
        let calcT0 = Date()
        let calcEngine = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: model.provider))
        let calcRes = await calcEngine.run(objective: "Calculate 24 * 17 in Calculator", app: "Calculator", context: "")
        let calcQuit = await computer.execute(AgentToolArguments(["action": "quit_app", "app": "Calculator"]))
        r["calculator"] = [
            "verified": calcRes.status == .verified,
            "summary": calcRes.summary,
            "ms": Int(Date().timeIntervalSince(calcT0) * 1000),
            "quit_verified": calcQuit.status == .ok && calcQuit.verified,
        ]

        // 3. Finder folder discovery
        let finderRes = (try? await model.openFolderVerified(homeTemp.path)) ?? (.failed, "openFolderVerified threw")
        let finderWin = await computer.execute(AgentToolArguments(["action": "list_windows", "app": "Finder"]))
        r["finder"] = [
            "state": finderRes.0.rawValue,
            "summary": finderRes.1,
            "windows_count": (finderWin.data["count"] as? Int) ?? -1,
        ]
        _ = await computer.execute(AgentToolArguments(["action": "key", "app": "Finder", "keys": "cmd+w"]))

        // 4. TextEdit type + save + independent on-disk verification + close
        let teT0 = Date()
        let teFile = homeTemp.appendingPathComponent("te-acc.txt")
        try? "Start\n".write(to: teFile, atomically: true, encoding: .utf8)
        _ = try? await NSWorkspace.shared.open([teFile], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
        try? await Task.sleep(for: .milliseconds(900))
        let teType = await computer.execute(AgentToolArguments(["action": "type", "app": "TextEdit", "text": "DeliveryVerified"]))
        let teSave = await computer.execute(AgentToolArguments(["action": "key", "app": "TextEdit", "keys": "cmd+s"]))
        try? await Task.sleep(for: .milliseconds(400))
        let diskText = (try? String(contentsOf: teFile, encoding: .utf8)) ?? ""
        _ = await computer.execute(AgentToolArguments(["action": "key", "app": "TextEdit", "keys": "cmd+w"]))
        r["textedit"] = [
            "type_status": teType.status.rawValue,
            "save_status": teSave.status.rawValue,
            "disk_verified": diskText.contains("DeliveryVerified"),
            "ms": Int(Date().timeIntervalSince(teT0) * 1000),
        ]

        // 5. Authorized VS Code disposable workspace controls + permission enforcement
        let vsDir = homeTemp.appendingPathComponent("vscode-ws", isDirectory: true)
        try? FileManager.default.createDirectory(at: vsDir, withIntermediateDirectories: true)
        let vsFile = vsDir.appendingPathComponent("hello.py")
        try? "print('hello')\n".write(to: vsFile, atomically: true, encoding: .utf8)
        let prevControl = ObservationPolicy.controlGranted("Visual Studio Code")
        let prevShare = ObservationPolicy.shareGranted("Visual Studio Code")
        ObservationPolicy.setGrant("Visual Studio Code", control: true, share: true)
        let vsOpen = await computer.execute(AgentToolArguments(["action": "open_app", "app": "Visual Studio Code"]))
        try? await Task.sleep(for: .milliseconds(900))
        let vsObs = await computer.execute(AgentToolArguments(["action": "observe", "app": "Visual Studio Code"]))
        let vsWins = await computer.execute(AgentToolArguments(["action": "list_windows", "app": "Visual Studio Code"]))
        // Verify permission enforcement: disabling Control blocks click/type; disabling Share blocks observe
        ObservationPolicy.setGrant("Visual Studio Code", control: false, share: false)
        let blockedCtrl = await computer.execute(AgentToolArguments(["action": "click", "app": "Visual Studio Code", "target": "Explorer"]))
        let blockedShare = await computer.execute(AgentToolArguments(["action": "observe", "app": "Visual Studio Code"]))
        ObservationPolicy.setGrant("Visual Studio Code", control: prevControl, share: prevShare)
        r["vscode"] = [
            "open_status": vsOpen.status.rawValue,
            "observe_status": vsObs.status.rawValue,
            "windows_count": (vsWins.data["count"] as? Int) ?? -1,
            "control_denied_when_off": blockedCtrl.status == .permissionRequired,
            "share_denied_when_off": blockedShare.status == .permissionRequired,
        ]

        // 6. Contextual follow-up via IntentRouter + Gemini
        let (followIntent, _) = (try? await IntentRouter(provider: model.provider).route(
            history: "user: open TextEdit\nassistant: Opened TextEdit.\nuser: now close it",
            identity: Identity.block(name: model.assistantName),
            runningApps: ["TextEdit", "Finder", "Calculator"],
            memory: ""
        )) ?? (RoutedIntent(route: .chat), ModelReply(text: "", tokensIn: 0, tokensOut: 0))
        r["contextual_followup"] = [
            "route": followIntent.route.rawValue,
            "objective": followIntent.objective,
            "resolved_textedit": followIntent.objective.localizedCaseInsensitiveContains("TextEdit") || (followIntent.app?.localizedCaseInsensitiveContains("TextEdit") == true) || (followIntent.action?["app"]?.localizedCaseInsensitiveContains("TextEdit") == true),
        ]

        // 7. Cancellation check on ComputerToolService
        let cancelledTool = ComputerToolService(isCancelled: { true })
        let cancelRes = await cancelledTool.execute(AgentToolArguments(["action": "scroll", "app": "Finder", "direction": "down", "amount": 2]))
        r["cancellation"] = [
            "status": cancelRes.status.rawValue,
            "cancelled_ok": cancelRes.status == .cancelled,
        ]

        write(r, model, "selftest-delivery.json")
        if let outPath = ProcessInfo.processInfo.environment["THOZHA_SELFTEST_OUT"],
           let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: outPath))
        }
        try? FileManager.default.removeItem(at: model.paths.root)
        NSApp.terminate(nil)
    }

    static func write(_ r: [String: Any], _ m: AppModel, _ name: String = "selftest-voice.json") {
        let url = m.paths.root.appendingPathComponent(name)
        if let d = try? JSONSerialization.data(withJSONObject: r, options: [.prettyPrinted, .sortedKeys]) { try? d.write(to: url) }
    }

    /// Renders text with a macOS system voice to 16 kHz mono PCM16.
    static func speech(_ text: String, voice: String, gain: Float = 1) -> Data {
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("thz-say-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: out) }
        let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        p.arguments = ["-v", voice, "-o", out.path, "--file-format=WAVE", "--data-format=LEI16@16000", text]
        try? p.run(); p.waitUntilExit()
        guard let f = try? AVAudioFile(forReading: out), let buf = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length)),
              (try? f.read(into: buf)) != nil, let ch = buf.floatChannelData?[0] else { return Data() }
        var d = Data(capacity: Int(buf.frameLength) * 2)
        for i in 0..<Int(buf.frameLength) {
            var v = Int16(max(-1, min(1, ch[i] * gain)) * 32767).littleEndian
            withUnsafeBytes(of: &v) { d.append(contentsOf: $0) }
        }
        return d
    }

    static func noisePCM(seconds: Double, amp: Float) -> Data {
        var d = Data(); for _ in 0..<Int(seconds * 16000) {
            var v = Int16(Float.random(in: -amp...amp) * 32767).littleEndian; withUnsafeBytes(of: &v) { d.append(contentsOf: $0) } }
        return d
    }

    /// Held-out objectives through the production ObjectiveEngine with a real
    /// Gemini planner. The harness knows the expected outcome; the planner only
    /// receives the user-style instruction. Files and windows are disposable.
    /// Live Dia browser-companion acceptance with the real Gemini planner.
    /// Uses the production BrowserExtensionEnvironment, paired native bridge and
    /// ObjectiveEngine against a user-authorized page. The result is checked
    /// independently through Dia's scripting interface and the macOS AX tree.
    static func browserDiaAcceptance(model: AppModel) async {
        var report: [String: Any] = ["kind": "live Dia browser companion acceptance (real Gemini planner)",
                                     "started": ISO8601DateFormatter().string(from: Date())]
        let objective = ProcessInfo.processInfo.environment["THOZHA_BROWSER_OBJECTIVE"]
            ?? "Search the Amazon website for a stainless steel water bottle and leave the results page open."
        report["objective"] = objective
        guard let key = await model.readCredential("gemini"), !key.isEmpty else {
            report["error"] = "No Gemini credential available to the acceptance harness"
            emit(report); exit(2)
        }
        for _ in 0..<50 {
            if model.browserPairing.isPaired, model.browserCommands.connected { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        report["paired"] = model.browserPairing.isPaired
        report["connected"] = model.browserCommands.connected
        guard model.browserPairing.isPaired, model.browserCommands.connected else {
            report["error"] = "Paired browser companion is not connected"
            emit(report); exit(2)
        }
        let task = model.tasks.createDurable(objective: objective, role: "browser",
                                             conversation: "browser-dia-acceptance")
        guard let task else { report["error"] = "task store unavailable"; emit(report); exit(2) }
        model.tasks.setState(task.id, .running, result: "Observing the active Dia tab")
        let environment = BrowserExtensionEnvironment(broker: model.browserCommands, taskID: task.id,
                                                      objective: objective, browserName: "Dia")
        let plannerProvider = MeteredProvider(inner: GeminiProvider(secrets: model.secrets, allowModelFallback: true),
                                              ledger: model.ledger)
        let engine = ObjectiveEngine(env: environment, planner: ModelPlanner(provider: plannerProvider))
        engine.requestApproval = { _, _ in false }
        engine.maxPlannerCalls = 6; engine.maxSteps = 16; engine.maxDuration = 120
        var progress: [[String: Any]] = []
        let diagnostics = DiagnosticBuffer()
        let t0 = Date()
        engine.onDiagnostic = { event in
            var row: [String: Any] = ["stage": event.stage, "outcome": event.outcome, "action": event.action ?? "",
                                      "failure": event.failureCategory ?? "", "detail": event.detail ?? ""]
            if let ms = event.durationMs { row["ms"] = ms }
            diagnostics.append(row)
        }
        engine.onStep = { [tasks = model.tasks] entry in
            tasks.event(task.id, "browser-step", "\(entry.step.action): \(entry.outcome.rawValue)")
            let row: [String: Any] = ["ms": Int(Date().timeIntervalSince(t0) * 1000),
                                      "action": entry.step.action, "target": entry.step.target,
                                      "outcome": entry.outcome.rawValue, "note": entry.note]
            DispatchQueue.main.sync { progress.append(row) }
        }
        let result = await engine.run(objective: objective, app: "Dia", context: "")
        let durationMs = Int(Date().timeIntervalSince(t0) * 1000)
        let state: TaskRecord.State = switch result.status {
        case .verified: .done
        case .unverified, .budget: .unverified
        case .failed: .failed
        case .awaitingApproval: .awaitingApproval
        case .cancelled: .cancelled
        }
        model.tasks.setState(task.id, state, result: result.summary)

        func diaActive() -> (title: String, url: String) {
            var err: NSDictionary?
            let source = "with timeout of 8 seconds\ntell application \"Dia\" to return (title of active tab of front window) & \"\\n\" & (URL of active tab of front window)\nend timeout"
            let raw = NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue ?? ""
            let parts = raw.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return (parts.first ?? "", parts.count > 1 ? parts[1] : "")
        }
        let active = diaActive()
        let url = active.url.lowercased()
        let title = active.title.lowercased()
        let onAmazon = url.contains("amazon.")
        let queryInURL = url.contains("k=") && url.contains("stainless")
        let isSearchPath = url.contains("/s?") || url.contains("/s/")
        let titleMatches = title.contains("stainless steel water bottle")
        let axObs = try? await AXEnvironment().observe(app: "Dia")
        let axTexts = (axObs?.elements ?? []).map { ($0.label + " " + ($0.value ?? "")).lowercased() }
        let axHasQuery = axTexts.contains { $0.contains("stainless steel water bottle") }
        let axHasResults = axTexts.contains { $0.contains("results for") || $0.contains("add to cart") || $0.contains("out of 5 stars") }
        // Proof of a completed search comes from the browser itself (via AppleScript, not the
        // extension): the query in a /s results URL plus a results title, or the query in AX text.
        let independent = onAmazon && queryInURL && isSearchPath && (titleMatches || axHasQuery)
        report["task_id"] = task.id
        report["status"] = result.status.rawValue
        report["summary"] = result.summary
        report["planner"] = plannerProvider.name
        report["model"] = plannerProvider.modelIdentifier
        report["duration_ms"] = durationMs
        report["first_action_ms"] = result.firstActionMs as Any
        report["planner_ms"] = result.plannerMs
        report["planner_calls"] = result.plannerCalls
        report["observations"] = result.observations
        report["trace"] = result.trace.map { "\($0.step.action) target=\($0.step.target) text=\($0.step.text ?? "") -> \($0.outcome.rawValue) (\($0.note))" }
        report["progress_steps"] = progress
        report["diagnostics"] = diagnostics.snapshot
        report["independent_active_title"] = active.title
        report["independent_active_url"] = active.url
        report["independent_on_amazon"] = onAmazon
        report["independent_query_in_url"] = queryInURL
        report["independent_search_path"] = isSearchPath
        report["independent_title_matches"] = titleMatches
        report["independent_ax_contains_query"] = axHasQuery
        report["independent_ax_contains_results"] = axHasResults
        let passed = result.status == .verified && independent
        report["passed"] = passed
        if let outPath = ProcessInfo.processInfo.environment["THOZHA_SELFTEST_OUT"],
           let d = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? d.write(to: URL(fileURLWithPath: outPath))
        }
        emit(report)
        exit(passed ? 0 : 1)
    }

    static func heldOutObjectives(model: AppModel) async {
        var report: [String: Any] = ["kind": "held-out native objectives (real Gemini planner)",
                                     "speech_source": "none", "started": ISO8601DateFormatter().string(from: Date())]
        guard AXIsProcessTrusted() else {
            report["error"] = "Accessibility is not granted to this bundled app"
            emit(report); try? FileManager.default.removeItem(at: model.paths.root); exit(2)
        }
        guard let key = await model.readCredential("gemini"), !key.isEmpty else {
            report["error"] = "No Gemini credential in this app's store"
            emit(report); try? FileManager.default.removeItem(at: model.paths.root); exit(2)
        }
        let fm = FileManager.default
        let tag = String(UUID().uuidString.prefix(8))
        let dir = fm.temporaryDirectory.appendingPathComponent("thozha-heldout-\(tag)", isDirectory: true)
        do { try fm.createDirectory(at: dir, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700]) }
        catch { report["error"] = "fixture setup failed"; emit(report); exit(2) }
        let first = dir.appendingPathComponent("brief-\(tag).txt")
        let cancelFile = dir.appendingPathComponent("cancel-\(tag).txt")
        let token1 = "HELDOUT-\(tag)-ONE"
        let token2 = "HELDOUT-\(tag)-TWO"
        try? "Original disposable brief.\n".write(to: first, atomically: true, encoding: .utf8)
        try? "Disposable cancellation fixture.\n".write(to: cancelFile, atomically: true, encoding: .utf8)
        let textEditWasRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.TextEdit" }
        let calculatorWasRunning = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.apple.calculator" }
        let provider = MeteredProvider(inner: GeminiProvider(secrets: model.secrets, allowModelFallback: true), ledger: model.ledger)
        report["planner"] = provider.name
        report["model"] = provider.modelIdentifier

        func read(_ url: URL) -> String {
            (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        }
        func waitForDocument(_ name: String, timeout: Double = 12) async -> Bool {
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if let o = try? await AXEnvironment().observe(app: "TextEdit"), o.window.contains(name) { return true }
                try? await Task.sleep(for: .milliseconds(300))
            }
            return false
        }
        func engine() -> ObjectiveEngine {
            let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
            e.requestApproval = { _, _ in true }
            e.maxPlannerCalls = 5; e.maxSteps = 14; e.maxDuration = 120
            return e
        }
        func row(_ result: ObjectiveResult, checks: [String: Bool]) -> [String: Any] {
            var d: [String: Any] = ["status": result.status.rawValue, "summary": result.summary,
                                    "planner_calls": result.plannerCalls, "observations": result.observations,
                                    "planner_ms": result.plannerMs,
                                    "trace": result.trace.map { "\($0.step.action) target=\($0.step.target) text=\($0.step.text ?? "") -> \($0.outcome.rawValue) (\($0.note))" }]
            for (k, v) in checks { d[k] = v }
            d["passed"] = checks.values.allSatisfy { $0 } && result.status != .failed && result.status != .budget
            return d
        }

        // 1. Replace and save, verified by reading the file independently.
        _ = NSWorkspace.shared.open(first)
        let opened = await waitForDocument(first.lastPathComponent)
        report["document_opened"] = opened
        if opened {
            let e = engine()
            let r = await e.run(objective: "In the front TextEdit document, replace all the text with exactly \(token1) and save the document.", app: "TextEdit")
            let rawDisk = read(first)
            let disk = rawDisk.trimmingCharacters(in: .whitespacesAndNewlines)
            var replace = row(r, checks: ["independent_exact": disk == token1])
            replace["disk_after"] = String(rawDisk.prefix(400))
            replace["disk_chars"] = rawDisk.count
            report["replace_and_save"] = replace
        } else {
            report["replace_and_save"] = ["passed": false, "error": "fixture document did not open"]
        }

        // 2. Contextual follow-up in the same document.
        do {
            let e = engine()
            let r = await e.run(objective: "Add a new line at the end of the front TextEdit document containing \(token2), then save it.",
                                app: "TextEdit", context: "The document currently contains \(token1).")
            let disk = read(first)
            report["followup_append"] = row(r, checks: ["first_kept": disk.contains(token1), "second_present": disk.contains(token2)])
        }

        // 3. Application switch and arithmetic that is not a recognised calculator phrase,
        //    so the model has to plan the keypad instead of a deterministic shortcut.
        if calculatorWasRunning {
            report["calculator_area"] = ["passed": false, "skipped": "Calculator was already running; its state was left untouched"]
        } else {
            let e = engine()
            let r = await e.run(objective: "Clear the Calculator and work out the area of a rectangle that is 17 wide and 23 high.", app: "Calculator")
            let after = try? await AXEnvironment().observe(app: "Calculator")
            let shown = after?.facts.contains("value:391") ?? false
            var calc = row(r, checks: ["independent_display_391": shown])
            calc["display_facts"] = after?.facts.filter { $0.hasPrefix("value:") }.prefix(8).map { $0 } ?? []
            report["calculator_area"] = calc
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first { _ = app.terminate() }
        }

        // 4. Cancellation after the first accepted action: no further steps may run.
        do {
            _ = NSWorkspace.shared.open(cancelFile)
            if await waitForDocument(cancelFile.lastPathComponent) {
                final class Flag: @unchecked Sendable { let l = NSLock(); var value = false; var post = 0
                    func set() { l.lock(); value = true; l.unlock() }
                    func get() -> Bool { l.lock(); defer { l.unlock() }; return value }
                    func step() { l.lock(); if value { post += 1 }; l.unlock() }
                    func count() -> Int { l.lock(); defer { l.unlock() }; return post } }
                let flag = Flag()
                let e = engine()
                e.onAfterAction = { _ in flag.set() }
                e.onStep = { _ in flag.step() }
                e.isCancelled = { flag.get() }
                let r = await e.run(objective: "In the front TextEdit document, type the numbers 1 through 30, each on its own line.", app: "TextEdit")
                var cancelled = row(r, checks: ["status_cancelled": r.status == .cancelled, "no_post_cancel_steps": flag.count() == 0])
                cancelled["post_cancel_steps"] = flag.count()
                cancelled["passed"] = r.status == .cancelled && flag.count() == 0
                report["cancellation"] = cancelled
            } else {
                report["cancellation"] = ["passed": false, "error": "cancellation fixture did not open"]
            }
        }

        // 5. Word substitution in a second disposable document (phrasing not seen before).
        do {
            let doc = dir.appendingPathComponent("grove-\(tag).txt")
            try? "The Juniper path.\nJuniper grows slowly.\n".write(to: doc, atomically: true, encoding: .utf8)
            _ = NSWorkspace.shared.open(doc)
            if await waitForDocument(doc.lastPathComponent) {
                let r = await engine().run(objective: "Swap every occurrence of the word Juniper for Cedar in the open grove document, then save it.", app: "TextEdit")
                let disk = read(doc)
                report["word_swap"] = row(r, checks: ["no_juniper": !disk.contains("Juniper"), "two_cedar": disk.components(separatedBy: "Cedar").count == 3])
            } else { report["word_swap"] = ["passed": false, "error": "fixture document did not open"] }
        }

        // 6. Uppercase a single line, verified on disk.
        do {
            let doc = dir.appendingPathComponent("memo-\(tag).txt")
            try? "quarterly memo\nbody stays lower\n".write(to: doc, atomically: true, encoding: .utf8)
            _ = NSWorkspace.shared.open(doc)
            if await waitForDocument(doc.lastPathComponent) {
                let r = await engine().run(objective: "Make only the first line of the memo document capital letters and keep the rest unchanged. Save when done.", app: "TextEdit")
                let lines = read(doc).components(separatedBy: "\n")
                report["uppercase_line"] = row(r, checks: ["first_upper": lines.first == "QUARTERLY MEMO", "rest_kept": lines.count > 1 && lines[1] == "body stays lower"])
            } else { report["uppercase_line"] = ["passed": false, "error": "fixture document did not open"] }
        }

        // 7. Division with a different phrasing, read back from Calculator's display.
        if calculatorWasRunning {
            report["calculator_share"] = ["passed": false, "skipped": "Calculator was already running"]
        } else {
            let r = await engine().run(objective: "Using Calculator, split 84 sweets equally between 7 children and show how many each gets.", app: "Calculator")
            let after = try? await AXEnvironment().observe(app: "Calculator")
            report["calculator_share"] = row(r, checks: ["independent_display_12": after?.facts.contains("value:12") ?? false])
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.calculator").first { _ = app.terminate() }
        }

        // 8. Finder: create a folder inside a disposable directory, verified on disk.
        do {
            let box = dir.appendingPathComponent("box-\(tag)", isDirectory: true)
            try? fm.createDirectory(at: box, withIntermediateDirectories: false)
            _ = NSWorkspace.shared.open(box)
            try? await Task.sleep(for: .seconds(2))
            let name = "Receipts-\(tag)"
            let r = await engine().run(objective: "In the Finder window that is showing box-\(tag), make a new folder called \(name).", app: "Finder")
            var isDir: ObjCBool = false
            let made = fm.fileExists(atPath: box.appendingPathComponent(name).path, isDirectory: &isDir) && isDir.boolValue
            report["finder_new_folder"] = row(r, checks: ["independent_folder_exists": made])
        }

        // 9. Unavailable application: must not claim success.
        do {
            let r = await engine().run(objective: "Open the Zorblax Studio app and export the current project.", app: "Zorblax Studio")
            var d = row(r, checks: ["not_verified": r.status != .verified])
            d["passed"] = r.status != .verified
            report["unavailable_app"] = d
        }

        // 10. Finder rename of a disposable file, verified on disk.
        do {
            let box = dir.appendingPathComponent("box-\(tag)", isDirectory: true)
            let old = box.appendingPathComponent("draft-\(tag).txt")
            try? "x\n".write(to: old, atomically: true, encoding: .utf8)
            try? await Task.sleep(for: .seconds(1))
            let newName = "final-\(tag).txt"
            let r = await engine().run(objective: "Rename the file draft-\(tag).txt in the box-\(tag) Finder window to \(newName).", app: "Finder")
            let renamed = fm.fileExists(atPath: box.appendingPathComponent(newName).path) && !fm.fileExists(atPath: old.path)
            report["finder_rename"] = row(r, checks: ["independent_renamed": renamed])
            var e2: NSDictionary?
            _ = NSAppleScript(source: "tell application \"Finder\" to close (every window whose name is \"box-\(tag)\")")?.executeAndReturnError(&e2)
        }

        // Cleanup only the documents this run created; never touch other windows.
        let script = """
        tell application "TextEdit"
            set doomed to every document whose name contains "-\(tag)"
            repeat with d in doomed
                close d saving no
            end repeat
        end tell
        """
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        try? fm.removeItem(at: dir)
        if !textEditWasRunning, let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.TextEdit").first { _ = app.terminate() }
        let results = ["replace_and_save", "followup_append", "calculator_area", "cancellation", "word_swap", "uppercase_line", "calculator_share", "finder_new_folder", "unavailable_app", "finder_rename"]
            .compactMap { report[$0] as? [String: Any] }
        report["passed"] = results.count == 10 && results.allSatisfy { $0["passed"] as? Bool == true }
        report["provider_calls"] = model.ledger.current().calls
        emit(report)
        try? FileManager.default.removeItem(at: model.paths.root)
        exit(report["passed"] as? Bool == true ? 0 : 1)
    }

    static func playbackCheck(model: AppModel, pcm24k: Data) async -> [String: Any] {
        guard !pcm24k.isEmpty else { return ["played": false, "reason": "no reply audio captured"] }
        let v = model.voice
        do { try v.startPlayback() } catch { return ["played": false, "reason": "\(error.localizedDescription)"] }
        var peak: Float = 0
        let clip = pcm24k.prefix(24000 * 2 * 3)
        v.play(Data(clip))
        for _ in 0..<40 { try? await Task.sleep(nanoseconds: 50_000_000); peak = max(peak, v.playLevel) }
        let speaking = v.isSpeaking
        v.interrupt(); let afterInterrupt = v.isSpeaking
        v.stop()
        return ["played": peak > 0, "peak_rms": peak, "was_speaking": speaking, "silent_after_interrupt": !afterInterrupt,
                "seconds": Double(clip.count) / 48000]
    }
}

/// Thin driver over LiveSession recording events for acceptance.
@MainActor
final class LiveProbe {
    let s: LiveSession
    var ready = false, done = false, interrupted = false, closed: String?
    var userText = "", modelText = "", audio = Data(), tool: String?, firstAudio: Date?
    var lastReplyAudio = Data()
    var usage = LiveUsageAccumulator()
    var usageEvents = 0
    init(key: String, model: String, voice: String, system: String) {
        var c = LiveSession.Config(); c.model = model; c.voice = voice; c.system = system
        c.tools = [LiveSession.delegateTool, LiveSession.setVoiceTool]
        s = LiveSession(key: key, config: c)
        s.onEvent = { [weak self] e in Task { @MainActor in self?.on(e) } }
    }
    private func on(_ e: LiveSession.Event) {
        switch e {
        case .ready: ready = true
        case .audio(let d): audio.append(d); if firstAudio == nil { firstAudio = Date() }
        case .userText(let t): userText += t
        case .modelText(let t): modelText += t
        case .usage(let u):
            if usage.consume(u) != nil { usageEvents += 1 }
        case .interrupted: interrupted = true
        case .toolCallCancellation: interrupted = true
        case .interactionStatus: break
        case .turnComplete: done = true
        case .toolCall(let id, let name, let args):
            tool = "\(name) \(args)"
            s.respondTool(id: id, name: name, result: ["status": name == "set_voice" ? "saved" : "started", "note": "selftest: recorded, not executed"])
        case .closed(let w): closed = w; ready = false
        }
    }
    func connect() async -> Int? {
        let t = Date(); ready = false; closed = nil; s.connect()
        for _ in 0..<100 where !ready && closed == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        return ready ? Int(Date().timeIntervalSince(t) * 1000) : nil
    }
    private func reset() { done = false; interrupted = false; userText = ""; modelText = ""; audio = Data(); tool = nil; firstAudio = nil }
    /// Streams PCM in real time (100 ms chunks), then trailing silence for end-of-turn detection.
    private func stream(_ pcm: Data) async {
        let chunk = 3200
        var i = 0
        while i < pcm.count { s.sendAudio(pcm.subdata(in: i..<min(i + chunk, pcm.count))); i += chunk; try? await Task.sleep(nanoseconds: 100_000_000) }
        for _ in 0..<12 { s.sendAudio(Data(count: chunk)); try? await Task.sleep(nanoseconds: 100_000_000) }
    }
    /// Mic is streaming elsewhere; run `action` and collect what Gemini heard/answered.
    func listen(during action: () async -> Void, wait: Double) async -> [String: Any] {
        reset(); let t = Date()
        await action()
        let end = Date().addingTimeInterval(wait)
        while !done && closed == nil && Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
        return ["heard": userText, "answer": modelText, "reply_audio_s": Double(audio.count) / 48_000,
                "turn_complete": done, "ms": Int(Date().timeIntervalSince(t) * 1000), "closed": closed ?? ""]
    }

    func turn(pcm: Data, wait: Double = 20) async -> [String: Any] {
        reset(); let t = Date()
        await stream(pcm)
        let endSpeech = Date()
        for _ in 0..<Int(wait * 10) where !done && tool == nil && closed == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        if tool != nil { for _ in 0..<60 where !done { try? await Task.sleep(nanoseconds: 100_000_000) } }
        if !audio.isEmpty { lastReplyAudio = audio }
        return ["heard": userText.trimmingCharacters(in: .whitespaces), "reply": modelText.trimmingCharacters(in: .whitespaces),
                "reply_audio_s": Double(audio.count) / 48000, "tool": tool ?? "none",
                "first_audio_after_speech_end_ms": firstAudio.map { Int($0.timeIntervalSince(endSpeech) * 1000) } ?? -1,
                "turn_complete": done, "total_ms": Int(Date().timeIntervalSince(t) * 1000), "closed": closed ?? ""]
    }
    func interruption(long: Data, barge: Data) async -> [String: Any] {
        reset(); await stream(long)
        for _ in 0..<150 where firstAudio == nil && closed == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let before = audio.count
        let b = Date()
        // Barge-in streamed without resetting, so the interrupted flag is observed.
        var i = 0; let chunk = 3200
        while i < barge.count { s.sendAudio(barge.subdata(in: i..<min(i + chunk, barge.count))); i += chunk; try? await Task.sleep(nanoseconds: 100_000_000) }
        let interruptedAt = interrupted ? Int(Date().timeIntervalSince(b) * 1000) : -1
        for _ in 0..<12 { s.sendAudio(Data(count: chunk)); try? await Task.sleep(nanoseconds: 100_000_000) }
        let gotInterrupt = interrupted
        done = false; modelText = ""
        for _ in 0..<200 where !done && closed == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        return ["long_reply_audio_s_before_barge": Double(before) / 48000, "interrupted_event": gotInterrupt,
                "interrupted_within_barge_ms": interruptedAt, "reply_after_barge": modelText]
    }
    func recover(question: Data) async -> [String: Any] {
        s.close()
        try? await Task.sleep(nanoseconds: 800_000_000)
        guard let ms = await connect() else { return ["reconnected": false, "closed": closed ?? ""] }
        let row = await turn(pcm: question)
        return ["reconnected": true, "reconnect_ms": ms, "answer": row["reply"] ?? "", "heard": row["heard"] ?? ""]
    }
    func close() { s.close() }
}

final class ChunkBox: @unchecked Sendable { private let l = NSLock(); private(set) var n = 0; func inc() { l.lock(); n += 1; l.unlock() } }
final class FirstBox: @unchecked Sendable {
    private let l = NSLock(); private(set) var ms = -1
    func mark(_ s: Date) { l.lock(); if ms < 0 { ms = Int(Date().timeIntervalSince(s) * 1000) }; l.unlock() }
}
