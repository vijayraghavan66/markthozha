# Beta 3 Independent Performance Benchmark and Acceptance

**Run date:** 2026-12-19 (Asia/Kolkata)  
**Source tested:** `beta3/unified-ecosystem` at `a661c185ee2d259a74ceadf46292ce80cac57422`  
**Environment:** Apple Silicon macOS; DEP/MDM enrollment confirmed. No GUI automation, browser interaction, microphone capture, app launch, or live provider request was performed.

## Executive result

The current source includes the predictive/reflex engine from `bcf9454`, with `a661c18` adding allowlisted `NSLog` reflex timing output. This independent pass ran the complete isolated regression suite and built an exact-HEAD Preview DMG. It did **not** produce real-world latency, browser, audio, resource, Gemini-consumption, or human acceptance measurements: the documented host restriction applies, and live calls could incur provider charges. No measurements are fabricated or inferred from unit tests.

The latest existing pre-run DMG was `commercial/build/Thozha-Preview-0.1.0.dmg`, embedded build `f6341c4`, SHA-256 `db5406cc3de4ecf586e54de9318c3b3c726c66bfa1dbdac11a98c1c4e4d50e92`. It was stale for this source. No remote `markthozha/beta3/unified-ecosystem` ref was advertised; the inspected current checkpoint is the local branch HEAD. A new exact-HEAD DMG and source recovery set are recorded under `commercial/release/beta3-a661c18/`.

## Build identity and package evidence

| Check | Result | Evidence |
|---|---|---|
| Source tree before build | PASS, clean | `git status` clean at start; HEAD `a661c18` |
| Build | PASS | `commercial/tools/build_preview.sh --build-only --dmg`; embedded version `a661c18`, arm64 Preview, minimum macOS 14.0 |
| Bundle audit | PASS, 0 failures | `BUNDLE-AUDIT.json`; strict nested code signature, dependencies, entitlements, metadata and icon checks passed |
| DMG integrity | PASS | `hdiutil verify` reported VALID |
| DMG SHA-256 | `a2d8187acd218051e540e2a9f29a00ebf8a64b8414ed6fd15b7fd0b9ae8fc810` | `SHA256SUMS` |
| Signing/distribution | BLOCKED | Local signing identity, Team ID not set; no notarization. This is not a stable or distributable release. |
| Recovery set | PASS, integrity checked | Zip test passed; contained DMG and source archive each match `SHA256SUMS`. Zip SHA-256 `9d12473ab12b994b394efa8ae5badd137ee5b5ae7a02efedebdcb4c9b0ebc14e`. |

The source archive is `git archive` of the exact commit and contains no ignored or untracked data. It is a source/build recovery set, not an installed-app rollback. No installed Preview, rollback bundle, branch, application data, or Personal edition was changed.

## Regression results

`bash commercial/tools/run_all_tests.sh` completed successfully:

| Suite | Result |
|---|---:|
| Swift | PASS — 870 / 870 |
| Rust | PASS — 28 / 28 |
| Browser extension Node | PASS — 38 / 38 |
| Browser extension fixture Python | PASS — 4 / 4 |
| Page-side runtime | PASS — 45 checks |
| Complex-site runtime | PASS — 45 checks |
| Acceptance manifest/verifier self-test | PASS — manifest of 120 tasks |

These prove isolated regression coverage only. The browser-runtime suites and acceptance self-test are not real-world browser acceptance.

## Performance measurements

This table is for live end-to-end voice/browser stage observations. The isolated production-component timings appear in the follow-up section below. The telemetry code records monotonic stage pairs. No eligible live session was run and no benchmark dataset with actual voice/browser events was available. Consequently sample count is zero for each live stage; latency and failure rate are **NOT TESTED**, rather than zero.

| Stage | Samples | p50 | p95 | Maximum | Failure rate | Status |
|---|---:|---:|---:|---:|---:|---|
| Speech detection / VAD start | 0 | — | — | — | — | NOT TESTED; Gemini owns server VAD |
| First partial transcription | 0 | — | — | — | — | NOT TESTED |
| Final transcription | 0 | — | — | — | — | NOT TESTED |
| End-of-speech → final transcript | 0 | — | — | — | — | NOT TESTED; must remain separate from post-transcription timing |
| Intent resolution | 0 | — | — | — | — | NOT TESTED |
| Predictive target preparation | 0 | — | — | — | — | NOT TESTED |
| Confirmed intent → local dispatch | 0 | — | — | — | — | NOT TESTED |
| Gemini tool-call round trip | 0 | — | — | — | — | NOT TESTED |
| Browser action → visible change | 0 | — | — | — | — | NOT TESTED |
| Outcome verification | 0 | — | — | — | — | NOT TESTED |
| Spoken response start | 0 | — | — | — | — | NOT TESTED |
| Interruption detection → cancellation | 0 | — | — | — | — | NOT TESTED |
| Complete end-of-speech → visible action | 0 | — | — | — | — | NOT TESTED |

