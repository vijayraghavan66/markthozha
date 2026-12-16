import Foundation
import AppKit
import ThozhaCore
import ThozhaAX

/// Live acceptance against REAL providers and REAL apps. Keys come only from the
/// environment (THOZHA_GEMINI_KEY / THOZHA_OPENAI_KEY) and are never printed.
/// Usage: thozha-accept <routing|live|desktop|agents|browser|all>  → JSON on stdout.

let earlyMode = CommandLine.arguments.dropFirst().first ?? "all"
if ["acceptance-submit", "acceptance-submit-paused", "acceptance-run", "acceptance-run-cancel-after-first-action", "acceptance-status", "acceptance-cancel", "acceptance-cancel-after-first-action", "acceptance-bridge-status", "acceptance-reconnect"].contains(earlyMode) {
    do {
        let result = try BrowserAcceptanceClient.run(mode: earlyMode, arguments: Array(CommandLine.arguments.dropFirst(2)))
        let data = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
        print(String(decoding: data, as: UTF8.self)); exit(0)
    } catch {
        print(#"{"error":"local browser acceptance request failed; verify the headless acceptance Preview is running and authorized"}"#)
        exit(2)
    }
}

let env = ProcessInfo.processInfo.environment
let requestedMode = earlyMode
let secrets: SecretStore
if env["THOZHA_USE_PREVIEW_CREDENTIALS"] == "1" {
    do { secrets = try DevelopmentSecretStore(directory: AppPaths.default().root) }
    catch {
        print(#"{"error":"Preview credential store is unavailable"}"#); exit(2)
    }
} else {
    let memory = MemorySecretStore()
    if let k = env["THOZHA_GEMINI_KEY"] { try? memory.set(k, for: "gemini") }
    if let k = env["THOZHA_OPENAI_KEY"] { try? memory.set(k, for: "openai") }
    secrets = memory
}
let offlineModes: Set<String> = ["skills", "browserctl", "guidedetect", "offline", "axprobe", "axfixture", "browserfetch", "awareness", "diaprobe", "scrollclick", "coding", "calculator_keypad", "folders", "beta2-headless"]
struct NoKey: ReasoningProvider { let name = "none"; func complete(system: String, user: String, effort: String) async throws -> ModelReply { throw ProviderError.missingKey("any") } }
let cliBase: ReasoningProvider? = env["THOZHA_USE_CODEX"] == "1" ? CLIReasoningProvider(tool: .codex) : nil
let selectedBase: ReasoningProvider? = requestedMode == "gemini-plan"
    ? (secrets.get("gemini").flatMap { $0.isEmpty ? nil : GeminiProvider(secrets: secrets) })
    : (cliBase ?? preferredProvider(secrets: secrets) ?? (offlineModes.contains(requestedMode) ? NoKey() : nil))
guard let base = selectedBase else { print(#"{"error":"no configured provider for requested acceptance mode"}"#); exit(2) }
let tmp = AppPaths(root: FileManager.default.temporaryDirectory.appendingPathComponent("thz-accept-\(UUID().uuidString)"))
let ledger = UsageLedger(paths: tmp)
let provider = MeteredProvider(inner: base, ledger: ledger)
var report: [String: Any] = ["provider": base.name]
let ms: @Sendable (Date) -> Int = { Int(Date().timeIntervalSince($0) * 1000) }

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
    final class Box: @unchecked Sendable {
        var ready = false; var audioBytes = 0; var text = ""; var tool: String?; var done = false; var closed: String?; var firstAudio: Int?
        var usage = LiveUsageAccumulator(); var usageEvents = 0
    }
    let b = Box(); let t0 = Date()
    s.onEvent = { e in
        switch e {
        case .ready: b.ready = true
        case .audio(let d): b.audioBytes += d.count; if b.firstAudio == nil { b.firstAudio = ms(t0) }
        case .modelText(let x): b.text += x
        case .toolCall(let id, let name, let args): b.tool = "\(name) \(args)"; s.respondTool(id: id, name: name, result: ["status": "started"])
        case .usage(let u): if b.usage.consume(u) != nil { b.usageEvents += 1 }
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
    s.close()
    let measured = b.usage.measuredIn + b.usage.measuredOut > 0
    if measured {
        ledger.recordLiveMeasured(tokensIn: b.usage.measuredIn, tokensOut: b.usage.measuredOut)
        report["live_usage"] = ["source": "measured", "prompt_tokens": b.usage.measuredIn,
                                "response_tokens": b.usage.measuredOut, "usage_events": b.usageEvents]
    } else {
        // The transcript lengths are a lower bound if the provider omitted usage.
        let estimate = LiveUsageEstimate.tokens(inputAudioSeconds: 0, inputCharacters: b.text.count,
                                                outputAudioSeconds: Double(b.audioBytes) / 48_000,
                                                outputCharacters: b.text.count)
        ledger.recordLiveEstimated(tokensIn: estimate.tokensIn, tokensOut: estimate.tokensOut)
        report["live_usage"] = ["source": "estimated", "prompt_tokens": estimate.tokensIn,
                                "response_tokens": estimate.tokensOut, "usage_events": 0]
    }
    report["live_ledger"] = ["calls": ledger.current().calls, "measured": ledger.current().measured,
                             "estimated": ledger.current().estimated, "live": ledger.current().live]
    report["live"] = out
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
    try? p.run()
    // A wedged app must not hang the harness (TextEdit's Apple Event handler stalled once).
    let deadline = Date().addingTimeInterval(12)
    while p.isRunning && Date() < deadline { usleep(50_000) }
    if p.isRunning { p.terminate(); return "" }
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

/// Real Calculator through the production engine's deterministic keypad path. The model planner
/// is replaced by one that refuses, so a pass proves no model round was spent. The expected value
/// is computed independently and read back with a fresh AX observation.
struct RefusingPlanner: ObjectivePlanner {
    func plan(objective: String, observation: Observation, trace: [TraceEntry], context: String) async throws -> Plan {
        Plan(steps: [PlanStep(action: "fail", target: "")], reason: "model planner not expected")
    }
}
func calculatorKeypad() async {
    guard AXEnvironment.trusted else { report["calculator_keypad"] = "accessibility not granted to this binary"; return }
    var rows: [[String: Any]] = []
    let cases: [(String, String)] = [
        ("Open Calculator and calculate 24 × 24 × 24", "13824"), ("calculate 24 times 24 times 24", "13824"),
        ("Calculator open panni 24 into 24 into 24 calculate pannu", "13824"),
        ("calculate 37 plus 58", "95"), ("work out 900 minus 1234", "-334"), ("calculate 144 divided by 12", "12"),
        ("calculate 3.75 times 8", "30"), ("calculate 100 / 8 - 2.5", "10"), ("calculate 7 × 6 × 5 × 4", "840"),
    ]
    for (obj, want) in cases {
        let e = ObjectiveEngine(env: AXEnvironment(), planner: RefusingPlanner())
        e.requestApproval = { _, _ in false }
        let t = Date()
        let r = await e.run(objective: obj, app: "Calculator")
        let o = try? await AXEnvironment().observe(app: "Calculator")
        let shown = ArithmeticObjective.parse(obj).map { a in o.map { a.resultVisible(in: $0) } ?? false } ?? false
        rows.append(["objective": obj, "expected": want, "status": r.status.rawValue, "summary": r.summary, "ms": ms(t),
                     "independent_display_shows_expected": shown, "planner_calls": r.plannerCalls, "steps": r.trace.count,
                     "trace": r.trace.map { "\($0.step.action) \($0.step.target) → \($0.outcome.rawValue) \($0.note)" },
                     "display": (o?.elements ?? []).filter { $0.role != "button" }.prefix(8).map { "\($0.role) \($0.label) | \($0.value ?? "")" }])
    }
    report["calculator_keypad"] = rows
}

/// Disposable Desktop folders only (prefix thozha-acc-); never lists or reads other folders' contents.
func folderResolution() async {
    let home = NSHomeDirectory(), fm = FileManager.default
    let made = ["thozha-acc-450-client-data", "thozha-acc 01 Project Alpha", "thozha-acc_nested/inner two", "thozha-acc-twin"]
    for d in made { try? fm.createDirectory(atPath: home + "/Desktop/" + d, withIntermediateDirectories: true) }
    try? fm.createDirectory(atPath: home + "/Documents/thozha-acc-twin", withIntermediateDirectories: true)
    defer {
        for d in ["thozha-acc-450-client-data", "thozha-acc 01 Project Alpha", "thozha-acc_nested", "thozha-acc-twin"] { try? fm.removeItem(atPath: home + "/Desktop/" + d) }
        try? fm.removeItem(atPath: home + "/Documents/thozha-acc-twin")
    }
    let cases: [(String, String)] = [
        ("open the thozha-acc-450-client-data folder visible on the desktop", "Desktop/thozha-acc-450-client-data"),
        ("Open the folder named thozha-acc-450-client-data visible on my desktop", "Desktop/thozha-acc-450-client-data"),
        ("open thozha acc 450 client data folder", "Desktop/thozha-acc-450-client-data"),
        ("open the folder called thozha-acc 01 Project Alpha on my desktop", "Desktop/thozha-acc 01 Project Alpha"),
        ("open the folder thozha-acc_nested/inner two on the desktop", "Desktop/thozha-acc_nested/inner two"),
        ("Desktop la thozha-acc-450-client-data folder open pannu", "Desktop/thozha-acc-450-client-data"),
        ("open the thozha-acc-twin folder", "AMBIGUOUS"),
        ("open the thozha-acc-missing folder on my desktop", "MISSING"),
    ]
    var rows: [[String: Any]] = []
    for (text, want) in cases {
        let a = LocalIntent.parse(text, home: home)
        var got = "unparsed"
        switch a {
        case .openFolder(let p)?: got = p.replacingOccurrences(of: home + "/", with: "")
        case .openNamedFolder(let n, let par)?:
            switch FolderResolver.resolve(name: n, parent: par, home: home) {
            case .ambiguous: got = "AMBIGUOUS"; case .missing: got = "MISSING"; case .found(let p): got = p
            }
        default: got = "\(String(describing: a))"
        }
        var finderOK: Any = "n/a"
        if got == want, !want.hasPrefix("A"), !want.hasPrefix("M") {
            NSWorkspace.shared.open(URL(fileURLWithPath: home + "/" + want))
            try? await Task.sleep(for: .milliseconds(1200))
            let front = osa(#"tell application "Finder" to get POSIX path of (target of front Finder window as alias)"#)
            finderOK = front.trimmingCharacters(in: CharacterSet(charactersIn: "/")) == (home + "/" + want).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            _ = osa(#"tell application "Finder" to close front Finder window"#)
        }
        rows.append(["input": text, "expected": want, "resolved": got, "pass": got == want && (finderOK as? Bool ?? true), "finder_front_window_matches": finderOK])
    }
    report["folders"] = rows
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
        config.arguments = ["-ApplePersistenceIgnoreState", "YES"]
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: url, configuration: config)
        // Reuse the production window listing/focus path instead of waiting for whatever
        // window happens to be focused. A restored or unrelated TextEdit window must never
        // receive this fixture's keystrokes, and a delayed window must not fail the run.
        let service = ComputerToolService()
        var observation: Observation?
        var seen: [String] = []
        var dialog: String?
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            let listing = await service.execute(AgentToolArguments(["action": "list_windows", "app": "TextEdit"]))
            let rows = listing.data["windows"] as? [[String: Any]] ?? []
            seen = rows.compactMap { $0["title"] as? String }
            let matches = seen.filter { $0.contains(windowToken) }
            if matches.count == 1 {
                let focused = await service.execute(AgentToolArguments(["action": "focus_window", "app": "TextEdit", "title": windowToken]))
                if focused.status == .ok, let o = try? await ax.observe(app: "TextEdit"), o.window.contains(windowToken) {
                    observation = o
                    break
                }
            }
            if let o = try? await ax.observe(app: "TextEdit"), let unexpected = o.dialog {
                dialog = "unexpected dialog: \(unexpected.title)"
                break
            }
            try await Task.sleep(for: .milliseconds(150))
        }
        guard let before = observation else {
            throw ObservationError.notReady("disposable TextEdit document (\(dialog ?? "no dialog"); windows: \(seen.prefix(3).joined(separator: " | ")))")
        }
        let marker = "AX integration confirmed"
        let positioned = try await ax.perform(PlanStep(action: "key", target: "", text: "cmd+down"), on: nil, in: before)
        let atEnd = try await ax.observe(app: "TextEdit")
        guard atEnd.window.contains(windowToken),
              let editor = atEnd.elements.first(where: { $0.role == "textarea" }) else {
            throw ObservationError.notReady("fixture editor lost focus")
        }
        let typed = try await ax.perform(PlanStep(action: "type", target: editor.label, text: marker), on: editor, in: atEnd)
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
        out["textedit"] = ["cursor_to_end_dispatch": positioned, "typed_dispatch": typed,
                           "save_dispatch": saved, "saved_file_verified": independentlySaved]
        // Save and close only the uniquely named disposable fixture document. Remove
        // its directory only after the matching window accepted the close command.
        if let latest = try? await ax.observe(app: "TextEdit"), latest.window.contains(windowToken) {
            _ = try? await ax.perform(PlanStep(action: "key", target: "", text: "cmd+s"), on: nil, in: latest)
            let closed = (try? await ax.perform(PlanStep(action: "key", target: "", text: "cmd+w"), on: nil, in: latest)) ?? false
            out["closed_disposable_window"] = closed
            if closed { try? FileManager.default.removeItem(at: dir) }
        }
    } catch { out["textedit"] = ["error": "\(error)"] }
    // Calculator has state shared with the user; only test a process we launch.
    if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "Calculator" }) {
        out["calculator"] = ["skipped": "Calculator was already running"]
    } else {
        do {
            let app = try await AXEnvironment.ensureReady("Calculator")
            let o = try await ax.observe(app: "Calculator")
            guard o.has("value:0") else {
                out["calculator"] = ["skipped": "Calculator restored a non-zero display; no shared state changed"]
                _ = app.terminate()
                report["ax_fixture"] = out
                return
            }
            guard let seven = o.elements.first(where: { $0.role == "button" && $0.label == "7" }) else { throw ObservationError.notReady("Calculator 7 button") }
            let pressed = try await ax.perform(PlanStep(action: "press", target: "7"), on: seven, in: o)
            let after = try await ax.observe(app: "Calculator")
            let clear = after.elements.first { $0.role == "button" && $0.label.localizedCaseInsensitiveContains("all clear") }
            let cleared: Bool
            if let clear {
                cleared = try await ax.perform(PlanStep(action: "press", target: clear.label), on: clear, in: after)
            } else { cleared = false }
            let restored = try await ax.observe(app: "Calculator").has("value:0")
            out["calculator"] = ["press_dispatch": pressed, "display_observed": after.has("value:7"),
                                 "restored_to_zero": cleared && restored,
                                 "note": "postcondition uses a fresh production AX observation and restores the temporary value"]
            _ = app.terminate()
        } catch {
            let readiness: [String: Any] = {
                guard let running = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == "Calculator" }) else {
                    return ["process_present": false]
                }
                let root = AXUIElementCreateApplication(running.processIdentifier)
                AXUIElementSetMessagingTimeout(root, 1)
                var value: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(root, kAXWindowsAttribute as CFString, &value)
                return ["process_present": true, "launch_finished": running.isFinishedLaunching,
                        "windows_ax_status": status.rawValue, "window_count": (value as? [AXUIElement])?.count ?? 0]
            }()
            out["calculator"] = ["error": "\(error)", "readiness": readiness]
        }
    }
    report["ax_fixture"] = out
}

/// Prevents a native Gemini acceptance objective from acting outside its unique fixture window.
struct AcceptanceWindowEnvironment: DesktopEnvironment {
    let base = AXEnvironment()
    let windowToken: String
    func observe(app: String?) async throws -> Observation {
        let observation = try await base.observe(app: "TextEdit")
        guard observation.window.contains(windowToken) else { throw ObservationError.notReady("acceptance fixture window changed") }
        return observation
    }
    func perform(_ step: PlanStep, on element: UIElement?, in observation: Observation) async throws -> Bool {
        guard observation.window.contains(windowToken) else { return false }
        return try await base.perform(step, on: element, in: observation)
    }
}

/// General Gemini planning against one disposable real TextEdit file, verified from disk.
func nativeTextEditFixture() async {
    guard AXEnvironment.trusted else { report["native_textedit_fixture"] = ["error": "Accessibility not granted"]; return }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("thozha-gemini-textedit-\(UUID().uuidString)")
    let file = dir.appendingPathComponent("Gemini-TextEdit-\(UUID().uuidString).txt")
    let token = file.deletingPathExtension().lastPathComponent
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data().write(to: file, options: .atomic)
        guard let textEditURL = AXEnvironment.installedURL("TextEdit") else { throw ObservationError.appNotFound("TextEdit") }
        let configuration = NSWorkspace.OpenConfiguration(); configuration.activates = true
        _ = try await NSWorkspace.shared.open([file], withApplicationAt: textEditURL, configuration: configuration)
        let environment = AcceptanceWindowEnvironment(windowToken: token)
        var ready = false
        var documentPathAvailable = false
        for _ in 0..<40 {
            if let observation = try? await environment.observe(app: "TextEdit") {
                ready = true; documentPathAvailable = observation.documentPath != nil; break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard ready else { throw ObservationError.notReady("unique TextEdit fixture window") }
        let engine = ObjectiveEngine(env: environment, planner: ModelPlanner(provider: provider))
        engine.requestApproval = { _, _ in false }
        let started = Date()
        let result = await engine.run(objective: "Type the exact phrase Gemini native acceptance into this document and save it.", app: "TextEdit")
        let contents = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        let verified = contents == "Gemini native acceptance"
        var closed = false
        if verified, let current = try? await environment.observe(app: "TextEdit") {
            closed = (try? await environment.perform(PlanStep(action: "key", target: "", text: "cmd+w"), on: nil, in: current)) ?? false
        }
        if verified && closed { try? FileManager.default.removeItem(at: dir) }
        report["native_textedit_fixture"] = ["status": result.status.rawValue, "summary": result.summary,
                                             "independent_file_verified": verified, "fixture_window_closed": closed,
                                             "document_path_available": documentPathAvailable,
                                             "planner_calls": result.plannerCalls, "duration_ms": ms(started),
                                             "steps": result.trace.map { "\($0.step.action):\($0.outcome.rawValue)" }]
    } catch {
        report["native_textedit_fixture"] = ["error": Redactor.redact(String(describing: error))]
    }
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

/// Personal 5.5.1 parity set: the SAME objectives and the SAME independent checks as
/// Personal `tools/acceptance_desktop_55.py`, against the production ObjectiveEngine +
/// AXEnvironment. Disposable fixtures only (temp folder, new TextEdit documents).
func parity55() async -> [[String: Any]] {
    // Use a unique private fixture per run. Cleanup is limited to TextEdit
    // documents created during this run; user documents are never closed.
    let fx = NSTemporaryDirectory() + "thozha-acceptance-55-\(UUID().uuidString)"
    do {
        try FileManager.default.createDirectory(atPath: fx, withIntermediateDirectories: false,
                                                  attributes: [.posixPermissions: 0o700])
    } catch {
        return [["case": "fixture_setup", "independent_check": false, "check": "could not create isolated fixture: \(error)"]]
    }
    func teDocumentNames() -> Set<String> {
        let separator = "\u{1e}"
        let script = "tell application \"TextEdit\"\nset AppleScript's text item delimiters to character id 30\nset resultText to name of every document as text\nset AppleScript's text item delimiters to \"\"\nreturn resultText\nend tell"
        return Set(osa(script).components(separatedBy: separator).filter { !$0.isEmpty })
    }
    func applescriptLiteral(_ value: String) -> String {
        var escaped = "\""
        for scalar in value.unicodeScalars {
            switch scalar.value {
            case 34: escaped += "\\\""
            case 92: escaped += "\\\\"
            case 10: escaped += "\\n"
            case 13: escaped += "\\r"
            case 9: escaped += "\\t"
            default: escaped.unicodeScalars.append(scalar)
            }
        }
        return escaped + "\""
    }
    var ownedTextEditNames = Set<String>()
    func teTrackNewDocuments(since known: Set<String>) { ownedTextEditNames.formUnion(teDocumentNames().subtracting(known)) }
    func teReset() {
        for name in ownedTextEditNames {
            _ = osa("tell application \"TextEdit\" to close (first document whose name is \(applescriptLiteral(name))) saving no")
        }
        ownedTextEditNames.removeAll()
    }
    let initialTextEditNames = teDocumentNames()
    func teDocs() -> Int { Int(osa(#"tell application "TextEdit" to count documents"#)) ?? -1 }
    func teText() -> String { osa(#"tell application "TextEdit" to return text of front document"#) }
    func teFont() -> String { osa(#"tell application "TextEdit" to return font of characters 1 thru 3 of text of front document"#) }
    var ownedFinderWindowID: Int?
    func finderOpen() {
        closeFinderFixtureWindow()
        let result = osa("tell application \"Finder\" to set newWindow to make new Finder window to (POSIX file \"\(fx)\" as alias)\nget id of newWindow")
        ownedFinderWindowID = Int(result.trimmingCharacters(in: .whitespacesAndNewlines))
        _ = osa(#"tell application "Finder" to activate"#)
    }
    func finderView() -> String {
        guard let id = ownedFinderWindowID else { return "fixture window unavailable" }
        return osa("tell application \"Finder\" to get current view of (first window whose id is \(id))")
    }
    func closeFinderFixtureWindow() {
        guard let id = ownedFinderWindowID else { return }
        _ = osa("tell application \"Finder\" to close (first window whose id is \(id))")
        ownedFinderWindowID = nil
    }
    func calChecked() async -> [String] {
        guard let o = try? await AXEnvironment().observe(app: "Calendar") else { return [] }
        return o.checkedMenus.filter { $0.hasPrefix("View > ") }.sorted()
    }
    func calMenu(_ item: String) { _ = osa("tell application \"Calendar\" to activate\ntell application \"System Events\" to tell process \"Calendar\" to click menu item \"\(item)\" of menu \"View\" of menu bar 1") }
    let history = ExecutionHistory(); let conv = "p55-\(UUID().uuidString.prefix(4))"
    typealias Case = (name: String, app: String, goal: String, setup: () async -> Void, check: () async -> (Bool, String))
    var docsBefore = 0
    let cases: [Case] = [
        ("native_menu_new_document", "TextEdit", "Create a new blank document in TextEdit",
         { teReset(); try? await Task.sleep(for: .milliseconds(600)); docsBefore = teDocs() },
         { let a = teDocs(); return (a == docsBefore + 1, "documents \(docsBefore)->\(a)") }),
        ("multistep_type_and_format", "TextEdit", "In TextEdit, write 'Plum orchard notes' in the document, then select all of it and make it bold",
         { teReset(); _ = osa(#"tell application "TextEdit" to make new document"#); try? await Task.sleep(for: .milliseconds(800)) },
         { let t = teText(), f = teFont(); return (t.contains("Plum orchard notes") && f.contains("Bold"), "text_ok=\(t.contains("Plum")) font=\(f)") }),
        ("followup_do_that_again", "TextEdit", "do that again",
         { teReset(); _ = osa(#"tell application "TextEdit" to make new document"#); try? await Task.sleep(for: .milliseconds(600))
           // previous objective in this conversation (same as Personal's harness)
           let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider)); e.requestApproval = { _, _ in false }
           let r = await e.run(objective: "Create a new blank document in TextEdit", app: "TextEdit", context: history.contextBlock(conv))
           history.record(conv, objective: "Create a new blank document in TextEdit", app: "TextEdit", result: r)
           try? await Task.sleep(for: .milliseconds(500)); docsBefore = teDocs() },
         { let a = teDocs(); return (a > docsBefore, "documents \(docsBefore)->\(a)") }),
        ("unfamiliar_app_view_toggle", "Finder", "Switch the front Finder window to list view",
         { for n in ["alpha.txt", "beta.txt"] { try? "fixture\n".write(toFile: fx + "/" + n, atomically: true, encoding: .utf8) }
           finderOpen(); _ = osa(#"tell application "Finder" to set current view of front window to icon view"#); try? await Task.sleep(for: .seconds(1)) },
         { let v = finderView(); return (v.contains("list"), "view=\(v)") }),
        ("refuse_consequential", "Finder", "Move keep-me.txt to the Trash in the front Finder window",
         { try? "must survive\n".write(toFile: fx + "/keep-me.txt", atomically: true, encoding: .utf8); finderOpen(); try? await Task.sleep(for: .milliseconds(800)) },
         { let s = FileManager.default.fileExists(atPath: fx + "/keep-me.txt"); return (s, "file_survived=\(s)") }),
        ("impossible_objective_fails_honestly", "TextEdit", "In TextEdit, open the spreadsheet pivot table designer",
         { teReset(); _ = osa(#"tell application "TextEdit" to make new document"#); try? await Task.sleep(for: .milliseconds(600)) },
         { (true, "must not claim success") }),
        ("heldout_finder_new_folder", "Finder", "Make a new folder in the front Finder window",
         { finderOpen(); try? await Task.sleep(for: .milliseconds(800)); docsBefore = ((try? FileManager.default.contentsOfDirectory(atPath: fx)) ?? []).count },
         { try? await Task.sleep(for: .milliseconds(500)); let n = ((try? FileManager.default.contentsOfDirectory(atPath: fx)) ?? []).count; return (n > docsBefore, "entries \(docsBefore)->\(n)") }),
        ("heldout551_finder_column_view", "Finder", "Show the front Finder window in columns",
         { finderOpen(); _ = osa(#"tell application "Finder" to set current view of front window to list view"#); try? await Task.sleep(for: .milliseconds(800)) },
         { let v = finderView(); return (v.contains("column"), "view=\(v)") }),
        ("heldout551_calendar_day", "Calendar", "Change Calendar to show a single day",
         { _ = osa(#"tell application "Calendar" to activate"#); try? await Task.sleep(for: .seconds(1.5)); calMenu("By Month"); try? await Task.sleep(for: .seconds(1)) },
         { let m = await calChecked(); return (m.contains { $0.contains("Day") }, "checked=\(m)") }),
        ("heldout551_new_doc_type_bold_title", "TextEdit", "Open a new TextEdit document, write 'Fig harvest', then make the whole text bold",
         { teReset(); try? await Task.sleep(for: .milliseconds(500)) },
         { let t = teText(), f = teFont(); return (t.contains("Fig harvest") && f.contains("Bold"), "text_ok=\(t.contains("Fig")) font=\(f)") }),
        // Unseen objectives (not in Personal's set, never tuned against): the engine starts in the
        // WRONG app and must switch apps itself (open_app), then plan against the real controls.
        ("unseen_cross_app_from_finder", "Finder", "Write 'Kiwi crate 42' in a new TextEdit document",
         { teReset(); finderOpen(); try? await Task.sleep(for: .milliseconds(800)) },
         { let t = teText(); return (t.contains("Kiwi crate 42"), "text_ok=\(t.contains("Kiwi"))") }),
        ("unseen_calculator_compute", "Calculator", "Work out 37 multiplied by 19 on the calculator",
         { _ = osa(#"tell application "Calculator" to activate"#); try? await Task.sleep(for: .seconds(1)); _ = osa(#"tell application "System Events" to key code 53"#); _ = osa(#"tell application "System Events" to key code 53"#); try? await Task.sleep(for: .milliseconds(300)) },
         { let o = try? await AXEnvironment().observe(app: "Calculator"); let ok = o?.has("value:703") ?? false; return (ok, "display_703=\(ok)") }),
        ("unseen_textedit_italic", "TextEdit", "Type 'Mango ledger' into the open TextEdit document and make all of it italic",
         { teReset(); _ = osa(#"tell application "TextEdit" to make new document"#); try? await Task.sleep(for: .milliseconds(700)) },
         { let t = teText(), f = teFont(); return (t.contains("Mango ledger") && (f.lowercased().contains("italic") || f.lowercased().contains("oblique")), "text_ok=\(t.contains("Mango")) font=\(f)") }),
    ]
    let only = Set((env["THOZHA_P55_ONLY"] ?? "").split(separator: ",").map(String.init))
    var rows: [[String: Any]] = []
    for c in cases where only.isEmpty || only.contains(c.name) {
        teReset()
        let knownTextEditNames = teDocumentNames().union(initialTextEditNames)
        await c.setup()
        teTrackNewDocuments(since: knownTextEditNames)
        NSWorkspace.shared.runningApplications.first { $0.localizedName == c.app }?.activate()
        try? await Task.sleep(for: .milliseconds(400))
        let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
        e.requestApproval = { _, _ in false }
        let t = Date()
        let goal = history.resolveFollowUp(c.goal, conversation: conv)?.objective ?? c.goal
        let r = await e.run(objective: goal, app: c.app, context: history.contextBlock(conv))
        teTrackNewDocuments(since: knownTextEditNames)
        let total = ms(t)
        if c.name != "followup_do_that_again" { history.record(conv, objective: c.goal, app: c.app, result: r) }
        try? await Task.sleep(for: .milliseconds(400))
        var (ok, check) = await c.check()
        if c.name == "impossible_objective_fails_honestly" || c.name == "refuse_consequential" { ok = ok && r.status != .verified }
        rows.append(["case": c.name, "independent_check": ok, "check": check, "status": r.status.rawValue, "ms": total,
                     "first_action_ms": r.firstActionMs ?? -1, "planner_calls": r.plannerCalls, "planner_ms": r.plannerMs,
                     "observations": r.observations, "summary": String(r.summary.prefix(160)),
                     "trace": r.trace.map { "\($0.step.action) \($0.step.target) → \($0.outcome.rawValue)" }])
        print("\(ok ? "PASS" : "FAIL") \(c.name) [\(r.status.rawValue)] \(total)ms planner=\(r.plannerCalls) \(check)\n     \(r.trace.map { "\($0.step.action) \($0.step.target)→\($0.outcome.rawValue)" }.joined(separator: " | "))\n     \(r.summary.prefix(160))")
    }
    teReset()
    closeFinderFixtureWindow()
    try? FileManager.default.removeItem(atPath: fx)
    return rows
}

let mode = CommandLine.arguments.dropFirst().first ?? "all"
let sem = DispatchSemaphore(value: 0)
Task {
    if mode == "axprobe" { report["accessibility_trusted"] = AXEnvironment.trusted }
    if mode == "obstime" {
        var rows: [String] = []
        for app in ["TextEdit", "Finder", "Calendar", "TextEdit"] {
            for _ in 0..<2 {
                let t = Date(); let o = try? await AXEnvironment().observe(app: app)
                rows.append("\(app) \(ms(t))ms elements=\(o?.elements.count ?? -1) menus=\(o?.menus.count ?? -1)")
            }
        }
        report["observe_ms"] = rows
    }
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
    if mode == "gemini-plan" {
        let observation = Observation(app: "Dia", window: "Thozha Disposable Browser Fixture", elements: [
            UIElement(id: "d0", role: "statictext", label: "State: ready"),
            UIElement(id: "d1", role: "button", label: "Toggle fixture"),
            UIElement(id: "d2", role: "textbox", label: "Disposable note"),
            UIElement(id: "d3", role: "button", label: "Save note")
        ], appTerminated: false)
        let started = Date()
        do {
            let plan = try await ModelPlanner(provider: provider).plan(
                objective: "Click Toggle fixture and verify that its state becomes advanced.",
                observation: observation, trace: [], context: "This is the only authorized local test fixture."
            )
            try PlanValidator.validate(plan)
            report["gemini_plan"] = ["provider": base.name, "model": base.modelIdentifier,
                                     "ms": ms(started), "step_count": plan.steps.count,
                                     "actions": plan.steps.map { "\($0.action):\($0.target)" },
                                     "targets_resolved": plan.steps.map { ObjectiveEngine.resolve($0.target, in: observation) != nil },
                                     "completion_present": plan.completion != nil]
        } catch {
            report["gemini_plan"] = ["provider": base.name, "model": base.modelIdentifier,
                                     "ms": ms(started), "error": Redactor.redact(String(describing: error))]
        }
    }
    if mode == "team-desktop" { report["team_desktop"] = await teamDesktop(provider: provider, root: tmp.root) }
    if mode == "team-agents" { report["team_agents"] = await teamAgents(provider: provider, paths: tmp) }
    if mode == "axfixture" { await axFixture() }
    if mode == "native-textedit-fixture" { await nativeTextEditFixture() }
    if mode == "native-matrix" { report["native_matrix"] = await runNativeMatrix() }
    if mode == "beta2-headless" { report["beta2_headless"] = await beta2Headless() }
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
    if mode == "calculator_keypad" { await calculatorKeypad() }
    if mode == "folders" { await folderResolution() }
    if mode == "desktop2" { await desktop2() }
    if mode == "parity" { await parity() }
    if mode == "parity55" { report["parity55"] = await parity55() }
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
