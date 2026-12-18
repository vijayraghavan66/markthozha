import Foundation
import AppKit
import WebKit
import ThozhaCore

/// Browser intelligence features reached from the production `browser_control` tool (voice and text):
/// Teach Once, Time Machine, transcripts, developer diagnostics, page transforms, "what did I click",
/// tab summaries and per-agent control. All page-derived output is redacted and wrapped as untrusted data.
@MainActor
final class BrowserIntelligence: ObservableObject {
    static let shared = BrowserIntelligence()
    let teach = BrowserTeachSession()
    @Published var recording = false
    @Published private(set) var workflows: [BrowserWorkflow] = []
    private(set) var store: BrowserWorkflowStore?
    /// History retention in days (0 = forever). Applied at launch and on change.
    @Published var retentionDays: Int = UserDefaults.standard.integer(forKey: "thozha.browser.retentionDays") {
        didSet { UserDefaults.standard.set(retentionDays, forKey: "thozha.browser.retentionDays"); applyRetention() }
    }

    func configure(root: URL) {
        guard store == nil else { return }
        store = BrowserWorkflowStore(directory: root.appendingPathComponent("browser", isDirectory: true))
        workflows = store?.all() ?? []
        applyRetention()
    }
    func reload() { workflows = store?.all() ?? [] }
    func applyRetention() {
        let s = BrowserStore.shared
        let kept = BrowserTimeMachine.retained(s.history, days: retentionDays, date: { $0.date })
        if kept.count != s.history.count { s.history = kept; s.writeFile(kept, "history.json") }
    }

    // MARK: Teach Once (explicit session only)
    func startTeaching() -> [String: Any] {
        guard !recording else { return ["status": "already_recording"] }
        teach.start(); recording = true
        let s = BrowserStore.shared
        if let t = s.current, !t.isPrivate, let u = t.url { teach.visited(url: u.absoluteString, sensitive: BrowserPrivacyPolicy.isSensitive(url: u.absoluteString, title: t.title), tab: t.contextID) }
        BrowserContextStore.shared.setOnUserAction { a in
            Task { @MainActor in BrowserIntelligence.shared.gesture(a) }
        }
        return ["status": "recording", "note": "Recording your browser demonstration (clicks, choices and which fields you fill — never what you type into passwords or payment fields; private tabs are ignored). Say \"stop teaching\" and give it a name when done. Stops by itself after 15 minutes or 40 steps."]
    }
    private func gesture(_ a: BrowserContextStore.UserAction) {
        guard recording else { return }
        guard teach.isRecording else { recording = false; BrowserContextStore.shared.setOnUserAction(nil); return }
        guard let t = BrowserStore.shared.tabs.first(where: { $0.contextID == a.tab }), !t.isPrivate, let u = t.url else { return }
        teach.gesture(a, host: t.host, sensitivePage: BrowserPrivacyPolicy.isSensitive(url: u.absoluteString, title: t.title))
    }
    func noteVisit(_ t: BrowserTab) {
        guard recording, !t.isPrivate, let u = t.url else { return }
        teach.visited(url: u.absoluteString, sensitive: BrowserPrivacyPolicy.isSensitive(url: u.absoluteString, title: t.title), tab: t.contextID)
    }
    func stopTeaching(name: String, objective: String) -> [String: Any] {
        BrowserContextStore.shared.setOnUserAction(nil)
        let steps = teach.stop(); recording = false
        guard let w = BrowserTeachSession.draft(name: name, objective: objective.isEmpty ? name : objective, steps: steps) else {
            return ["status": "empty", "note": "Nothing usable was demonstrated, so no workflow was saved."]
        }
        store?.upsert(w); reload()
        return ["status": "draft_saved", "workflow": w.name, "steps": w.steps.count, "inputs": w.parameters,
                "note": "Saved as a draft. Review it in Library → Workflows and approve it before it can run."]
    }