Do not compare local unit-test timings to the acceptance targets. The architecture document's `under 100 ms`, `300–800 ms`, and `within 2 seconds` are targets, not results.

## Acceptance matrix

| Area / requested cases | Status | Evidence or blocker |
|---|---|---|
| Source state and latest implementation | PASS | `a661c18` follows `bcf9454`; current engine source and architecture status inspected. No remote branch ref was available to supersede local HEAD. |
| Exact-source build | PASS | Build embeds `a661c18`; bundle audit and DMG checks passed. |
| Local reflex routes and multilingual reflex table | PASS (unit) | Covered by the full Swift suite. No speech/audio evidence. |
| Scroll up/down, back/forward, tab switching | NOT TESTED (live) | No production UI entry point exercised. |
| Website navigation; Amazon/Flipkart search; wedding kurtas; rose-gold target; variants | BLOCKED | Requires live authorized browser/device and possibly provider reasoning. No page was opened and no product selection was made. |
| YouTube search/playback; dynamic/custom controls; “open the third one” | BLOCKED | Same live-browser restriction; runtime fixture coverage does not count. |
| Mid-sentence instruction changes; interruption of executing work | BLOCKED | No mic or running UI task exercised. |
| English, Tamil, Tanglish, Hindi, other implemented languages; switching/mixed commands; Unicode | PASS (unit only) / NOT TESTED (audio) | Reflex table tests cover 16 languages. Automatic recognition, language switching and real audio remain unverified. |
| Background music and accidental speech activation | NOT TESTED | No microphone/audio capture. |
| Predict-before-end; no premature action; changed intent invalidation | PASS (unit only) / NOT TESTED (live) | Predictor tests do not establish timing or safety under live streamed transcription. |
| Cross-source duplicate prevention; repeated commands; stop/cancellation | PASS (unit only) / NOT TESTED (live) | Arbiter and predictor tests passed in Swift suite; no observed browser actions. |
| Locally resolved commands make no planning call | NOT TESTED | Requires production Live request instrumentation; no Gemini request was sent. |
| Gemini requests/tokens/frames/local-cloud ratio/duplicate calls/background-agent use | NOT TESTED | No live session or provider accounting data; quota behavior not exercised. |
| Rate-limit recovery | PASS (regression fixtures only) / NOT TESTED (live) | Isolated tests only; no live 429 and no quota exhaustion. |
| Context growth | NOT TESTED | Requires an extended live conversation. |
| Isolated benchmark process CPU/RAM | PASS, measured below | CPU/RAM numbers are for the release benchmark process and generated fixtures, not the running app. |
| App idle resources/browser responsiveness/frame pacing/audio overhead/multi-tab/vision toggle | NOT TESTED | No app or browser was launched. |
| Freefall comparison | PARTIAL | Only Freefall's published, separately sourced numbers below are cited; no comparable Thozha sample exists. |
| Build-only DMG and recovery checksums | PASS | See package evidence above and `commercial/release/beta3-a661c18/`. |

Acceptance target scorecard:

| Target | Status |
|---|---|
| Local dispatch <100 ms after confirmed intent | NOT TESTED |
| Simple voice-to-visible-action 300–800 ms | NOT TESTED |
| Complex first useful action within 2 seconds | NOT TESTED |
| Zero duplicate actions / unauthorized speculative actions / false-success reports | NOT TESTED live; no claim of zero incidents |
| Zero unnecessary tabs for single-target requests | NOT TESTED |
| No extra Gemini planning calls for local commands | NOT TESTED |

## Freefall comparison

`REALTIME_BROWSER_ARCHITECTURE.md` records Freefall's published benchmark from its own machine and simulated app: an instant scroll at p50 4 ms after release with a zero-millisecond model stand-in; hands-free model-planned search about 2.06 s p50 versus instant scroll about 0.88 s, with a 1.2 s stand-in model. Definitions include Freefall's VAD/STT path and do not match a Thozha production session. These are explicitly Freefall figures, not independently reproduced here. No before/after Thozha comparison is valid because no baseline or current live sample was collected.

## Architecture state and blockers for Claude

The architecture status table, last updated after `8b088b8` and still applicable to code integrated at `bcf9454` / logged at `a661c18`, records:

