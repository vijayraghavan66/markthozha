# Beta 3 — Production intelligence upgrade (source-level)

Baseline: Codex audit checkpoint `efc0c39` (Codex's uncommitted fixes, benchmark harness and evidence committed unchanged). Benchmark baseline files in `docs/evidence/` were not modified.

Evidence class: **unit/simulation only.** Nothing here was installed, launched, run against Chrome, a real WebKit page, a microphone or a provider. Managed host.

## 1. Non-blocking context pipeline

| Decision | Implementation |
|---|---|
| Ingestion off the main thread | `ContextPipeline` (ThozhaCore). `BrowserTab.observed` now only enqueues (`submit`); parsing, element extraction, change recording run on one serial `.utility` queue. |
| Ordering | Single serial queue; batches applied in global arrival sequence. |
| Versioned documents | `BrowserContextStore.docVersions` bumped on every navigation and tab close. `submit` captures the version on the main thread; `ingest(expectedVersion:)` drops the message atomically under the store lock if the document was replaced (`staleMessagesDropped`). |
| Coalescing | A newer `snapshot` for the same frame removes queued older snapshots for that frame (deltas are kept in order). |
| Backpressure | Per-tab backlog cap (128). Overflow discards the backlog and requests one page rescan (`requestResync`). |
| Async resolution | `ContextPipeline.resolveReference` flushes pending observations, resolves on the queue, and returns `status: stale` if the active tab/document changed meanwhile. Used by `browser_control resolve`. |
| Read-your-writes before acting | `checkTarget` callers (`clickElement`, stable-id click, element preflight) and `context` flush the pipeline first, so target validation never races a queued observation. |
| Main-thread publication | Unchanged: the store remains lock-protected; UI reads stay small. No `@MainActor` state was moved. |

Authorization, private-tab exclusion, rate limiting and redaction are unchanged — the store performs the same checks inside `ingest`.

## 2. Cancellation protocol v2

### Control path
- Broker keeps a separate **control lane**. `poll()` always returns a pending `cancel` before any queued work (`"control": true`).
- Broker hands out **at most one side-effecting command** (`act`, `navigate`, `openTab`, `activateTab`) at a time; `observe`/`listTabs` may proceed concurrently. While busy, `poll` returns `idle + busy`.
- Service worker runs data commands on a serial `runChain` and **keeps polling** (100 ms while busy, 500 ms idle). `cancel` commands bypass the chain, so they arrive mid-execution.

### Commit boundaries (worker)
`commitBoundary(taskId)` is called immediately before the single irreversible call of each method: `chrome.tabs.update` (navigate/activate), `chrome.tabs.create` (openTab), `sendContentAction` (act). A cancel seen before it throws `cancelled` (phase `pre_commit`); after it the phase is `committed`.

### Correlation and acknowledgement
- Every command has `taskId` + `commandId`. The cancel ack carries `{cancelled: true, activeCommandId, phase}`.
- A command for an already-cancelled task is now **completed with error `cancelled`** (previously silently dropped) so the app records it truthfully.

### States (`BrowserCommandBroker.CommandState`)
| State | Meaning |
|---|---|
| `queued` | Not yet given to the worker. |
| `dispatched` | Worker received it. |
| `cancelRequested` | Cancel requested after dispatch; outcome unknown. |
| `cancelledBeforeExecution` | Removed before dispatch — definitively not executed. |
| `interruptedDuringExecution` | Worker confirmed it stopped before the commit boundary. |
| `completed` / `failed` | Normal outcome. |
| `completedAfterCancelRequest` | Late real completion after cancel was requested — the effect happened. |
| `outcomeUncertain` | Cancel requested, no evidence within the wait window. Never reported as cancelled. |

`CancellationReport.effectsPrevented` is true only when no side-effecting command is `cancelRequested`, `outcomeUncertain`, `completed` or `completedAfterCancelRequest`. `awaitCancellation(taskID:timeout:)` waits (bounded) for ack/outcomes and converts leftovers to `outcomeUncertain`. Late completions update the ledger but never resume a caller twice. Duplicate prevention (arbiter, tool IDs, tombstones with Codex's 512/60 s bound) is unchanged.

Ledger: bounded at 512 records; unresolved `dispatched`/`cancelRequested` records are not evicted first.

## 3. Multilingual, confidence-aware understanding

`ReflexEngine.classify` → `command(match, high|medium)`, `underspecified`, `compound`, `unknown`.
- Bare `scroll` / `scroll pannu` / `zoom` / `स्क्रॉल` etc. are **underspecified** and never pick a direction (removed `"scroll"` and `"scroll pannu"` as scroll-down phrases).
- **Self-corrections**: only the text after the last correction marker (`no`, `actually`, `illa`, `venam`, `nahi`, `इல்லை`, `nein`, …) is interpreted: "keezha po illa mela po" → scroll up.
- Connectors still force `compound` → model. Contextual references are `unknown` → model + prepared resolution.
- `medium` confidence (bare one-word ASCII command, e.g. "down") requires an extra 300 ms quiet window; explicit multi-word and native-script commands keep the fast path.
- Codex's conflicting-prefix guard is retained and also applied inside `classify`.

No large phrase dictionary was added; correction markers and underspecified verbs are small, extensible sets.

## 4. Predictive preparation (separate from execution)

- `IntentPredictor` has a monotonic **generation**, bumped on any change of predicted intent, correction, reset or barge-in.
- While the user speaks, if the utterance is `unknown` and contains reference cues (multilingual set), the app pre-resolves the reference off-main (`ContextPipeline.prepare`) — read-only, no focus/scroll/click/network.
- `takePrepared` returns it only for the same words, same tab, same document version and still-current generation; otherwise it is discarded. Interruptions and intent changes call `discardPrepared()`.
- Execution still happens only through `browser_control` + `ExecutionArbiter` + `BrowserToolLifecycle` after the model/reflex commits.

## 5. Observability

New `LatencyTrace` stages (timestamps only): `speechEnd`, `finalIntent`, `preparationStarted`, `preparationReady`, `contextAcquired`, `semanticMatched`, `modelRouted`, `actionAcknowledged`, `cancelAcknowledged`. Wired now: `preparationStarted/Ready`, `finalIntent`, `contextAcquired`, `semanticMatched`, `modelRouted`. Not wired (no client-observable source yet): `speechEnd` (Gemini server VAD), `actionAcknowledged`/`cancelAcknowledged` for the Chrome extension path (available via `BrowserCommandBroker.setOnStateChange`, not yet logged). Report lines contain stage names, IDs and ns timestamps only — a test asserts no page/transcript text.

## 6. Focused correctness evidence

- New `ProductionIntelligenceTests`: 15/15 pass (cancellation states, control lane priority, single side-effect in flight, late completion truthfulness, uncertain outcome, stale-document rejection, coalescing/backpressure, async resolution, preparation discard on intent/document change, bare-command safety, corrections in en/ta/hi, compound routing, medium confidence, multilingual cue detection, telemetry privacy).
- Swift package test run (filter matched the whole `ThozhaCoreTests` module): **888 executed, 0 failures**.
- Browser extension `npm test`: 38/38 (one cancellation test updated to the v2 contract: cancelled-task work is now reported, not dropped). Native-messaging unittest: OK (8 skipped, as before).
- `thozha-benchmarks` release build compiles. Benchmarks **not rerun**.

## 7. Limitations

- No live evidence of any kind: Chrome worker, WebKit, audio, provider.
- The integrated WKWebView browser executes in-process; its in-flight page actions are cancelled via `liveCancelRegistry`/`navGeneration`, not via protocol v2. v2 covers the Chrome-extension path.
- Content-script DOM operations are synchronous; cancellation cannot interrupt one mid-call, only before its commit boundary.
- `speechEnd` cannot be measured without a client VAD; first-transcript remains the origin.
- Correction/underspecified sets are small and author-defined; no human accuracy measurement.
- Older extension builds (serial poll) still work but get no mid-execution cancel; the broker never claims prevention for them.

## 8. Codex validation handoff

1. Rerun `swift run -c release thozha-benchmarks` and compare against `docs/evidence/beta3-*` (do not overwrite). Expected new costs: `ContextPipeline.submit` (main-thread) should be ≪ previous synchronous `ingest`; `resolveReference` now includes a flush + queue hop.
2. Add a benchmark for main-thread `submit` vs `ingest` under 10k-element snapshots, and for `cancel → poll relay` with a busy side-effecting command.
3. Verify cancellation truthfulness: in-flight `navigate`, cancel, no ack → must end `outcomeUncertain`; ack `pre_commit` → `interruptedDuringExecution`; late success → `completedAfterCancelRequest`.
4. Corpus: extend the 16-case reflex corpus with bare/corrected/code-switched cases; confirm 0 executions for underspecified inputs.
5. Live (authorized device only): collect `thozha.reflex` / `thozha.voice_action` lines with `tools/collect_voice_telemetry.py`.
