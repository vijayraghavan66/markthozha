import Foundation
import AppKit
import ThozhaCore
import ThozhaAX

/// Live acceptance against REAL providers and REAL apps. Keys come only from the
/// environment (THOZHA_GEMINI_KEY / THOZHA_OPENAI_KEY) and are never printed.
/// Usage: thozha-accept <routing|live|desktop|agents|browser|all>  → JSON on stdout.

let env = ProcessInfo.processInfo.environment
let secrets = MemorySecretStore()
if let k = env["THOZHA_GEMINI_KEY"] { try? secrets.set(k, for: "gemini") }
if let k = env["THOZHA_OPENAI_KEY"] { try? secrets.set(k, for: "openai") }
let offlineModes: Set<String> = ["skills", "browserctl", "guidedetect", "offline", "axprobe", "axfixture", "browserfetch", "awareness", "diaprobe", "scrollclick", "coding"]
let requestedMode = CommandLine.arguments.dropFirst().first ?? "all"
struct NoKey: ReasoningProvider { let name = "none"; func complete(system: String, user: String, effort: String) async throws -> ModelReply { throw ProviderError.missingKey("any") } }
let cliBase: ReasoningProvider? = env["THOZHA_USE_CODEX"] == "1" ? CLIReasoningProvider(tool: .codex) : nil
guard let base = cliBase ?? preferredProvider(secrets: secrets) ?? (offlineModes.contains(requestedMode) ? NoKey() : nil) else { print(#"{"error":"no provider key in env"}"#); exit(2) }
let tmp = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thz-accept-\(UUID().uuidString)"))
let ledger = UsageLedger(paths: tmp)
let provider = MeteredProvider(inner: base, ledger: ledger)
var report: [String: Any] = ["provider": base.name]
func ms(_ d: Date) -> Int { Int(Date().timeIntervalSince(d) * 1000) }

func routing() async {
    let cases: [(String, Route)] = [
        ("hi, how are you?", .chat),
        ("who made you?", .chat),
        ("in TextEdit, make a new document", .computer),
        ("build me a small python script that counts words in a file, with tests", .agents),
        ("what's on the front page of https://example.com ?", .browser),
        ("teach me how to make text bold in TextEdit step by step", .guide),
        ("where is the Bold button in TextEdit? just point to it", .show),
        ("enna panra? konjam help pannu", .chat),
        ("TextEdit la oru pudhu document open pannu", .computer),
        ("research the best note-taking apps for mac and write me a comparison doc", .agents),
    ]
    var rows: [[String: Any]] = []; var ok = 0
    for (u, want) in cases {
        let t = Date()
        do {
            let (i, _) = try await IntentRouter(provider: provider).route(history: "user: \(u)", identity: Identity.block(name: "Thozha"),
                                                                         runningApps: ["TextEdit", "Finder", "Safari"], memory: "")
            if i.route == want { ok += 1 }
            rows.append(["utterance": u, "want": want.rawValue, "got": i.route.rawValue, "ms": ms(t),
                         "reply_preview": String(i.reply.prefix(120))])
        } catch { rows.append(["utterance": u, "error": "\(error)"]) }
    }
    report["routing"] = ["correct": ok, "total": cases.count, "cases": rows]
}

func identity() async {
    var rows: [[String: Any]] = []
    for name in ["Thozha", "Friday"] {
        let r = try? await provider.complete(system: Identity.block(name: name), user: "What's your name and who developed you? One sentence.", effort: "low")
        rows.append(["name": name, "answer": r?.text ?? "error"])
    }
    report["identity"] = rows
}

func live() async {
    guard let key = secrets.get("gemini") else { report["live"] = "no gemini key"; return }
    var cfg = LiveSession.Config()
    cfg.system = Identity.block(name: "Thozha") + " Answer in one short sentence."
    cfg.tools = [LiveSession.delegateTool]
    let s = LiveSession(key: key, config: cfg)
    final class Box: @unchecked Sendable { var ready = false; var audioBytes = 0; var text = ""; var tool: String?; var done = false; var closed: String? ; var firstAudio: Int? }
    let b = Box(); let t0 = Date()
    s.onEvent = { e in
        switch e {
        case .ready: b.ready = true
        case .audio(let d): b.audioBytes += d.count; if b.firstAudio == nil { b.firstAudio = ms(t0) }
        case .modelText(let x): b.text += x
        case .toolCall(let id, let name, let args): b.tool = "\(name) \(args)"; s.respondTool(id: id, name: name, result: ["status": "started"])
        case .turnComplete: b.done = true
        case .closed(let w): b.closed = w
        default: break
        }
    }
    s.connect()
    for _ in 0..<100 where !b.ready && b.closed == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
    var out: [String: Any] = ["setup_ms": ms(t0), "ready": b.ready, "closed": b.closed ?? ""]
    if b.ready {
        let q = Date(); s.sendText("What's your name and who developed you?")
        for _ in 0..<200 where !b.done { try? await Task.sleep(nanoseconds: 100_000_000) }
        out["turn1"] = ["audio_bytes": b.audioBytes, "audio_seconds": Double(b.audioBytes) / 48000, "transcript": b.text, "ms": ms(q),
                        "first_audio_ms": b.firstAudio ?? -1, "closed_after": b.closed ?? ""]
        b.done = false; b.text = ""; b.audioBytes = 0
        let q2 = Date(); s.sendText("Please open TextEdit and make a new document for me.")
        for _ in 0..<200 where !b.done && b.tool == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        for _ in 0..<80 where !b.done { try? await Task.sleep(nanoseconds: 100_000_000) }
        out["turn2"] = ["tool_call": b.tool ?? "none", "transcript": b.text, "ms": ms(q2)]
        // Tamil voice-text turn
        b.done = false; b.text = ""
        s.sendText("Vanakkam! Unga peru enna?")
        for _ in 0..<200 where !b.done { try? await Task.sleep(nanoseconds: 100_000_000) }
        out["turn3_tanglish"] = ["transcript": b.text]
    }
    s.close(); report["live"] = out
}

/// Independent state probe via AppleScript (not the engine's own observation).
func probe(_ app: String) -> String {
    let script: String
    switch app {
    case "TextEdit": script = #"tell application "TextEdit" to return "docs=" & (count documents) & " font=" & (font of text of front document as string)"#
    case "Finder": script = #"tell application "Finder" to return "view=" & (current view of front window as string)"#
    default: return ""
    }
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", script]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
    try? p.run(); p.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Real Calculator via the generalized engine (no special-casing); independently read back via AX.
func calculator() async {
    guard AXEnvironment.trusted else { report["calculator"] = "accessibility not granted to this binary"; return }
    var rows: [[String: Any]] = []
    // Ordered so no objective can be "already satisfied" by the previous display.
    for (obj, want) in [("Clear the calculator, then calculate 125 divided by 5", "25"), ("Calculate 24 × 17", "408"),
                        ("Clear it and work out 19 plus 23", "42")] {
        let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
        e.requestApproval = { _, _ in false }
        let t = Date()
        let r = await e.run(objective: obj, app: "Calculator")
        let o = try? await AXEnvironment().observe(app: "Calculator")
        rows.append(["objective": obj, "status": r.status.rawValue, "summary": r.summary, "ms": ms(t),
                     "independent_display_shows_expected": o?.facts.contains("value:\(want)") ?? false,
                     "planner_calls": r.plannerCalls,
                     "trace": r.trace.map { "\($0.step.action) \($0.step.target) \($0.step.text ?? "") → \($0.outcome.rawValue) (\($0.ms)ms)" }])
    }
    report["calculator"] = rows
}

func desktop() async {
    guard AXEnvironment.trusted else { report["desktop"] = "accessibility not granted to this binary"; return }
    let objectives: [(String, String)] = [
        ("TextEdit", "Create a new document"),
        ("TextEdit", "FIXTURE"),
        ("TextEdit", "Select all the text and make it bold"),
        ("Finder", "Switch the front Finder window to list view"),
        ("TextEdit", "Make the document plain text"),
    ]
    var rows: [[String: Any]] = []
    for (app, obj) in objectives {
        if obj == "FIXTURE" {   // disposable rich-text document with content, for formatting objectives
            let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            p.arguments = ["-e", #"tell application "TextEdit" to make new document with properties {text:"Thozha acceptance fixture"}"#]
            p.standardOutput = Pipe(); p.standardError = Pipe()
            try? p.run(); p.waitUntilExit(); continue
        }
        NSWorkspace.shared.runningApplications.first { $0.localizedName == app }?.activate()
        // Pace objectives to stay within provider free-tier rate limits.
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
        e.requestApproval = { _, _ in false }
        let before = probe(app)
        let t = Date()
        let r = await e.run(objective: obj, app: app)
        let after = probe(app)
        rows.append(["app": app, "objective": obj, "status": r.status.rawValue, "summary": r.summary, "ms": ms(t),
                     "independent_before": before, "independent_after": after,
                     "planner_calls": r.plannerCalls, "observations": r.observations,
                     "trace": r.trace.map { "\($0.step.action) \($0.step.target) → \($0.outcome.rawValue) (\($0.ms)ms)" }])
    }
    report["desktop"] = rows
}

/// Remaining real-app objectives (typing, Finder navigation, follow-up), each independently probed.
func desktop2() async {
    guard AXEnvironment.trusted else { report["desktop2"] = "accessibility not granted to this binary"; return }
    let dir = NSHomeDirectory() + "/Desktop/ThozhaAcceptance"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    _ = osa(#"tell application "TextEdit" to make new document"#)
    let sentence = "Thozha types this sentence."
    let cases: [(String, String, String, () -> Bool)] = [
        ("TextEdit", "Type the sentence: \(sentence)", "",
         { osa(#"tell application "TextEdit" to return text of front document"#).contains(sentence) }),
        ("TextEdit", "Make the text you just typed bold", "Previous objective: typed “\(sentence)” into the front TextEdit document.",
         { osa(#"tell application "TextEdit" to return font of text of front document"#).localizedCaseInsensitiveContains("bold") }),
        ("Finder", "Open the folder ThozhaAcceptance on the Desktop in the front Finder window", "",
         { osa(#"tell application "Finder" to return POSIX path of (target of front window as alias)"#).hasSuffix("ThozhaAcceptance/") }),
        ("Calculator", "Do that again: calculate 24 × 17", "Previous objective: calculated 24 × 17 in Calculator.",
         { false }),   // replaced by an async AX read below
    ]
    var rows: [[String: Any]] = []
    for (app, obj, ctx, check) in cases {
        let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
        e.requestApproval = { _, _ in false }
        let t = Date()
        let r = await e.run(objective: obj, app: app, context: ctx)
        try? await Task.sleep(nanoseconds: 300_000_000)
        var indep = check()
        if app == "Calculator" { indep = ((try? await AXEnvironment().observe(app: "Calculator"))?.facts.contains("value:408")) ?? false }
        rows.append(["app": app, "objective": obj, "status": r.status.rawValue, "summary": r.summary, "ms": ms(t),
                     "independent_ok": indep, "planner_calls": r.plannerCalls, "observations": r.observations,
                     "trace": r.trace.map { "\($0.step.action) \($0.step.target) \($0.step.text ?? "") → \($0.outcome.rawValue) (\($0.ms)ms)" }])
    }
    report["desktop2"] = rows
}

func agents() async {
    let ws = tmp.root.appendingPathComponent("agent-ws")
    let tasks = TaskStore(paths: tmp)
    let t = Date()
    let id = await Supervisor(tasks: tasks, provider: provider, memory: MemoryStore(paths: tmp))
        .run(objective: "Write a Python file wordfreq.py with a function top_words(text, n) returning the n most common lowercase words, plus a few assert-based tests at the bottom under if __name__ == '__main__'.", conversation: "accept-conv", workspace: ws)
    let p = tasks.get(id)
    var out: [String: Any] = ["ms": ms(t), "state": p?.state.rawValue ?? "", "result": p?.result ?? "",
                              "children": tasks.children(of: id).map { ["role": $0.role, "state": $0.state.rawValue, "conv": $0.conversationID] },
                              "artifacts": p?.artifacts.map { URL(fileURLWithPath: $0).lastPathComponent } ?? []]
    // Independent check: actually run the deliverable.
    if let f = p?.artifacts.first(where: { $0.hasSuffix(".py") }) {
        let pr = Process(); pr.executableURL = URL(fileURLWithPath: "/usr/bin/python3"); pr.arguments = [f]
        let pipe = Pipe(); pr.standardOutput = pipe; pr.standardError = pipe
        try? pr.run(); pr.waitUntilExit()
        out["independent_run_exit"] = pr.terminationStatus
        out["independent_run_output"] = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile().prefix(400), as: UTF8.self)
    }
    report["agents"] = out
}

func browser() async {
    let t = Date()
    do {
        let page = try await BrowserReader.fetch(URL(string: "https://example.com")!)
        let r = try await BrowserReader.answer(objective: "What is this page for? One sentence.", page: page, provider: provider)
        report["browser"] = ["ms": ms(t), "title": page.title, "answer": r.text]
    } catch { report["browser"] = ["error": "\(error)"] }
}

func osa(_ s: String) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript"); p.arguments = ["-e", s]
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = Pipe()
    try? p.run(); p.waitUntilExit()
    return String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// Disposable production-AX smoke check. No model, credentials or user documents.
func axFixture() async {
    guard AXEnvironment.trusted else { report["ax_fixture"] = ["error": "Accessibility not granted"]; return }
    let ax = AXEnvironment()
    var out: [String: Any] = [:]
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-ax-fixture-\(UUID().uuidString)")
    let filename = "Thozha-AX-\(UUID().uuidString).txt"
    let file = dir.appendingPathComponent(filename)
    let windowToken = file.deletingPathExtension().lastPathComponent
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "Disposable fixture: ".write(to: file, atomically: true, encoding: .utf8)
        guard let url = AXEnvironment.installedURL("TextEdit") else { throw ObservationError.appNotFound("TextEdit") }
        let config = NSWorkspace.OpenConfiguration(); config.activates = true
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: config)
        var observation: Observation?
        for _ in 0..<30 {
            let o = try await ax.observe(app: "TextEdit")
            if o.window.contains(windowToken) { observation = o; break }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard let before = observation, let el = before.elements.first(where: { $0.role == "textarea" }) else {
            throw ObservationError.notReady("disposable TextEdit document")
        }
        let marker = "AX integration confirmed"
        let typed = try await ax.perform(PlanStep(action: "type", target: el.label, text: marker), on: el, in: before)
        let after = try await ax.observe(app: "TextEdit")
        guard after.window.contains(windowToken) else { throw ObservationError.notReady("fixture lost focus") }
        let saved = try await ax.perform(PlanStep(action: "key", target: "", text: "cmd+s"), on: nil, in: after)
        var contents = ""
        for _ in 0..<30 {
            contents = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            if contents.contains(marker) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        let independentlySaved = contents == "Disposable fixture: " + marker
        out["textedit"] = ["typed_dispatch": typed, "save_dispatch": saved, "saved_file_verified": independentlySaved]
        // Close only after checking both the fixture identity and its saved bytes.
        if independentlySaved, let latest = try? await ax.observe(app: "TextEdit"), latest.window.contains(windowToken) {
            _ = try? await ax.perform(PlanStep(action: "key", target: "", text: "cmd+w"), on: nil, in: latest)
        }
    } catch { out["textedit"] = ["error": "\(error)"] }
    // Calculator has state shared with the user; only test a process we launch.
    if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "Calculator" }) {
        out["calculator"] = ["skipped": "Calculator was already running"]
    } else {
        do {
            let app = try await AXEnvironment.ensureReady("Calculator")
            let o = try await ax.observe(app: "Calculator")
            guard let seven = o.elements.first(where: { $0.role == "button" && $0.label == "7" }) else { throw ObservationError.notReady("Calculator 7 button") }
            let pressed = try await ax.perform(PlanStep(action: "press", target: "7"), on: seven, in: o)
            let after = try await ax.observe(app: "Calculator")
            out["calculator"] = ["press_dispatch": pressed, "display_observed": after.has("value:7"), "note": "postcondition uses a fresh production AX observation"]
            _ = app.terminate()
        } catch { out["calculator"] = ["error": "\(error)"] }
    }
    report["ax_fixture"] = out
}

/// Reviewed-skill replay with zero provider calls, independently probed.
func skillReplay() async {
    guard AXEnvironment.trusted else { report["skills"] = "accessibility not granted"; return }
    let store = SkillStore(paths: tmp)
    let k = store.propose(name: "new note", from: [DemoEvent(app: "TextEdit", action: "menu", target: "File > New")])
    store.approve(k.id)
    final class NoProvider: ObjectivePlanner, @unchecked Sendable { var calls = 0
        func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan { calls += 1; throw ProviderError.malformed } }
    var rows: [[String: Any]] = []
    for run in 1...3 {
        NSWorkspace.shared.runningApplications.first { $0.localizedName == "TextEdit" }?.activate()
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard let (s, args) = store.matchWithArgs("thozha, new note please") else { rows.append(["error": "no match"]); break }
        let np = NoProvider()
        let e = ObjectiveEngine(env: AXEnvironment(), planner: np)
        let before = osa(#"tell application "TextEdit" to count documents"#)
        let t = Date()
        let r = await e.runFixed(try! store.instantiate(s, args), app: "TextEdit")
        let elapsed = ms(t)
        try? await Task.sleep(nanoseconds: 300_000_000)
        let after = osa(#"tell application "TextEdit" to count documents"#)
        rows.append(["run": run, "status": r.status.rawValue, "ms": elapsed, "planner_calls": np.calls, "observations": r.observations,
                     "independent_docs_before": before, "independent_docs_after": after])
    }
    report["skills"] = rows
}

/// Interactive browser control via scripting; independently re-read.
func browserControl() async {
    let bc = BrowserController(app: "Safari")
    var out: [String: Any] = [:]
    do {
        let t0 = Date()
        try bc.open(URL(string: "https://example.com/")!, newTab: true)
        var cur: BrowserTab?
        for _ in 0..<40 { try? await Task.sleep(nanoseconds: 250_000_000); cur = try bc.current(); if cur?.title.contains("Example") == true { break } }
        out["open_ms"] = ms(t0); out["active_after_open"] = ["title": cur?.title ?? "", "url": cur?.url ?? ""]
        try bc.open(URL(string: "https://www.iana.org/help/example-domains")!, newTab: false)
        for _ in 0..<40 { try? await Task.sleep(nanoseconds: 250_000_000); cur = try bc.current(); if cur?.url.contains("iana.org") == true { break } }
        out["navigated_url"] = cur?.url ?? ""
        try bc.back()
        for _ in 0..<40 { try? await Task.sleep(nanoseconds: 250_000_000); cur = try bc.current(); if cur?.url.contains("example.com") == true { break } }
        out["after_back_url"] = cur?.url ?? ""
        let n0 = try bc.tabs().count
        if let c = try bc.current() { try bc.close(tab: c.index) }
        try? await Task.sleep(nanoseconds: 400_000_000)
        out["tabs_before_close"] = n0; out["tabs_after_close"] = (try? bc.tabs().count) ?? -1
        // Independent probe (direct AppleScript, not the controller).
        out["independent_safari_tab_count"] = osa(#"tell application "Safari" to if (count windows) > 0 then return count tabs of front window"#)
    } catch { out["error"] = "\(error)" }
    report["browser_control"] = out
}

/// Guide-me completion detection on a real app. The "user" action here is
/// performed by an AppleScript stand-in (labelled as such); real user
/// participation is still required for user acceptance.
func guideDetect() async {
    guard AXEnvironment.trusted else { report["guide_detect"] = "accessibility not granted"; return }
    let env = AXEnvironment()
    _ = osa(#"tell application "TextEdit" to activate"#)
    try? await Task.sleep(nanoseconds: 500_000_000)
    guard let before = try? await env.observe(app: "TextEdit") else { report["guide_detect"] = "observe failed"; return }
    let wins = before.elements.filter { $0.role == "window" }.map(\.label)
    let step = GuideStep(instruction: "Create a new document (File > New)", target: "File > New", expect: nil, finished: false)
    // No change yet → must not be detected as completed.
    let idle = try? await env.observe(app: "TextEdit")
    let falsePositive = idle.map { GuideSession.userCompleted(step: step, before: before, after: $0) } ?? true
    let t0 = Date()
    _ = osa(#"tell application "TextEdit" to make new document"#)    // stand-in for the user's action
    var detected = false; var detectMs = -1
    for _ in 0..<30 {
        try? await Task.sleep(nanoseconds: 200_000_000)
        if let now = try? await env.observe(app: "TextEdit"), GuideSession.userCompleted(step: step, before: before, after: now) { detected = true; detectMs = ms(t0); break }
    }
    report["guide_detect"] = ["windows_before": wins.count, "false_positive_without_action": falsePositive,
                              "detected_after_action": detected, "detect_ms": detectMs, "user_action": "AppleScript stand-in (not a human)"]
}

/// Comparable workload to hybrid/prototype eeb9967: same objectives, production engine,
/// per-conversation ExecutionHistory for follow-ups, independent AX/file read-back.
func parity() async {
    guard AXEnvironment.trusted else { report["parity"] = "accessibility not granted to this binary"; return }
    let history = ExecutionHistory(); let conv = "parity-\(UUID().uuidString.prefix(6))"
    let dir = NSHomeDirectory() + "/Desktop/ThozhaAcceptance"
    try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let saveName = "parity-\(Int(Date().timeIntervalSince1970)).txt"
    let sentence = "Thozha parity sentence \(Int.random(in: 1000...9999))."
    _ = osa(#"tell application "Calculator" to quit"#); try? await Task.sleep(nanoseconds: 800_000_000)
    let only = env["THOZHA_PARITY_ONLY"].flatMap(Int.init)
    let cases: [(String, String, () async -> Bool)] = [
        ("Calculator", "Calculate 37 × 46", { ((try? await AXEnvironment().observe(app: "Calculator"))?.facts.contains("value:1702")) ?? false }),
        ("Calculator", "Do that again but with 52 instead of 37", { ((try? await AXEnvironment().observe(app: "Calculator"))?.facts.contains("value:2392")) ?? false }),
        ("TextEdit", "Create a new document and type: \(sentence)", { osa(#"tell application "TextEdit" to return text of front document"#).contains(sentence) }),
        ("TextEdit", "Now save it as \(saveName) in the ThozhaAcceptance folder on the Desktop", {
            (try? String(contentsOfFile: dir + "/" + saveName, encoding: .utf8))?.contains(sentence) ?? false }),
    ]
    var rows: [[String: Any]] = []
    for (n, (app, obj, check)) in cases.enumerated() where only == nil || n < only! {
        let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
        e.requestApproval = { _, _ in false }
        let t = Date()
        let r = await e.run(objective: obj, app: app, context: history.contextBlock(conv))
        let total = ms(t)
        history.record(conv, objective: obj, app: app, result: r)
        try? await Task.sleep(nanoseconds: 400_000_000)
        let indep = await check()
        let gaps = r.interActionMs.sorted()
        rows.append(["app": app, "objective": obj, "status": r.status.rawValue, "independent_ok": indep, "total_ms": total,
                     "first_action_ms": r.firstActionMs ?? -1, "planner_ms": r.plannerMs, "planner_calls": r.plannerCalls,
                     "observations": r.observations, "inter_action_ms": gaps,
                     "median_gap_ms": gaps.isEmpty ? -1 : gaps[gaps.count / 2], "summary": r.summary,
                     "trace": r.trace.map { "\($0.step.action) \($0.step.target) \($0.step.text ?? "") → \($0.outcome.rawValue) (\($0.ms)ms)" }])
    }
    report["parity"] = rows
}

let mode = CommandLine.arguments.dropFirst().first ?? "all"
let sem = DispatchSemaphore(value: 0)
Task {
    if mode == "axprobe" { report["accessibility_trusted"] = AXEnvironment.trusted }
    if mode == "provider" {
        let t = Date()
        do {
            let reply = try await provider.complete(system: "Answer without tools. Return only the integer.",
                                                    user: "Compute 19 * 7 - 8.", effort: "low")
            report["provider_probe"] = ["verified": reply.text.trimmingCharacters(in: .whitespacesAndNewlines) == "125", "ms": ms(t)]
        } catch {
            report["provider_probe"] = ["verified": false, "ms": ms(t), "error": "\(error)"]
        }
    }
    if mode == "team-desktop" { report["team_desktop"] = await teamDesktop(provider: provider, root: tmp.root) }
    if mode == "team-agents" { report["team_agents"] = await teamAgents(provider: provider, paths: tmp) }
    if mode == "axfixture" { await axFixture() }
    if mode == "coding" { report["coding"] = await codingAcceptance(paths: tmp) }
    if mode == "browserfetch" {
        do {
            let page = try await BrowserReader.fetch(URL(string: "https://example.com/")!)
            report["browser_fetch"] = ["url": page.url, "title": page.title,
                                       "contains_expected_text": page.text.localizedCaseInsensitiveContains("documentation examples"),
                                       "redirects": "unsupported"]
        } catch { report["browser_fetch"] = ["error": "\(error)", "redirects": "unsupported"] }
    }
    if mode == "routing" || mode == "all" { await routing(); await identity() }
    if mode == "live" || mode == "all" { await live() }
    if mode == "browser" || mode == "all" { await browser() }
    if mode == "agents" || mode == "all" { await agents() }
    if mode == "desktop" { await desktop() }
    if mode == "calculator" { await calculator() }
    if mode == "desktop2" { await desktop2() }
    if mode == "parity" { await parity() }
    if mode == "savepanel" { await savePanelProbe() }
    if mode == "awareness" { let sn = await DesktopAwareness.snapshot(); report["awareness"] = sn.toolResult(maxTabs: 3); report["summary"] = sn.promptSummary }
    if mode == "diaprobe" {
        if let o = try? await AXEnvironment().observe(app: "Dia") {
            report["dia_text"] = o.elements.filter { ["textarea", "textfield"].contains($0.role) }.map { "\($0.role) “\($0.label)” value=\(($0.value ?? "").prefix(40)) frame=\($0.frame)" }
            report["dia_count"] = o.elements.count; report["window"] = o.window
        }
    }
    if mode == "dia" { report["dia"] = await diaAcceptance() }
    if mode == "scrollclick" { report["scrollclick"] = await scrollClickAcceptance() }
    if mode == "skills" || mode == "offline" { await skillReplay() }
    if mode == "browserctl" || mode == "offline" { await browserControl() }
    if mode == "guidedetect" || mode == "offline" { await guideDetect() }
    let u = ledger.current()
    report["usage"] = ["calls": u.calls, "tokens_in": u.tokensIn, "tokens_out": u.tokensOut]
    let d = try! JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
    print(String(decoding: d, as: UTF8.self))
    sem.signal()
}
sem.wait()