- Foundation, local reflex, prediction, awareness, Gemini budget scaffolding and interaction: implemented to varying unit-verified levels.
- Instrumentation gap: client cannot observe Gemini server VAD start/end; end-of-speech and mic/VAD timestamps are absent. Remaining fixed waits still exist in page-action execution.
- Prediction gap: element pre-ranking for model-directed contextual references such as “the third one” is not wired during speech.
- Multilingual gap: Telugu, Malayalam, Kannada, Bengali and Marathi local reflex dictionaries are minimal; no real accent/ASR variant coverage. All provider-language claims remain key/provider-dependent and live-unverified.
- Gemini gap: newer Live model names and non-blocking tool scheduling are not validated/enabled; provider budget currently gates visual frames only. Local-note suppression of duplicate model actions needs live verification.
- Interaction gap: trusted native WebKit input and RTL/IME behavior remain live-unverified; fixed sleeps remain.
- Acceptance gap: no live browser, voice, provider, resource, or human acceptance.

No behavioral bug fix was identified from the permitted checks. The follow-up adds timing/reporting instrumentation and a standalone collector only; no architecture rewrite was attempted. Build output emitted existing Swift concurrency/deprecation-style warnings in `BrowserWorkflows.swift`, `Meetings.swift`, `PlanningFailover.swift`, and other unrelated source locations; builds completed. These are not demonstrated benchmark regressions and were left unchanged.

## Manual acceptance procedure for an authorized test device

Use a personally owned or explicitly Thozha-authorized, unmanaged Mac and an isolated browser profile with disposable accounts/pages. Confirm policy authorization before setup. Use an existing provider configuration only when the planned calls have no added charge; set a small request/token budget and stop before quota pressure. Do not make purchases, submit real forms, or enter credentials. Do not test on employer/client profiles.

1. Record the exact app build, macOS version, hardware, browser version, Gemini model, language setting and vision setting. Install/open only the matching `a661c18` Preview DMG in the isolated test environment; pair only the intended browser profile.
2. Enable local telemetry and export per-turn records. For every run record monotonic times for speech start (if observable), first partial, end-of-speech, final transcript, route, preparation begin/end, confirmed dispatch, tool-call start/end, visible page-signature change, verification and response audio start. Keep end-of-speech→final-transcript separate from final-transcript→dispatch and end-of-speech→visible-action.
3. Run at least 30 repetitions per simple local command and at least 20 per browser workflow, with a fixed starting page and reset state. Report p50, nearest-rank p95, max, N and failures; retain raw de-identified JSONL. Mark failures from an independent page/URL/value check, not the assistant's spoken claim.
4. In the production browser path, cover scroll up/down, back/forward, next/previous tab, a single website navigation, Amazon and Flipkart search, wedding-kurta search, rose-gold target selection and variant selection without checkout, YouTube search/playback, a disposable dynamic form/custom control, and ordinal reference “open the third one.” Count tabs before/after single-target requests.
5. For prediction safety, speak an incomplete command and pause, then change its target/intention before completion. Confirm zero dispatch before final confirmation, stale preparation is discarded, and one final intent yields one action. Repeat an identical legitimate command after the dedupe window. Interrupt during an action and separately issue stop; verify no obsolete queued action runs and inspect final page state.
6. Test English, Tamil, Tanglish, Hindi and other locally implemented languages with scripted prompts and naturally spoken audio. Include mixed-language phrases, language changes, Unicode typed search, music playing at low/normal volume, silence and unrelated speech. Keep fixture-based transcript results separate from microphone results.
7. For provider accounting, record per-task requests, request IDs, token counts where available, visual frames, local/cloud route, retries, duplicate IDs and background-agent tokens. Inject a synthetic 429 in isolated tests; do not provoke a live quota failure. Track prompt/context size over a fixed 30-minute conversation.
8. Sample idle CPU/RAM for 5 minutes, then active task load for 10 minutes. Compare visual awareness off/on with identical pages; record browser responsiveness and frame intervals with one and several tabs. Measure audio CPU with audio idle and speech active.
9. Verify false-success independently, preserve failure logs, and publish the raw sample count plus summary before assigning PASS. Any unavailable stage stays BLOCKED/NOT TESTED.

## Evidence paths

- `commercial/docs/REALTIME_BROWSER_ARCHITECTURE.md`
- `commercial/docs/CAPABILITY-OWNERSHIP.md`
- `commercial/app/Tests/ThozhaCoreTests/RealtimeIntelligenceTests.swift`
- `commercial/acceptance/README.md`
- `commercial/release/beta3-a661c18/RECOVERY-README.md`
- `commercial/release/beta3-a661c18/SHA256SUMS`

## Follow-up: isolated production-component performance run

This follow-up directly measures the production Swift implementations with a release-mode harness. It supersedes the earlier “no isolated measurements” status for the components below; the live pipeline remains unmeasured.