    /// Runs an approved workflow in the user's current tab. Each target is re-grounded by label/role in the live
    /// page; ambiguous or missing targets stop the run (no guessing); consequential steps still ask the user.
    func run(_ w: BrowserWorkflow, values: [String: String], model m: AppModel) async -> [String: Any] {
        guard w.approved else { return ["status": "needs_approval", "note": "Approve “\(w.name)” in Library → Workflows first."] }
        let miss = BrowserWorkflowRules.missing(w, values: values)
        guard miss.isEmpty else { return ["status": "needs_input", "missing": miss, "note": "Ask the user for: \(miss.joined(separator: ", "))."] }
        var done: [String] = []
        for (n, step) in w.steps.enumerated() {
            if Task.isCancelled { return ["status": "cancelled", "completed": done] }
            // Human takeover: if the user is interacting right now, wait for them (never fight for control).
            for _ in 0..<30 where userActive() { try? await Task.sleep(for: .milliseconds(500)) }
            if Task.isCancelled { return ["status": "cancelled", "completed": done] }
            let r: [String: Any]
            switch step.kind {
            case .open:
                guard let url = BrowserWorkflowV2.substitute(step.label, values: values) else {
                    return ["status": "failed", "at_step": n + 1, "completed": done, "note": "The start address couldn't be built from the inputs."]
                }
                if step.newTab == true, let u = URL(string: url) { BrowserStore.shared.add(u); try? await Task.sleep(for: .milliseconds(600)); r = ["status": "ok"] }
                else { r = await m.browserControl(["action": "open", "url": url]) }
            case .shortcut:
                done.append("step \(n + 1): shortcut skipped (not replayed)"); continue
            default:
                guard let tab = BrowserStore.shared.current else { return ["status": "failed", "at_step": n + 1, "completed": done] }
                var target: String?
                let tries = step.optional == true ? 4 : 12
                for _ in 0..<tries {   // fresh grounding each attempt (dynamic sites)
                    target = BrowserWorkflowRules.match(step, candidates: BrowserContextStore.shared.groundingCandidates(tab: tab.contextID))
                    if target != nil { break }
                    try? await Task.sleep(for: .milliseconds(400))
                }
                guard let id = target else {
                    if step.optional == true { done.append("step \(n + 1): skipped optional “\(step.label)” (not shown this time)"); continue }
                    return ["status": "blocked", "at_step": n + 1, "completed": done,
                            "note": "Couldn't find “\(step.label)” unambiguously on \(tab.host). The site may have changed; stop and ask the user rather than guessing. Completed steps are preserved; edit the step in Library → Workflows."]
                }
                func act(_ id: String) async -> [String: Any] {
                    switch step.kind {
                    case .fill: return await m.browserControl(["action": "interact", "kind": "fill", "element": id, "value": values[step.parameter ?? ""] ?? ""])
                    case .choose: return await m.browserControl(["action": "interact", "kind": "click", "element": id])
                    case .submit: return await m.browserControl(["action": "interact", "kind": "submit", "element": id])
                    default: return await m.browserControl(["action": "click", "element": id])
                    }
                }
                var res = await act(id)
                // Safe recovery: a stale/occluded target is re-grounded once. Never retry submits or anything that
                // may already have had an effect (unverified) — that could duplicate consequential operations.
                if let st = res["status"] as? String, ["stale_target", "hidden", "occluded"].contains(st), step.kind != .submit {
                    try? await Task.sleep(for: .milliseconds(500))
                    if let id2 = BrowserWorkflowRules.match(step, candidates: BrowserContextStore.shared.groundingCandidates(tab: tab.contextID)) { res = await act(id2) }
                }
                r = res
            }
            let st = r["status"] as? String ?? ""
            guard ["ok", "verified", "loading"].contains(st) || (st == "no_visible_effect" && step.kind == .fill) else {
                return ["status": st == "declined" ? "declined" : "failed", "at_step": n + 1, "step": step.label, "result": r, "completed": done,
                        "note": st == "unverified" ? "The step may have taken effect; re-read the page before doing anything else (don't repeat it)." : ""]
            }
            // Step-level postcondition: wait briefly for the expected site.
            if let e = step.expectHost, step.kind != .fill {
                var okHost = false
                for _ in 0..<15 { if BrowserWorkflowV2.hostMatches(BrowserStore.shared.current?.host ?? "", expected: e) { okHost = true; break }; try? await Task.sleep(for: .milliseconds(300)) }
                if !okHost { return ["status": "unverified", "at_step": n + 1, "completed": done, "note": "After “\(step.label)” the browser is on \(BrowserStore.shared.current?.host ?? "?") instead of \(e). Re-read context; don't repeat the step."] }
            }
            done.append("step \(n + 1): \(step.kind.rawValue) \(step.label)")
        }
        // Independent completion check: ended on the expected site, not merely "all steps dispatched".
        let host = BrowserStore.shared.current?.host ?? ""
        let ok = w.expectedHost.isEmpty || host == w.expectedHost || host.hasSuffix("." + w.expectedHost)
        store?.noteRun(w.id); reload()
        return ["status": ok ? "ok" : "unverified", "completed": done, "final_url": BrowserStore.shared.current?.url?.absoluteString ?? "",
                "note": ok ? "All steps verified; confirm the final page shows the expected result before telling the user it's done." : "Steps ran but the browser isn't on the expected site; re-read context."]
    }

