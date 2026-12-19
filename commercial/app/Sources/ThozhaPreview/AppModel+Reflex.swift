import Foundation
import ThozhaCore

/// Local reflex path: Gemini Live's streaming input transcript is classified locally as it arrives.
/// When a whole utterance is an unambiguous, side-effect-free browser command and the transcript has
/// been stable briefly, it runs through the *same* `browser_control` executor and lifecycle as model
/// calls, gated by the shared `ExecutionArbiter` so Gemini cannot run it a second time.
extension AppModel {
    static let realtimeContract = """
    Realtime rules: reply in the language the user is currently speaking (including mixed/code-switched speech); switch when they switch. \
    Messages starting with "[Background context" are page or action state, not user speech; never answer them aloud. \
    When background context says Thozha already handled a request locally, do not call a tool for it. \
    A browser tool result of already_done or stopped means do not retry. Never claim an action succeeded unless its result says ok.
    """
    static let navigatingActions: Set<String> = ["open", "search", "open_link", "new_tab", "click", "interact", "type"]

    /// Called for every partial input-transcript fragment.
    func handleReflexPartial(_ fragment: String, conversation conv: String) {
        if ReflexEngine.shared.isStop(intentPredictor.currentTranscript + fragment) {
            // Immediate, language-independent stop: cancel in-flight actions and refuse new ones until next speech.
            executionArbiter.latchStop(); reflexConfirm?.cancel()
            _ = Task { @MainActor in _ = await self.browserControl(["action": "cancel"]) }
        }
        guard browserAIEnabledForReflex else { return }
        let genBefore = intentPredictor.currentGeneration
        let prepared = intentPredictor.append(fragment)
        let gen = intentPredictor.currentGeneration
        if gen != genBefore { ContextPipeline.shared.discardPrepared() }   // intent changed or corrected
        if prepared != nil { LatencyTrace.shared.mark(.intentResolved) }
        reflexConfirm?.cancel()
        guard prepared != nil else {
            // Not a local reflex: if it reads like a reference ("the third one", "andha video"), pre-resolve the
            // target off the main thread while the user is still speaking. Read-only; nothing is clicked.
            let text = intentPredictor.currentTranscript
            if case .unknown = intentPredictor.currentClassification, ContextPipeline.looksReferential(text) {
                LatencyTrace.shared.mark(.preparationStarted)
                let predictor = intentPredictor
                Task.detached(priority: .utility) {
                    await ContextPipeline.shared.prepare(phrase: text, generation: gen) { predictor.isCurrent($0) }
                    LatencyTrace.shared.mark(.preparationReady)
                }
            }
            return
        }
        // Confirm after a short stable window (end-of-speech proxy); new fragments cancel and re-arm.
        reflexConfirm = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            LatencyTrace.shared.mark(.transcriptStable)
            var confirmed = self.intentPredictor.confirmIfStable(stableFor: 300_000_000)
            if confirmed == nil, case .command(_, .medium) = self.intentPredictor.currentClassification {
                // Bare one-word command: wait out the extra quiet window once before committing.
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                confirmed = self.intentPredictor.confirmIfStable(stableFor: 300_000_000)
            }
            guard let p = confirmed else { return }
            LatencyTrace.shared.mark(.finalIntent)
            await self.runReflex(p, conversation: conv)
        }
    }

    private var browserAIEnabledForReflex: Bool {
        // Only when the integrated browser is the user's current surface and AI is permitted there.
        guard let t = BrowserStore.shared.current else { return false }
        return !t.isPrivate && BrowserStore.shared.aiAllowed(t)
    }

    func runReflex(_ p: IntentPredictor.Prepared, conversation conv: String) async {
        let action = p.match.action
        guard action.isSideEffectFree else { return }   // e.g. close tab stays with the model + normal policy
        let params = action.browserControlParams
        switch executionArbiter.decide(toolID: nil, fingerprint: action.fingerprint, source: .reflex) {
        case .execute: break
        default: return
        }
        LatencyTrace.shared.beginAction()
        LatencyTrace.shared.mark(.dispatch)
        let name = (params["action"] as? String) ?? "state"
        let r = await browserLifecycle.execute(conversation: conv, action: name, params: params) {
            await self.browserControl(params)
        }
        LatencyTrace.shared.mark(.browserEffect)
        let status = r["status"] as? String ?? "unknown"
        if status == "ok" { LatencyTrace.shared.mark(.verified) }
        WorkspaceLedger.shared.record(.browser, action: "reflex \(name)", status: status)
        // Tell the model as background context so it neither repeats nor narrates a fake result.
        let note = "Thozha already handled the user's last request locally: \(name) → \(status). Do not call a tool for it. " +
            (status == "ok" ? "Reply with at most a two-word acknowledgement in the user's language, or stay silent." :
                              "Briefly tell the user it did not work (\(r["note"] as? String ?? r["error"] as? String ?? status)).")
        live?.sendContext(note)
        NSLog("thozha.reflex %@ lang=%@ status=%@ %@", name, p.match.language, status, LatencyTrace.shared.reportLine())
    }
}