- **Build:** `swift run -c release thozha-benchmarks` from `commercial/app/`; SwiftPM optimized release executable. The benchmark source is `commercial/app/Sources/ThozhaBenchmarks/main.swift`.
- **Host:** arm64 Apple M5, macOS 27.2.1. No Thozha GUI, browser, audio capture or provider was started.
- **Warm-up and samples:** 500 warm-ups and at least 5,000 timed samples per microbenchmark unless stated otherwise. Large semantic matching: 2,000 measured at 10,000 candidates. Context snapshots: 300 each except 150 at 10,000 input; context reads: 1,000. FrameGate: 2,000 changed/unchanged scans and 500 full-frame grid extractions. Contention: 1,000 32-way rounds and 5,000 reflex/model races. Broker cancellation: 500.
- **Timing method:** monotonic `DispatchTime` around the actual component operation; percentile is nearest-rank. Fixtures are prepared outside timing for semantic matching, FrameGate feed, and snapshot ingestion. Failure rate is failed expected-result checks / samples.
- **Data:** complete machine-readable run at `commercial/docs/evidence/beta3-isolated-performance.json`.

Latency figures are milliseconds. Sub-millisecond numbers are shown in ms; for example `0.001` ms is one microsecond.

### Reflex and prediction

| Production operation / fixture | N | p50 | p95 | p99 | Max | Failures |
|---|---:|---:|---:|---:|---:|---:|
| English intent (`en`) | 5,000 | 0.00208 | 0.00221 | 0.00250 | 0.03413 | 0 / 0% |
| Tamil script (`ta`) | 5,000 | 0.00246 | 0.00296 | 0.01171 | 0.02608 | 0 / 0% |
| Tanglish / romanized Tamil (`ta`) | 5,000 | 0.00171 | 0.00183 | 0.00358 | 0.03746 | 0 / 0% |
| Hindi script (`hi`) | 5,000 | 0.00263 | 0.00283 | 0.00404 | 0.02954 | 0 / 0% |
| Romanized Hindi (`hi`) | 5,000 | 0.00196 | 0.00208 | 0.00213 | 0.03638 | 0 / 0% |
| Telugu (`te`) | 5,000 | 0.00238 | 0.00250 | 0.00279 | 0.03046 | 0 / 0% |
| Malayalam (`ml`) | 5,000 | 0.00300 | 0.00321 | 0.00404 | 0.04413 | 0 / 0% |
| Kannada (`kn`) | 5,000 | 0.00350 | 0.00371 | 0.00429 | 0.02471 | 0 / 0% |
| Bengali (`bn`) | 5,000 | 0.00304 | 0.00321 | 0.00404 | 0.02833 | 0 / 0% |
| Marathi (`mr`) | 5,000 | 0.00246 | 0.00263 | 0.00271 | 0.03150 | 0 / 0% |
| Spanish (`es`) | 5,000 | 0.00117 | 0.00125 | 0.00142 | 0.03308 | 0 / 0% |
| French (`fr`) | 5,000 | 0.00150 | 0.00163 | 0.00188 | 0.01792 | 0 / 0% |
| German (`de`) | 5,000 | 0.00188 | 0.00200 | 0.00208 | 0.03654 | 0 / 0% |
| Arabic (`ar`) | 5,000 | 0.00129 | 0.00138 | 0.00183 | 0.03583 | 0 / 0% |
| Chinese (`zh`) | 5,000 | 0.00150 | 0.00158 | 0.00167 | 0.00321 | 0 / 0% |
| Japanese (`ja`) | 5,000 | 0.00225 | 0.00233 | 0.00238 | 0.02754 | 0 / 0% |
| Korean (`ko`) | 5,000 | 0.00129 | 0.00138 | 0.00142 | 0.00283 | 0 / 0% |
| Mixed Tanglish intent | 5,000 | 0.00383 | 0.00400 | 0.00417 | 0.02521 | 0 / 0% |
| Compound command rejection | 5,000 | 0.00579 | 0.00592 | 0.00600 | 0.00996 | 0 / 0% |
| `IntentPredictor.append` partial preparation | 5,000 | 0.00275 | 0.00313 | 0.00379 | 0.04258 | 0 / 0% |
| Confirm already-prepared intent | 5,000 | 0.000042 | 0.000084 | 0.000125 | 0.000709 | 0 / 0% |
| Changed instruction invalidates prepared intent | 5,000 | 0.62808 | 0.67425 | 0.82613 | 23.77354 | 0 / 0% |

The final row includes reclassifying the appended compound transcript through the full multilingual matcher; it is not merely a predictor-state clear. The confirm timing calls the production API with a synthetic timestamp after the stability threshold, so it excludes the intentional 350 ms quiet/debounce wait. No speech recognition or automatic spoken-language detection is measured by these transcript fixtures.

