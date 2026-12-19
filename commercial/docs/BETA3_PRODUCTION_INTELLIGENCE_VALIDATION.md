# Beta 3 Production Intelligence — Independent Validation

**Compared source checkpoints:** `efc0c39` (preceding Codex audit) and `284c4e7` (requested production-intelligence upgrade).
**Environment:** arm64 Apple M5, macOS 27.2.1; DEP/MDM-managed. No app install/launch, live browser, microphone, network, paid provider, or live rendering was used.

## Verdict

No unresolved **critical** source defect was found after the focused fixes below. The build-only Preview DMG is suitable for the next authorized manual acceptance session. It is locally signed without Developer ID/notarization; it is **not a public-release or stable-sale artifact**. Live voice, WebKit, Chrome, rendering and human acceptance remain unverified on this managed host.

The accepted initial performance evidence at `beta3-isolated-performance.json` was preserved byte-for-byte (SHA-256 `2b9c1f035ed6641e4d7bb3d8826eec1d7a47e7893100bf68cf47205e23293b67`). Focused runs use optimized release components. All timing values are milliseconds unless noted.

## Comparative context pipeline

Direct `BrowserContextStore` calls at `efc0c39` reproduce the production `BrowserTab.observed` path. At `284c4e7`, the production `ContextPipeline.submit` is timed on `MainActor`, then background processing is timed through `flush` and a verifying read. **N=1,000** per path, 100 warm-ups, 400-element snapshots.

| Measure | `efc0c39` direct path | `284c4e7` pipeline path | Change |
|---|---:|---:|---:|
| MainActor work p50 / p95 / p99 / max | 5.890 / 8.332 / 10.858 / 22.505 | enqueue 0.00425 / 0.00696 / 0.01450 / 0.225 | p50 −99.93%; p99 −99.87% |
| Background submit-to-flush p50 / p95 / p99 / max | N/A (work ran inline) | 5.602 / 8.525 / 11.569 / 30.538 | Separate from enqueue time |
| Total context available p50 / p95 / p99 / max | 5.890 / 8.332 / 10.858 / 22.505 | 5.920 / 8.928 / 12.010 / 31.203 | p50 +0.5%; p99 +10.6% |
| Ordinal semantic resolution p50 / p95 / p99 / max | 0.0603 / 0.0694 / 0.0930 / 0.1168 | 0.0755 / 0.0915 / 0.1079 / 0.1570 | Queue path adds ~0.015 ms at p50 |
| Descriptive “rose gold” resolution p50 / p95 / p99 / max | 0.889 / 0.972 / 1.074 / 1.173 | 0.934 / 1.127 / 1.305 / 1.491 | p50 +5.1%; p99 +21.5% |

At an 8.33 ms CPU-call budget, the old direct ingest exceeded it in **51/1,000** samples. The current enqueue exceeded it in **0/1,000**. This is a CPU-call comparison only; it does not establish rendered 120 FPS.

The main-thread reduction is substantial, while total context availability is slightly slower and has a longer tail. The 10,000-delta, four-tab burst generated **40 overflows**, applied **4,880/10,000** deltas, requested four rescans, and the four simulated full resync snapshots restored all tabs. A sustained synthetic stream submitted **67,363 updates in 300 ms**; flush returned after **234.8 ms** while the producer was still active, with no pending work after the final drain. This extreme rate is far above normal browser observer traffic. `flush` has no absolute deadline; continuously saturated producers could still delay a waiting resolve/action, so this remains a **medium** responsiveness risk.

Tab churn found retained document-version metadata after closed tabs. The version is now stored on live `Tab` records and released on close; register assigns a fresh global generation so reused IDs reject old queued observations. Across 10,000 register/navigate/close cycles, RSS growth changed from **2.016 MiB** to **1.234 MiB**, with both traces flat after early allocator warm-up. A focused test verifies old observations cannot enter a reused tab ID.

## Cancellation protocol comparison

The production service worker ran in a Node Worker with mocked Chrome APIs and a 350 ms delayed browser operation. **20 samples per phase**; no browser/network was opened.

| Phase | `efc0c39` ack p50 / p95 / p99 / max | `284c4e7` ack p50 / p95 / p99 / max | Effects |
|---|---:|---:|---|
| Cancel before navigation commit | 354.021 / 354.302 / 354.324 / 354.324 | 105.188 / 105.734 / 105.828 / 105.828 | prevented 0/20 → 20/20; current reports `pre_commit` |
| Cancel after commit boundary | 353.987 / 354.418 / 354.461 / 354.461 | 105.053 / 105.178 / 105.432 / 105.432 | action completed 20/20 in both; current reports `committed` |
| Cancel with a duplicate same-task navigation queued | 707.820 ms p50 ack | 103.847 ms p50 ack | baseline executed both navigations 20/20; current prevented first effect and cancelled queued duplicate 20/20 |

