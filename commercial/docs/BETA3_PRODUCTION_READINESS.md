# Beta 3 — Production readiness pass (from 39f7de9)

Scope of this pass was bounded by the user's earlier cost guidance: targeted inspection of the
production paths most likely to cause manual-acceptance failures, not a full-repository audit.

## Defect register

| # | Sev | Location | Defect | Status |
|---|---|---|---|---|
| D1 | High | `ThozhaCore/ContextPipeline.swift` `flush()` | Flush drained until the queue was empty; a continuously mutating page (flagged by Codex) could block every verifying click/type indefinitely. | **Fixed**: watermark flush applies only messages submitted before the call; new `consistent(within:)` deadline. |
| D2 | High | `BrowserVoice.swift`, `BrowserActions.swift`, `BrowserEngine.swift` | Target validation awaited the unbounded flush. | **Fixed**: 1.5 s bounded consistency; on timeout the action is **refused** as `stale_target/context_busy` — never executed against unverified context. `context` reads return a freshness warning instead. |
| D3 | High | `AppModel+Beta2.swift` `offlineRequest` | Used `localStatus.reasoningModel` + stale `config.localReasoningModel`; an uninstalled selection was still requested. | **Fixed**: uses `LocalRuntimeProbe.effectiveModel`. |
| D4 | High | Onboarding / Settings | No local-model recommendation, download, cancellation or inference check; "installed" was treated as usable. | **Fixed**: `LocalModelSetupView` (onboarding Reasoning stage + Settings › Intelligence): RAM/arch-aware `LocalModelAdvisor`, explicit-confirmation `ollama pull` with progress + Cancel, real `verifyInference` before marking local model *working*. |
| D5 | Med | `SetupViews.swift` stage gating | Offline-only users (conversation skipped) could not pass the Reasoning stage without a Gemini key. | **Fixed**: skip allowed; readiness still decided by live checks at `.checks`. |
| D6 | Med | Local model memory | Switching offline model left the previous model resident. | **Fixed**: previous model unloaded (`keep_alive: 0`) on change. |
| D7 | Med | `refreshProviderHealth` | Each refresh downgraded a verified local model back to "unconfirmed". | **Fixed**: keeps a confirmed result for the same model. |
| D8 | Med | Built-in WebKit cancellation | Uses in-app mechanism, not the companion's explicit state protocol. | **Open** (documented in `BETA3_PRODUCTION_INTELLIGENCE.md`). |
| D9 | Med | Speech-end telemetry | Gemini exposes no end-of-speech event; latency starts at first transcript. | **Open**; a local VAD timestamp needs live mic validation. |
| D10 | Low | Windows `Services.cs:45` | Still defaults to `gemini-2.5-flash`. | **Open** — Windows edition out of scope. |

Not inspected this pass: full race/leak review of `AppModel.swift` (3.9k lines), packaging, Android, Personal (Python) edition.

## Evidence (automated, this host)
- Swift `ThozhaCoreTests`: **904 tests, 0 failures** (incl. 4 new `ProductionReadinessTests`: bounded flush under a continuous producer, deadline semantics, 16 GB recommendation, loopback refusal).
- Rust core: 29 passed. Browser extension: 38 passed.
- No live provider, Ollama, microphone, browser or signed-app run on this managed host.

## Feature readiness
| Capability | Automated | Live |
|---|---|---|
| Gemini model discovery / failover | Tested (simulated HTTP) | Not tested |
| Offline (Ollama) planning + recommendation + pull + verify | Tested (logic, loopback guard) | Not tested |
| Local arithmetic / reflex browser commands | Tested | Not tested |
| Bounded context consistency | Tested | Not tested |
| Companion cancellation protocol | Tested | Not tested |
| Voice truthful-failure results | Tested (result shape) | Not tested |