### Semantic target matching

| Production matcher (`BrowserEntityMatcher.resolve`, “rose gold wedding kurta”) | Candidates | N | p50 | p95 | p99 | Max | Failures |
|---|---:|---:|---:|---:|---:|---:|---:|
| Exact unique target | 100 | 5,000 | 0.20546 | 0.22221 | 0.24921 | 0.38813 | 0 / 0% |
| Exact unique target | 1,000 | 5,000 | 2.10779 | 2.30271 | 3.20500 | 4.84921 | 0 / 0% |
| Exact unique target | 10,000 | 2,000 | 21.50825 | 23.17046 | 26.69738 | 35.61250 | 0 / 0% |

This confirms linear-scan cost grows roughly with candidate count. These are matcher-only timings over in-memory candidate arrays; the live context store separately caps stored elements at 400.

### Arbiter, replay, contention, cancellation

| Production operation | N / workload | p50 | p95 | p99 | Max | Failures |
|---|---|---:|---:|---:|---:|---:|
| `ExecutionArbiter.decide` sequential, unique fingerprints, 1 ms simulated spacing | 10,000 | 0.04613 | 0.05771 | 0.06821 | 0.13042 | 0 / 0% |
| Same tool ID replay decision | 10,000 | 0.00033 | 0.00033 | 0.00038 | 0.01996 | 0 / 0% |
| 32 concurrent requests, same tool ID | 1,000 rounds; 32,000 requests | 0.00154 / round | 0.00229 | 0.04492 | 0.09579 | 0 / 0% |
| Concurrent reflex vs model, same fingerprint and distinct IDs | 5,000 rounds | 0.00067 / round | 0.00092 | 0.00129 | 0.03658 | 0 / 0% |
| Same-ID action prevention (per invocation) | 5,000 | 0.00029 | 0.00033 | 0.00038 | 0.01754 | 0 / 0% |
| `BrowserCommandBroker.cancel` to queued continuation observing cancellation | 500 | 0.01821 | 0.02354 | 0.03550 | 0.04733 | 0 / 0% |

In 32-way contention, exactly 1,000 requests executed and 31,000 replayed; all 1,000 rounds had exactly one execution. In the reflex/model race, all 5,000 rounds had one execution and one cross-source duplicate suppression. The concurrency latency is wall-clock round time, including Dispatch scheduling; it is not an individual call latency. Broker timing starts at `cancel(taskID:)` and stops when the suspended local command continuation observes cancellation; it excludes network/browser cancellation acknowledgement.

### FrameGate and browser context

| Production operation | N | p50 | p95 | p99 | Max | Failures |
|---|---:|---:|---:|---:|---:|---:|
| Extract 256×160 luma grid from 1280×720 BGRA pixels | 500 | 0.03013 | 0.03038 | 0.03617 | 0.06117 | 0 / 0% |
| `FrameGate.feed`, unchanged grid | 2,000 | 0.01167 | 0.01188 | 0.01213 | 0.02904 | 0 / 0% |
| `FrameGate.feed`, one changed cell | 2,000 | 0.01188 | 0.01204 | 0.01213 | 0.01908 | 0 / 0% |
| `BrowserContextStore` snapshot ingest, 100 input elements | 300 | 1.34542 | 1.47025 | 1.63208 | 1.98433 | 0 / 0% |
| Context read, 100 input elements | 1,000 | 0.06938 | 0.07608 | 0.09650 | 0.14675 | 0 / 0% |
| Snapshot ingest, 400 input elements | 300 | 5.44983 | 5.77413 | 6.23296 | 7.22375 | 0 / 0% |
| Context read, 400 input elements | 1,000 | 0.18717 | 0.19725 | 0.20917 | 0.23942 | 0 / 0% |
| Snapshot ingest, 1,000 input elements (400 stored) | 300 | 5.33650 | 5.49592 | 5.61233 | 6.08800 | 0 / 0% |
| Context read, 1,000 input elements | 1,000 | 0.18208 | 0.18867 | 0.19554 | 0.21008 | 0 / 0% |
| Snapshot ingest, 10,000 input elements (400 stored) | 150 | 5.11004 | 5.33996 | 5.37729 | 5.39842 | 0 / 0% |
| Context read, 10,000 input elements | 1,000 | 0.18471 | 0.35638 | 0.61858 | 2.25808 | 0 / 0% |

Context ingest includes production validation, sanitization, element conversion, store locking, trimming and change recording. Context reads include production ordering/serialization into the returned structured dictionary. Input fixture construction and empty-store setup are outside the timed region.

### Provider budget and resource usage