    /// True while the user has made a trusted gesture in the last 1.5 s (human takeover signal).
    func userActive() -> Bool {
        guard !recordingOwnAction, let a = BrowserContextStore.shared.recentUserActions(limit: 1).last else { return false }
        return BrowserTab.userHasControl(lastUser: a.at, userTab: a.tab, tab: a.tab, agentAt: BrowserTab.agentDispatchAt, now: Date())
    }
    var recordingOwnAction = false

    // MARK: Transcripts (accessible text tracks only; no DRM bypass)
    static let transcriptJS = """
    (async function(){var v=[].slice.call(document.querySelectorAll('video,audio'));var out={tracks:0,cues:[],src:''};
      for(var m of v){for(var i=0;i<m.textTracks.length;i++){var tt=m.textTracks[i];if(!/captions|subtitles/.test(tt.kind))continue;out.tracks++;
        var prev=tt.mode;if(tt.mode==='disabled')tt.mode='hidden';
        for(var k=0;k<20&&(!tt.cues||tt.cues.length===0);k++)await new Promise(function(r){setTimeout(r,100)});
        if(tt.cues){for(var j=0;j<tt.cues.length&&out.cues.length<4000;j++){var c=tt.cues[j];out.cues.push([c.startTime,(c.text||'').replace(/<[^>]+>/g,'')]);}}
        tt.mode=prev;if(out.cues.length){out.src='track';return JSON.stringify(out);}}}
      var segs=document.querySelectorAll('ytd-transcript-segment-renderer');
      segs.forEach(function(s){var t=s.querySelector('.segment-timestamp'),x=s.querySelector('.segment-text');if(t&&x)out.cues.push([t.textContent.trim(),x.textContent.trim()]);});
      if(out.cues.length)out.src='page_transcript';return JSON.stringify(out);})()
    """
    func transcript(_ t: BrowserTab) async -> [BrowserTranscript.Cue] {
        guard let s = try? await t.webView.callAsyncJavaScript("return await \(Self.transcriptJS)", contentWorld: BrowserObserverScript.world) as? String,
              let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
              let rows = o["cues"] as? [[Any]] else { return [] }
        return rows.compactMap { r in
            guard r.count == 2, let text = r[1] as? String else { return nil }
            let start = (r[0] as? Double) ?? (r[0] as? String).flatMap(BrowserTranscript.seconds)
            return start.map { BrowserTranscript.Cue(start: $0, text: text) }
        }
    }

    // MARK: Page transforms (local presentation only; Reset restores the original)
    static func transformJS(_ mode: String, terms: [String]) -> String? {
        let reset = "(function(){var s=document.getElementById('__thozha_tx');if(s)s.remove();document.querySelectorAll('mark[data-thozha]').forEach(function(m){m.replaceWith(document.createTextNode(m.textContent))});document.documentElement.removeAttribute('data-thozha-tx');return 'ok'})()"
        let css: String
        switch mode {
        case "reset": return reset
        case "reading": css = "body{max-width:720px!important;margin:0 auto!important;font:19px/1.65 -apple-system,Georgia,serif!important;padding:24px!important} nav,aside,footer,header,[role=banner],[role=complementary],[aria-label*=advert i],iframe,.ad,.ads,[class*=sidebar]{display:none!important} img,video{max-width:100%!important;height:auto!important}"
        case "focus": css = "nav,aside,footer,[role=complementary],[class*=sidebar],[class*=recommend],[class*=related],[id*=comments],iframe{display:none!important}"
        case "dark": css = "html{filter:invert(.92) hue-rotate(180deg)!important;background:#111!important} img,video,picture,canvas,svg{filter:invert(1) hue-rotate(180deg)!important}"
        case "highlight":
            let safe = terms.prefix(8).map { $0.replacingOccurrences(of: "[^\\p{L}\\p{N} ]", with: "", options: .regularExpression) }.filter { $0.count > 2 }
            guard !safe.isEmpty, let j = try? String(data: JSONEncoder().encode(safe), encoding: .utf8) else { return nil }
            return "(function(){var T=\(j),n=0,w=document.createTreeWalker(document.body,NodeFilter.SHOW_TEXT),L=[];while(w.nextNode())L.push(w.currentNode);L.forEach(function(t){if(n>300||!t.parentElement||/SCRIPT|STYLE|TEXTAREA|INPUT/.test(t.parentElement.tagName))return;var s=t.textContent,lo=s.toLowerCase();for(var k of T){var i=lo.indexOf(k.toLowerCase());if(i>=0){var r=document.createRange();r.setStart(t,i);r.setEnd(t,i+k.length);var m=document.createElement('mark');m.setAttribute('data-thozha','1');m.style.background='#ffe36e';try{r.surroundContents(m);n++}catch(e){}break}}});document.documentElement.setAttribute('data-thozha-tx','1');return String(n)})()"
        default: return nil
        }
        let cssJSON = (try? String(data: JSONEncoder().encode(css), encoding: .utf8)) ?? "\"\""
        return "(function(){\(reset);var s=document.createElement('style');s.id='__thozha_tx';s.textContent=\(cssJSON);document.documentElement.appendChild(s);document.documentElement.setAttribute('data-thozha-tx','1');return 'ok'})()"
    }

