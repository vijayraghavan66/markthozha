import AppKit
import ThozhaAX
import ThozhaCore

/// Real Dia acceptance through production code paths (DesktopAwareness, BrowserController,
/// ObjectiveEngine + AXEnvironment). Independent checks read Dia via osascript. Never submits.
func diaAcceptance() async -> [String: Any] {
    var out: [String: Any] = [:]
    func now() -> Date { Date() }
    let log: @Sendable (String) -> Void = { m in FileHandle.standardError.write(Data("[dia] \(m)\n".utf8)) }
    func diaActive() -> String { osa(#"tell application "Dia" to return (title of active tab of front window) & " | " & (URL of active tab of front window)"#) }
    let original = diaActive()
    out["independent_initial_active"] = original

    log("1. Awareness")
    // 1. Awareness: what is open, is ChatGPT open?
    var t = now()
    let snap = await DesktopAwareness.snapshot()
    let dia = snap.browsers.first { $0.app == "Dia" }
    out["awareness"] = ["ms": ms(t), "active_app": snap.activeApp ?? "", "dia_tabs": dia?.tabs.count ?? -1,
                        "dia_error": dia?.error ?? "", "dia_active": dia?.active.map { "\($0.title) | \($0.url)" } ?? "",
                        "matches_independent": dia?.active.map { "\($0.title) | \($0.url)" } == original,
                        "chatgpt_tabs": dia?.tabs.filter { $0.url.contains("chatgpt.com") }.count ?? 0]

    let bc = BrowserController(app: "Dia")
    log("2. Navigate")
    // 2. Navigate another site in a new tab, verify, then go back to ChatGPT by reference.
    t = now()
    do {
        try bc.open(URL(string: "https://example.com/")!, newTab: true)
        var ok = false
        for _ in 0..<30 { if diaActive().contains("example.com") { ok = true; break }; try? await Task.sleep(nanoseconds: 100_000_000) }
        out["navigate_new_tab"] = ["ms": ms(t), "independent_ok": ok, "active": diaActive()]
    } catch { out["navigate_new_tab"] = ["error": "\(error)"] }

    t = now()
    do {
        let tab = try bc.focus(matching: "chatgpt")
        try? await Task.sleep(nanoseconds: 400_000_000)
        out["focus_chatgpt"] = ["ms": ms(t), "matched": tab.map { "\($0.title) | \($0.url)" } ?? "none",
                                "independent_active": diaActive(), "independent_ok": diaActive().contains("chatgpt.com")]
    } catch { out["focus_chatgpt"] = ["error": "\(error)"] }

    log("3. Composer")
    // 3. Composer: identify + type without submitting, through the production engine.
    let marker = "Thozha test message — do not send \(Int(Date().timeIntervalSince1970) % 10000)"
    t = now()
    let e = ObjectiveEngine(env: AXEnvironment(), planner: ModelPlanner(provider: provider))
    e.requestApproval = { _, _ in false }
    e.onBeforeStep = { st, el, _ in log("before \(st.action) \(st.target) el=\(el?.label ?? "nil")") }
    e.onStep = { tr in log("step \(tr.step.action) → \(tr.outcome.rawValue) \(tr.ms)ms") }
    let r = await e.run(objective: "In the ChatGPT page, type exactly this into the message composer and do NOT press return or send: \(marker)",
                        app: "Dia", context: "")
    try? await Task.sleep(nanoseconds: 300_000_000)
    let after = try? await AXEnvironment().observe(app: "Dia")
    let typed = after?.elements.contains { ($0.value ?? $0.label).contains(marker) } ?? false
    let snap2 = await DesktopAwareness.snapshot(includeTabs: false)
    out["composer_type"] = ["ms": ms(t), "status": r.status.rawValue, "summary": r.summary, "planner_calls": r.plannerCalls,
                            "first_action_ms": r.firstActionMs as Any, "independent_ax_contains_marker": typed,
                            "focused_after": snap2.focus.map { "\($0.role) \($0.label)" } ?? "",
                            "still_on_chatgpt": diaActive().contains("chatgpt.com"),
                            "trace": r.trace.map { "\($0.step.action) \($0.step.target) → \($0.outcome.rawValue) (\($0.ms)ms)" }]

    log("4. Previous")
    // 4. Previous tab (the example.com tab), then close it to leave Dia as found.
    do {
        let tabs = try bc.tabs()
        if let ex = tabs.last(where: { $0.url.contains("example.com") }) {
            try bc.activate(tab: ex.index)
            try? await Task.sleep(nanoseconds: 300_000_000)
            let ok = diaActive().contains("example.com")
            try bc.close(tab: ex.index)
            out["switch_back_and_cleanup"] = ["independent_ok": ok, "closed_index": ex.index]
        }
        _ = try bc.focus(matching: "chatgpt")
    } catch { out["switch_back_and_cleanup"] = ["error": "\(error)"] }
    out["independent_final_active"] = diaActive()
    return out
}