| Production operation | N | p50 | p95 | p99 | Max | Failures |
|---|---:|---:|---:|---:|---:|---:|
| `ProviderBudget.request` + `finish` (no network) | 10,000 | 0.000042 | 0.000084 | 0.000084 | 0.000250 | 0 / 0% |
| Synthetic 429 → backoff → simulated expiry/recovery | 3,000 | 0.000250 | 0.000292 | 0.000333 | 0.000583 | 0 / 0% |

Resource numbers cover the isolated benchmark process, not an idle or active Preview application:

- Total benchmark wall time: **84.43 s**; process CPU: **83.66 s**, averaging **99.08% of one core** across the run. The run is intentionally CPU-bound due to 10k-element semantic matching and repeated 65,536-cell FrameGate scans.
- RSS baseline: **6.27 MiB**; final: **321.88 MiB**; peak: **321.88 MiB**. Peak includes generated 10,000-candidate fixtures and repeated matcher allocations; it should not be interpreted as app idle RAM. It does show allocation churn from the current linear matcher under this stress workload.
- Provider rate-limit recovery used only synthetic time and `ProviderBudget.finish(rateLimited: true)`. No HTTP request, Gemini request, paid service or quota was used.

### Benchmark comparison and live boundary

The measured production core components are present at `bcf9454`; the implementations measured here (`RealtimeIntelligence.swift`, `BrowserEntityMatcher.swift`, `BrowserContextStore.swift`, `FreefallFrameGate.swift`, `BrowserCommandBroker.swift`) are unchanged between that integration checkpoint and `a661c18`. The prior checkpoint before `bcf9454` does not contain equivalent components, so there is no honest earlier performance baseline to compare. The prior DMG build `f6341c4` is not a performance baseline either.

These numbers measure deterministic production functions only. They do **not** measure microphone/VAD timing, actual partial/final transcript quality, server turn latency, WebKit rendering, website network waits, response audio, or full voice-to-visible-action time. In the app source, `LatencyTrace.begin()` had been initialized at first input transcript but labeled `speechStart`; it now labels that observable origin `transcriptFirst`. It does not create an end-of-speech timestamp. `reportLine()` now includes p99. These source-only instrumentation corrections are not in the previously built DMG, and no DMG was rebuilt.

### Next authorized manual session telemetry

Collector: `commercial/tools/collect_voice_telemetry.py`. It listens only to local Unified Logging entries from the `Thozha Preview` process containing `thozha.reflex` or `thozha.voice_action`; it saves no transcript or page data. Instrumentation logs reflex completion, model browser-action completion, first response audio and interruption/provider cancellation latency. During an authorized manual Preview session run:

```sh
python3 commercial/tools/collect_voice_telemetry.py --output "$HOME/Library/Logs/Thozha/voice-telemetry.jsonl"
```

Press Ctrl-C after the session. `--duration SECONDS` can bound collection. Each JSONL row contains the route/action, matched language when available, result status, timestamp, cancellation duration when available and current rolling stage percentile summaries. Existing installed builds that emit the earlier reflex-only format provide p50/p95/max; source-updated builds include p99 and model-action events. The row explicitly marks end-of-speech as unavailable and the clock origin as the first transcript fragment. It is a local source collector; it does not install, launch, or control Thozha. Build/install of updated app instrumentation remains a separate authorized action.

## Focused production intelligence audit

Run after the accepted baseline without rebuilding its DMG or running the full suite. Release harness modes exercise production code and use autorelease pools around repeated work to approximate normal macOS event-loop drainage. The original baseline file `beta3-isolated-performance.json` is unchanged.

### Main-thread call paths

| Component | Call path | Evidence | Finding |
|---|---|---|---|
| Predictive preparation | `AppModel.onLive` → `handleReflexPartial` → `IntentPredictor.append` | `AppModel` and its extension are `@MainActor`; release baseline append p50 0.00275 ms. Confirmation prefix guard p50 0.00254 ms; completed confirmation p50 0.01008 ms after guard. | **Synchronous on main**, but measured work is small. No dispatch/cache change warranted. |
| Semantic target resolution | `browser_control`/`BrowserVoice` → `BrowserContextStore.resolveReference` → matcher | A focused `MainActor.run` verified all 1,000 calls were on the main thread. With 400 elements: p50 1.016 ms, p95 1.068 ms, p99 1.116 ms, max 1.340 ms; 1,000/1,000 selected the expected target. | **Synchronous on main**. Below one 60 Hz frame in this capped production path; no cache or background refactor warranted. The standalone 10,000-candidate stress case is outside the store’s 400-element cap. |
| Context ingestion | `BrowserObserverBridge` → `Task { @MainActor }` → `BrowserTab.observed` → `BrowserContextStore.ingest` | The observer explicitly hops to `MainActor`; `BrowserTab` is `@MainActor`. Repeated 400-element snapshot+read: p50 6.011 ms, p95 7.935 ms, p99 8.945 ms, max 13.506 ms. | **Synchronous on main** and can consume much of a frame in a full resync. Normal DOM deltas are smaller; moving ingestion safely needs navigation/authorization ordering changes. No risky queue change was made without live smoothness evidence. |