    // MARK: Structured extraction (tables) — local, bounded
    static let tablesJS = """
    (function(){var out=[];document.querySelectorAll('table').forEach(function(t,i){if(i>=5)return;var rows=[];t.querySelectorAll('tr').forEach(function(r,j){if(j>=40)return;rows.push([].slice.call(r.querySelectorAll('th,td'),0,12).map(function(c){return c.innerText.trim().slice(0,80)}))});if(rows.length>1)out.push({caption:(t.caption?t.caption.innerText:'').slice(0,100),rows:rows})});return JSON.stringify(out)})()
    """
}

extension AppModel {
    /// Extended `browser_control` actions. Returns nil when the action isn't one of these.
    @MainActor
    func browserIntelligence(_ action: String, _ o: [String: Any]) async -> [String: Any]? {
        let store = BrowserStore.shared, bi = BrowserIntelligence.shared, ctx = BrowserContextStore.shared
        func allowed() -> BrowserTab? { guard let t = store.current, t.url != nil, store.aiAllowed(t) else { return nil }; return t }
        let denied: [String: Any] = ["status": "not_permitted", "note": store.current.map { store.policy.denialReason(host: $0.host, isPrivate: $0.isPrivate) } ?? "No page is open."]
        switch action {
        case "last_click", "what_did_i_click":
            let acts = ctx.recentUserActions(limit: 5)
            guard let a = acts.last else { return ["status": "none", "note": "No recent clicks on pages shared with the assistant."] }
            let rows: [[String: Any]] = acts.reversed().map { ["kind": $0.kind, "label": Redactor.redact($0.label), "role": $0.role, "element": $0.element, "seconds_ago": Int(Date().timeIntervalSince($0.at))] }
            return UntrustedContent.toolWrap(["status": "ok", "last": rows[0], "recent": rows, "still_on_page": ctx.checkTarget(tab: a.tab, element: a.element).ok])
        case "summarize_tabs":
            let tabs = store.userTabs.filter { store.aiAllowed($0) && $0.url != nil }
            guard !tabs.isEmpty else { return denied }
            var pages: [[String: Any]] = []
            let pi = ProcessInfo.processInfo
            let per = BrowserContextBudget.perPage(pages: min(tabs.count, 10), constrained: pi.isLowPowerModeEnabled || pi.thermalState == .serious || pi.thermalState == .critical)
            for t in tabs.prefix(10) { pages.append(["title": t.title, "url": t.url?.absoluteString ?? "", "stale": t.suspended, "text_untrusted": Redactor.redact(t.suspended ? "" : await t.pageText(limit: per))]) }
            return UntrustedContent.toolWrap(["status": "ok", "pages": pages, "skipped_private_or_excluded": store.userTabs.count - tabs.count,
                                              "note": "Suspended tabs are stale (no live text); select one to refresh it."])
        case "recall", "time_machine":
            let q = o["query"] as? String ?? ""
            let hits = BrowserTimeMachine.recall(q, entries: store.history.map { ($0.url, $0.title, $0.date) })
            let ws = store.workspaces.filter { q.isEmpty || q.lowercased().contains($0.name.lowercased()) }.map { ["name": $0.name, "tabs": $0.tabs.count] as [String: Any] }
            let unfinished = BrowserAI.shared.runs.filter { !$0.finished }.map { $0.objective } + (store.interrupted.map { [$0.objective] } ?? [])
            return ["status": hits.isEmpty && ws.isEmpty ? "none" : "ok",
                    "pages": hits.map { ["title": Redactor.redact($0.title), "url": $0.url, "visited": $0.date.formatted(date: .abbreviated, time: .shortened)] },
                    "workspaces": ws, "unfinished_tasks": unfinished,
                    "note": "Use action=restore with url, or workspace=<name>, to reopen."]
        case "restore":
            if let name = o["workspace"] as? String, let w = store.workspaces.first(where: { $0.name.lowercased() == name.lowercased() }) {
                store.openWorkspace(w); store.wantsFront.toggle(); return ["status": "ok", "restored_tabs": w.tabs.count]
            }
            guard let u = (o["url"] as? String).flatMap(URL.init(string:)), ["http", "https"].contains(u.scheme ?? "") else { return ["status": "error", "error": "url or workspace required (from recall)."] }
            store.add(u); store.wantsFront.toggle(); return ["status": "ok", "url": u.absoluteString]
        case "save_workspace":
            let n = (o["text"] as? String ?? o["query"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            guard !n.isEmpty else { return ["status": "error", "error": "text (workspace name) required."] }
            store.saveWorkspace(n); return ["status": "ok", "workspace": n, "tabs": store.userTabs.count]
        case "transcript", "video":
            guard let t = allowed() else { return denied }
            let cues = await bi.transcript(t)
            let media = (ctx.currentContext()["media"] as? [[String: Any]]) ?? []
            guard !cues.isEmpty else {
                return UntrustedContent.toolWrap(["status": "unavailable", "media": media, "title": t.title,
                    "note": "No accessible captions or transcript on this page (none published, or the site hides them). Answer only from the title/description; don't claim to know the video's content. On YouTube, opening the description's 'Show transcript' panel makes it readable."])
            }
            if let topic = o["query"] as? String, !topic.isEmpty, (o["op"] as? String) == "seek" {
                guard let c = BrowserTranscript.find(topic, in: cues) else { return ["status": "not_found", "note": "The transcript doesn't mention that."] }
                let r = await browserControl(["action": "interact", "kind": "media", "op": "seek", "number": c.start])
                return ["status": r["status"] ?? "unverified", "seeked_to": BrowserTranscript.stamp(c.start), "cue_untrusted": Redactor.redact(c.text)]
            }
            return UntrustedContent.toolWrap(["status": "ok", "media": media, "cue_count": cues.count,
                                              "transcript_untrusted": Redactor.redact(BrowserTranscript.compact(cues)),
                                              "note": "Timestamps are [m:ss]. For 'jump to where they explain X' call transcript with op=seek and query=X."])
        case "console", "dev_errors":
            guard let t = allowed() else { return denied }
            let errs = ctx.consoleErrors(tab: t.contextID).map(Redactor.redact)
            let perf = (try? await t.webView.evaluateJavaScript("JSON.stringify(performance.getEntriesByType('resource').filter(function(e){return e.responseStatus>=400||(e.transferSize===0&&e.duration>0&&e.decodedBodySize===0&&e.initiatorType==='fetch')}).slice(-15).map(function(e){return [e.name.split('?')[0].slice(0,160),e.responseStatus||0,e.initiatorType]}))") as? String) ?? "[]"
            let failed = ((try? JSONSerialization.jsonObject(with: Data(perf.utf8))) as? [[Any]]) ?? []
            return UntrustedContent.toolWrap(["status": "ok", "url": t.url?.absoluteString ?? "", "js_errors_untrusted": errs,
                "failed_requests": failed.map { ["url": Redactor.redact("\($0.first ?? "")"), "status": $0.count > 1 ? $0[1] : 0, "type": $0.count > 2 ? $0[2] : ""] },
                "note": "Query strings are stripped and secrets redacted. To investigate code, delegate to the coding agent with these errors."])
        case "viewport":
            guard let t = allowed() else { return denied }
            let w = (o["number"] as? Double) ?? 390
            let js = w <= 0 ? "document.getElementById('__thozha_vp')&&document.getElementById('__thozha_vp').remove();'reset'"
                : "(function(){var s=document.getElementById('__thozha_vp')||document.createElement('style');s.id='__thozha_vp';s.textContent='html{max-width:\(Int(min(max(w, 240), 2560)))px!important;margin:0 auto!important;outline:1px dashed #888}';document.documentElement.appendChild(s);return document.documentElement.scrollWidth>\(Int(w))+4?'overflow':'ok'})()"
            let r = (try? await t.webView.evaluateJavaScript(js)) as? String ?? "failed"
            return ["status": r == "failed" ? "failed" : "ok", "width": Int(w), "horizontal_overflow": r == "overflow",
                    "note": "CSS-width simulation (not device emulation). number=0 resets."]
        case "transform":
            guard let t = allowed() else { return denied }
            let mode = (o["kind"] as? String ?? o["op"] as? String ?? "reading").lowercased()
            let terms = (o["query"] as? String ?? "").components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
            guard let js = BrowserIntelligence.transformJS(mode, terms: terms) else { return ["status": "error", "error": "kind: reading | focus | dark | highlight (query=comma-separated terms) | reset"] }
            let r = try? await t.webView.evaluateJavaScript(js, in: nil, contentWorld: BrowserObserverScript.world)
            return ["status": r == nil ? "failed" : "ok", "mode": mode, "note": "Local presentation only; the website is unchanged. kind=reset or reload restores it."]
        case "tables", "extract":
            guard let t = allowed() else { return denied }
            let s = (try? await t.webView.evaluateJavaScript(BrowserIntelligence.tablesJS, in: nil, contentWorld: BrowserObserverScript.world)) as? String ?? "[]"
            let tables = ((try? JSONSerialization.jsonObject(with: Data(Redactor.redact(s).utf8))) as? [[String: Any]]) ?? []
            return UntrustedContent.toolWrap(["status": tables.isEmpty ? "none" : "ok", "tables_untrusted": tables])
        case "teach_start": return bi.startTeaching()
        case "teach_stop":
            return bi.stopTeaching(name: o["text"] as? String ?? o["query"] as? String ?? "", objective: o["query"] as? String ?? "")
        case "workflows":
            return ["status": "ok", "workflows": bi.workflows.map { ["name": $0.name, "approved": $0.approved, "inputs": $0.parameters, "steps": $0.steps.count, "runs": $0.runs] as [String: Any] }]
        case "run_workflow":
            guard let w = bi.store?.find(o["text"] as? String ?? o["query"] as? String ?? "") else { return ["status": "not_found", "note": "No such workflow; call workflows."] }
            let raw = (o["inputs"] as? [String: Any]) ?? [:]
            var vals = raw.compactMapValues { $0 as? String }
            if let v = o["value"] as? String, w.parameters.count == 1, vals.isEmpty { vals[w.parameters[0]] = v }
            return await bi.run(w, values: vals, model: self)
        case "edit_workflow":
            guard let w = bi.store?.find(o["text"] as? String ?? ""), let n = (o["number"] as? Double).map({ Int($0) - 1 }), w.steps.indices.contains(n) else {
                return ["status": "error", "error": "text=<workflow name> and number=<step number> required."] }
            bi.store?.editStep(w.id, index: n, label: o["query"] as? String, optional: o["optional"] as? Bool, remove: (o["kind"] as? String) == "remove")
            bi.reload(); return ["status": "ok", "note": "Step updated. The workflow needs re-approval in Library → Workflows before it runs again."]
        case "agents":
            return ["status": "ok", "agents": BrowserAI.shared.runs.suffix(8).map { ["task_id": $0.taskID ?? "", "objective": $0.objective, "status": $0.status, "paused": $0.paused, "finished": $0.finished, "answer": $0.finished ? $0.answer : ""] as [String: Any] }]
        case "pause_agent", "resume_agent", "cancel_agent":
            let id = o["text"] as? String ?? o["query"] as? String ?? ""
            let runs = BrowserAI.shared.activeRuns
            guard let r = runs.first(where: { $0.taskID == id }) ?? (runs.count == 1 ? runs.first : nil) else { return ["status": "error", "error": runs.isEmpty ? "No browser agent is running." : "Several agents are running; pass text=<task_id> from action=agents."] }
            if action == "cancel_agent" { BrowserAI.shared.cancel(r) } else { BrowserAI.shared.setPaused(r, action == "pause_agent") }
            return ["status": "ok", "objective": r.objective]
        default: return nil
        }
    }
}