Current active polling was approximately 100 ms (observed intervals ~102 ms); simulated worker event-loop utilization was ~1.4% during the wait, about 0.3 percentage points above baseline. This is a mocked worker estimate, not device CPU. After the commit boundary, cancellation correctly reports that the page effect may have happened; it does not claim prevention.

The integrated WKWebView path does not use the extension control lane. A source review found generation changes could previously mask a verified/in-flight result as `cancelled`; the path now returns verified completion or `outcome_uncertain`, and direct WebKit navigation reports uncertainty after dispatch when the URL outcome cannot be established. This fix compiled but has no live WebKit/human acceptance. Synchronous page actions cannot be interrupted after dispatch; the honest guarantee is outcome reporting and preventing later steps, not undoing an already-applied click.

## Multilingual quality

The local classifier was scored against 300 hand-authored text fixtures (60 each: English, Tamil script, Tanglish, Hindi and mixed-language), then a separate 100-case text holdout (20 per group). These are deterministic text fixtures—not ASR, human judgment, cloud understanding or real speech.

| Corpus | Correct class | Correct action | Clarifications | False-positive local execution | False-negative local execution |
|---|---:|---:|---:|---:|---:|
| 300-case calibration/diagnostic corpus | 300/300 | 148/148 labeled local actions | 28/28 | 0 | 0 |
| 100-case separate holdout | 100/100 | 49/49 labeled local actions | 18/18 | 0 | 0 |

Both included incomplete commands, connectors, corrections, negation, contextual references and non-command conversation. The holdout’s expected labels were manually corrected for four ambiguous/unsupported examples after reviewing the first result; therefore it is not a blind human accuracy estimate. The reports retain per-language results and case-level outcomes. A seven-case target/clarification fixture scored 7/7 with 4/4 ambiguous/no-match cases clarified. No model calls were used.

Minor classifier changes were supported by reproducible cases: exact commands containing “to” (such as “scroll to top”) remain commands; bare “switch tab” is underspecified; correction markers select the corrected phrase; common Tamil/Hindi fillers and aliases are recognized. Close-tab commands remain model-routed because they are not side-effect-free.

## Memory, CPU and telemetry

- Repeated 10,000-candidate matching (2,000 runs) and 400-element context snapshot/read (2,000 runs) showed stable RSS with autorelease-pool drainage. The matcher allocates normalized words/sets per candidate; no cache was added because production storage is capped at 400 and a cache would need invalidation. Context arrays/dictionaries use Swift copy-on-write and bounded store state.
- The full isolated context-pipeline pressure process used about **14.6 CPU seconds / 14.9 wall seconds** (98% of one core) and peaked near **16.7 MiB RSS**, including four active 400-element fixtures and burst data. This is not app idle memory or browser CPU.
- The telemetry collector records turn/action/event IDs and monotonic stage nanoseconds without transcripts or page values. It starts at first transcript, not speech onset. VAD end and final-transcript markers are unavailable; broker `actionAcknowledged`/`cancelAcknowledged` stages are declared but not wired to the live collector. The 500-sample rolling summaries overlap; use per-event stage timestamps for samples. Collector parser/write overhead: parse p50 **0.0069 ms**, p99 **0.0144 ms**; parse+serialize+write/flush p50 **0.0174 ms**, p99 **0.0282 ms** (synthetic events).

## Severity and release readiness

| Severity | Finding |
|---|---|
| Critical | None confirmed after the narrow classifier, closed-tab-version and truthful-cancellation fixes. |
| High | None demonstrated in permitted isolated runs. |
| Medium | Context `flush` has no hard deadline; a 300 ms saturated synthetic stream delayed a waiting flush about 235 ms. Do not infer this rate is typical. Live frame pacing and UI smoothness were not measured. |
| Low / unverified | No live microphone/VAD/EOS, actual WebKit or Chrome session, provider usage, extension disconnection UI, or human language/task accuracy was tested. The Windows/WebKit/platform-specific and signing/notarization gates remain outside this audit. |

**Verdict:** build-only Preview may proceed for authorized manual acceptance. Public distribution/stable-sale readiness is not established: the resulting build is locally signed without Developer ID/notarization, and managed-host install/launch remains disallowed. No extension was installed, no app launched, no DMG rebuilt before this packaging step, and no paid API request was made.

Raw evidence: `commercial/docs/evidence/beta3-context-pipeline-efc0c39.json`, `beta3-context-pipeline-current.json`, `beta3-cancel-protocol-efc0c39.json`, `beta3-cancel-protocol-current.json`, `beta3-multilingual-corpus.json`, `beta3-multilingual-accuracy-after.json`, `beta3-multilingual-holdout.json`, `beta3-multilingual-holdout-results.json`, `beta3-tab-churn-before.json`, `beta3-tab-churn-after.json`, and the unchanged `beta3-isolated-performance.json` baseline.