Thus the literal “never blocks the main UI thread” condition is **not met** by source structure. These calls do block synchronously, although measured median/p99 durations remain below 16.7 ms on this host. Human-visible UI smoothness remains untested.

### Matching and retained memory

| Workload | Before / baseline | After / audit | Interpretation |
|---|---:|---:|---|
| `BrowserEntityMatcher.resolve`, 10,000 labels, 2,000 repeats; after 100 warmups | RSS 6.797 MiB baseline, 6.859 MiB peak, 6.781 MiB final | RSS 6.891 MiB baseline, 6.906 MiB peak, 6.516 MiB final | No retained-memory growth. Per-call labels are normalized into word arrays/sets and rescanned, so temporary allocation churn is visible in the ~21–23 ms matching time. |
| `BrowserContextStore` 400-element snapshot + `currentContext`, 2,000 repeats; after 100 warmups and per-iteration autorelease pool | RSS 10.313 MiB baseline, 9.578 MiB peak, 9.563 MiB final | RSS 9.938 MiB baseline, 10.266 MiB peak, 9.375 MiB final | No retained-memory growth in the bounded store. An earlier loop without autorelease-pool drainage climbed to 183 MiB; with event-loop-like drainage it stabilized around 9–10 MiB. That earlier rise was temporary Foundation/Swift allocation retention in the harness, not a store leak. |

The matcher repeatedly normalizes candidate labels into word arrays, joined strings, and sets inside each candidate check. This is the main transient-allocation source by code inspection; allocation counts were not collected. Snapshot ingestion takes a value-semantic tab snapshot under lock; mutating its element dictionary triggers copy-on-write, and `currentContext` constructs response dictionaries/arrays. These copies support value semantics and output serialization; no redundant retained copy was found. A matcher cache could reduce large-list churn, but the live store exposes at most 400 elements and full resolution is about 1 ms at that cap. A cache would add invalidation and retained-memory cost without a demonstrated production need. Store collections are bounded (400 elements, 200 changes, 30 pages, 20 interactions, 600 shown fingerprints). No copy/cache optimization was applied.

### Accuracy and targeted improvements

- Curated local-reflex corpus: 16 cases across English, Tamil, Tanglish, Hindi, connectors, ambiguous phrases and compounds. Before: 15/16 classifications; bare `scroll` was a false-positive reflex candidate because it maps to scroll-down. Correction before the 300 ms confirmation gate correctly invalidated its prior prediction.
- A simulated 350 ms pause on that incomplete `scroll` **would previously confirm and execute**. The predictor now checks whether an exact match is a prefix of a known different action and defers it. After: the incomplete prefix no longer confirms; a completed `scroll up` still confirms. This is a narrow safety fix; ambiguous standalone commands fall through to Gemini.
- The 16-case lexical corpus still records the bare word as one raw classifier false positive; effective predictor execution false positives for the tested partial trajectory changed **1 → 0**. This is fixture evidence, not human accuracy.
- Semantic corpus: 7/7 expected target/clarification outcomes; 4/4 ambiguous/no-match cases clarified rather than selecting a wrong product. Context ordinal/“next one” follow-ups passed. The sample is deliberately small and author-defined; it does not establish real-world false-positive or clarification rates.
- `BrowserCommandBroker.cancelledTasks` grew without bound: 100,000 unique cancellations raised isolated RSS by **8.09 MiB**. It now uses a 512-entry / 60-second tombstone bound (matching the extension cap). After: 100,000 cancellations changed RSS by **0.47 MiB**, with the 10 samples flat at 6.89–6.91 MiB. The filtered release `BrowserCommandBrokerTests` suite passed **8/8**; the new conflicting-prefix predictor test passed **1/1**. The complete regression suite was not rerun.

No caching change was justified. No live product target or spoken intent was presented; these accuracy rates apply only to the curated corpus.

### Cancellation propagation audit

The production broker test harness polled an `act` command so it was **in flight**, then called `cancel(taskID:)`. The caller continuation observed cancellation in 0.033 ms in the focused run, and a cancel relay was queued. This proves only app-side cancellation and relay enqueueing.

Source inspection of `commercial/browser-extension/src/service-worker.js` shows `pollLoop()` awaits `handleCommand()` before polling again. `handleCommand()` awaits `executeBrowserRequest()`, which can await `chrome.tabs.sendMessage()`. Therefore a cancel relay cannot reach the extension while its current command is still awaiting that response. The content action itself is synchronous and has no abort token. An active page action may finish after Thozha has already told its caller it was cancelled. **End-to-end active-worker cancellation remains BLOCKED** pending an out-of-band cancellation protocol and truthful “action may have completed” outcome handling. No unsafe partial workaround was added.

### Telemetry audit

The collector now records:

- Per-event `turn_id`, `action_id` (`turn_id:action_seq`) and `correlation_id` (`turn_id:action_seq:event_seq`).
- Monotonic stage timestamps in nanoseconds from the app and collector monotonic time; a wall-clock Unified Log timestamp remains for human ordering.
- Route/action/status, local-reflex language, outcome, cancellation call duration and the source’s percentile summaries. It records no transcript, URL, page text or parameter values.

`LatencyTrace` starts at the first transcript fragment, not speech onset. The Gemini Live event adapter exposes no server VAD-end or final-transcript marker here, so end-of-speech→transcript and first-partial timing cannot be separated. Tool IDs/replay refusals and provider usage are not logged as correlated per-call records. The rolling p50/p95/p99/max summaries overlap between log events; use the per-turn monotonic stage map for independent samples. Cancellation log duration ends when the app queues/requests cancellation, not when the extension acknowledges or stops its active action.

Overhead on this host: `LatencyTrace.reportLine()` with 500-sample rolling windows p50 **0.119 ms**, p95 **0.123 ms**, p99 **0.137 ms**, max **0.526 ms** (2,000 calls). Collector parse-only p50 **0.0069 ms**, p95 **0.0090 ms**, p99 **0.0144 ms** (10,000 synthetic records); parse+JSON serialization+write/flush p50 **0.0174 ms**, p95 **0.0216 ms**, p99 **0.0282 ms** (5,000 synthetic records). No Unified Log session was opened for this measurement.

### Earlier-commit comparison

The production components introduced at `bcf9454` have no equivalent implementation in earlier reachable Beta 3 commits. `a661c18` did not change the matcher/context/arbiter implementation relative to `bcf9454`; there is no source-level before/after performance baseline for those components. Improvements in this audit are compared against the accepted current-source baseline and the focused pre-fix samples above. No timing superiority claim against another product or commit is made.

### Manual acceptance protocol for the next authorized session

Use a personally owned or explicitly authorized unmanaged Mac, an isolated browser profile and disposable pages. Avoid purchases, credentials and real form submission. Use no provider request unless it is within a confirmed no-cost allowance; otherwise skip model-dependent cases.

1. Record app/build, device/OS, browser, language and voice settings. Start the local collector before an authorized Preview session; preserve the generated JSONL privately.
2. Run 20 English, Tamil, Tanglish and Hindi spoken commands each, including incomplete pauses, ambiguous phrases, mid-sentence corrections, compound commands and contextual “third one/next one” follow-ups. Compare transcript and executed action; count false reflex executions separately from ASR errors.
3. Run 20 each of browser navigation, search, product/variant selection, playback, dynamic/custom control and single-target tab tasks. Verify page URL/state and selected item independently; record unnecessary tabs, wrong targets, clarifications and false-success reports.
4. Run 10 multi-step disposable tasks with one injected recoverable failure each. Verify task completion from independent state, then repeat with cancellation during observation and during an active page action. Do not count caller-continuation cancellation as worker cancellation; confirm whether an action completed after stop.
5. Measure end-of-speech only if the client can capture a trustworthy VAD/EOS event. Otherwise report first-transcript→dispatch and action→verification separately and mark voice-onset latency unavailable. Do not substitute silence timers for end-of-speech.
6. Keep the integrated browser visible for a 10-minute session; observe scrolling, typing and tab switches while context updates occur. Record missed frames, UI hitches, CPU/RSS trend, and the longest UI-thread work sample. Run the same set with visual awareness off/on if enabled.
7. Publish sample counts and failures with p50/p95/p99/max for each stage. Mark unavailable provider or audio cases NOT TESTED; do not infer full-pipeline performance from the isolated baseline.

Audit artifacts: `commercial/docs/evidence/beta3-intelligence-audit-before.json`, `beta3-intelligence-audit-after.json`, `beta3-memory-match-before.json`, `beta3-memory-match-after.json`, `beta3-memory-context-before.json`, `beta3-memory-context-after.json`, `beta3-cancel-retention-before.json`, `beta3-cancel-retention-after.json`, and `commercial/docs/evidence/telemetry-collector-overhead.json`.

The release Preview executable and benchmark target compiled with the source-only changes. Neither was launched; the accepted Beta 3 baseline DMG was not rebuilt. A standalone checklist is in `commercial/docs/BETA3_MANUAL_ACCEPTANCE.md`.
