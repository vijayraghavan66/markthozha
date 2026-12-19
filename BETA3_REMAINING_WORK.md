# Beta 3 remaining work (baseline d536ad2)

Status key: DONE = source + build/tests. PENDING = not started. Nothing here is runtime-verified; runtime acceptance happens in the authorized VM.

## Voice
- [x] Unified `VoicePhase`, `VoiceOrb`, status line, island wing (153aad7)
- [x] `interrupted` phase driven by real barge-in (d536ad2)
- [ ] Real browser/native execution progress in the voice UI (PENDING)
- [ ] Main-window <-> floating-island transition (PENDING)
- [ ] Microphone-permission and provider error recovery beyond Retry (PENDING)
- [ ] Dedicated cinematic voice view (PENDING)

## Browser
- [ ] Advanced interactions and recovery (PENDING)
- [x] Tab insert/reorder animation (02daad8)
- [ ] Passkey/autofill: EXTERNALLY BLOCKED (Apple docs unreachable; no workaround)

## UI
- [ ] Cinematic onboarding (PENDING)
- [ ] App-wide design system, typography, spacing (PENDING)
- [ ] Loading/empty/error components wired into screens (partial)

## Integration / release
- [ ] AppModel handler tests: blocked until handler logic moves into ThozhaCore (partial: finishBrowserCall)
- [ ] Feature matrix (PENDING)
- [ ] Full regression suite (PENDING, run at end)
- [ ] Credential-file audit (PENDING, run at end)
- [ ] Final Desktop DMG (PENDING; current DMG is from 153aad7)

## Codex integration
- [x] Path-proof fix 9251bbe applied as source patch (absolute, ~, $HOME, quoted, Desktop/Documents/Downloads destinations; confinement via SharedCore; Rust validator; extension test counting). Swift 659 / Rust 28 / ext 38+4 / runtime 45 pass. Runtime-verified: only by Codex in VM, not here.

## Session after 51e5f68 (source + unit tests only; not runtime-verified)
- [x] Checkpoint preservation + postcondition-gated retry policy (`ObjectiveRecovery.swift`); rate-limit checkpoints now keep content-free step history, never auto-replayed unless zero steps
- [x] Voice recovery plan + honest task progress/controls model (`VoiceRecoveryPlan.swift`) — NOT yet wired into SwiftUI views
- [ ] Wiring `ObjectiveRecoveryPolicy.decide` into the live resume path, cinematic voice view, island handoff, design system, onboarding, accessibility: STILL PENDING
- Swift 682 / Rust 28 / ext 38+4 / runtime 45 pass.

## Six-workstream scope (baseline 2e4e6ad) — all PENDING, none started
1. Universal computer control (Observe→Understand→Plan→Execute→Verify→Recover on the existing Rust core + Swift adapters): PENDING
2. Automatic error recovery (bounded, checkpointed, no replay of uncertain side effects; wire into BrowserToolLifecycle / Supervisor / objective runner): PENDING
3. Cinematic Gemini Live view (dedicated view, mic-permission + provider recovery, window<->island handoff): PENDING
4. Floating island redesign (12 coordinated states, single shared voice session): PENDING
5. App-wide design system (tokens, Home/Conversation/Memory/Settings/Search/Notifications): PENDING
6. Cinematic single-screen onboarding (resume, detection, no mandatory Ollama): PENDING
Blocked: passkeys/autofill (Apple docs unreachable). Runtime verification: pending VM (Codex).
Final DMG from 2e4e6ad is current; no newer build exists.

## Session after ed3146a (source + automated tests; NOT runtime-verified)
- [x] `ComputerResume.prepare`: fresh AX observation → `ObjectiveRecoveryPolicy.decide` → step-count-guarded atomic claim; used by `AppModel.resumeRateLimitedComputerTask` (task_control resume + Activity resume). Uncertain steps with checkable postconditions are now preserved as resumable; review outcome marks task unverified, non-resumable.
- [x] `VoiceRecoveryPlan` wired: `AppModel.voiceRecovery` + `performVoiceRecovery`; quota/auth/permission closures stop reconnect loop; window status line and island show plan action button.
- [x] `VoiceTaskProgress.primary` + `TaskControlStrip` (pause/resume/stop/approve/deny → real handlers) in main conversation and island.
- [ ] STILL PENDING: cinematic voice view, island morph redesign, app-wide design system, cinematic onboarding, browser passkey investigation, perf measurement (needs VM GUI).

## Session 2026-12-18 (consolidation + intelligence)
- [x] Merged Codex VM track `9bd159c` (Gemini unavailable-model recovery) with Claude track `dbb3d9c`; merge commit has no foreign/compromised history (bundle shares base `86d87c8`).
- [x] Provider-independent planning: `PlanningFailoverProvider` (Gemini → explicit API fallback → signed-in Codex CLI via `codex exec`), bounded, cancel-aware, no switch on budget/malformed/4xx. Wired into `AppModel.provider`; availability check honours the chain so a Gemini 429 cooldown no longer blocks tasks Codex can plan.
- [x] Stale-target recovery in `ObjectiveEngine`: one fresh re-observation + semantic re-resolve before failing press/click/scroll (diagnostic `stale_target_recovered`).
- [ ] OCR fallback is present only in Beta2 `NativeStepExecutor` (thin AX trees); not yet feeding `ObjectiveEngine` observations.
- [ ] Remaining: memory retention/deletion UI, per-agent workspace isolation, UI redesign/onboarding/island morph, browser passkeys, 100-task benchmark (VM only), Developer ID signing/notarization (no membership; "Thozha Development Local" absent on this Mac).

## Session update (e7cf865+)
- DONE: Memory retention window (persisted, purges on launch), ranked search incl. history, delete-all, credential-like text forced local-only (MemoryRetentionTests).
- DONE: On-device Apple Vision OCR grounding in the production visual click path, tried before Gemini; works with no key or during a Gemini 429; no pixels sent when OCR matches (OCRGroundingTests for matching; capture path untested at runtime).
- DONE: 100-task acceptance harness `commercial/acceptance/` (independent verifiers, false-success accounting, MDM guard); self-test in run_all_tests.
- OUTSTANDING (separate): Codex patches 9bd159c..c31d986 (scrub config/certs before import); live acceptance on an authorized Mac.
- NOT STARTED: per-agent browser/coding workspaces, voice latency instrumentation, UI redesign/island morph/onboarding, browser passkeys.

## Onboarding completion (this checkpoint)
- DONE (code + unit tests): spoken activation greeting (`ActivationGreeting`, `AppModel.speakActivationGreeting`): Gemini Live only when Live audio was verified; on-device synthesis for offline / unverified / failed Live (one fallback, no double speech); silent when voice off or no speaker.
- DONE: one-step Gemini connect (`QuickGeminiConnect`): opens AI Studio, offers a copied key of Gemini shape, saves to Keychain, clears it from the clipboard; manual entry kept.
- DONE: permissions redesign (`OnboardingPermissions`, `PermissionPlan`): required vs optional by chosen capabilities, live TCC refresh, denied → System Settings.
- DONE: interactive sound check (`AudioCheckCard`): real mic meter orb with local verification, speaker tone with Heard/No confirmation; device settings moved into a disclosure.
- LIVE ACCEPTANCE PENDING (authorized Mac only): greeting audio on both channels, clipboard pickup, TCC flows, frame pacing.

## Meeting Intelligence (added at post-f074fa1 milestone)
- DONE (source + unit tests): consent-gated MeetingStore, on-device-only transcription (MeetingRecorder,
  requiresOnDeviceRecognition), local decision/action-item extraction with secret redaction, crash-safe
  (reload never resumes capture), approve-before-delegate, local-only memory save, delete/delete-all, Meetings pane.
- NOT DONE: joining calls as a participant (Zoom/Meet/Teams bot APIs need per-platform OAuth apps and,
  for Meet/Teams, org admin approval); capturing remote participants' audio (needs ScreenCaptureKit
  system-audio capture + Screen Recording permission); speaker diarization; LLM summaries (deliberately local).
- LIVE ACCEPTANCE: required on an authorized Mac (microphone + speech recognition).

## Checkpoint 4c4753b+ (Meeting Intelligence phase 2)
Done (source + unit tests, not live-verified):
- System-audio capture of remote participants via ScreenCaptureKit, opt-in per meeting ("Include call audio"), Screen Recording permission required, Thozha's own audio excluded, on-device transcription only.
- Source-based speaker attribution ("Me" = microphone, "Others" = system audio). Not voice biometrics; individual remote speakers are not separated.
- Calendar (EventKit, read-only, full-access requested on demand): current event title, attendees, HTTPS call links for Zoom/Meet/Teams/Webex with exact host matching. "Join call" opens the meeting's own app; Thozha does not join as a bot.
- Summaries include attendees and talk share.
Still open: per-person diarization, LLM summaries (opt-in), bot participation (needs per-vendor app registration), core execution/voice/agent/UI workstreams, Codex patches 9bd159c..c31d986, live acceptance on authorized Mac.

## Checkpoint cc4aaac (recovered after lost chat)
- DONE (source + 4 unit tests): `ObservationRetry` (bounded AX observation retry, cancel-aware) and no-progress self-correction hint before the loop-detector hard stop, both in the production `ObjectiveEngine` loop. Swift 740/740. DMG + bundle built from cc4aaac.

## Parallel agent workspaces (DONE in this commit; source + production-path tests, NOT runtime-verified)
- [x] Supervisor dependency graph (`after` per sub-task, `AgentPlanGraph`): independent agents run concurrently in waves (TaskGroup); verification waits for all; legacy checkpoints/plans stay sequential.
- [x] Private per-agent workspace `<ws>/agents/<n>-<role>`; `AgentWorkspaces.merge` into shared folder: dependents may update their dependency's file, unrelated agents cannot overwrite (conflict event, private copy kept).
- [x] Global `AgentSlots` limiter (live memory/thermal recommendation, cap 4) shared by all concurrent supervisors.
- [x] `AgentCallRegistry`: Cancel (AppModel.cancel) stops in-flight provider calls immediately; late output never published.
- [x] Dependency-scoped, redacted, untrusted-fenced result sharing between agents.
- [x] Resume runs only unfinished agents (`done` set in checkpoint).
- [x] Activity pane: running-in-parallel count, per-agent activity dot, "after #n", workspace, conflict notice.
- Tests: `ParallelAgentsTests` (8). Swift 748 / Rust 28 / ext 38+4 / runtime 45 / harness / Python 107 modules — all pass.

## Session after 753a748 — parallel intelligence + Ghost Mode (source + scripted tests; NOT runtime-verified)
- [x] Concurrent browser agents: `BrowserAI.Run` per agent (own hidden non-persistent agent tab = separate WebKit data store/process, own checkpoint file `agent-checkpoint-<id>.json`, log, cancellation). Limit = `BackgroundWorkload.browserAgentLimit` (≤3, memory/thermal-aware). `cancel(taskID:)` from Activity stops only that run. Restart: each per-run checkpoint resurfaces in turn.
- [x] Isolated coding workspaces: `CodingWorktree` — writing tasks in Git projects run in their own `git worktree` on `thozha/<task>`; after verification `done` → fast-forward only onto a clean, unmoved checkout; otherwise kept on branch (never force-merged). Non-Git projects keep serialized `WorkspaceLocks`. Wired via `CodingAgent.worktreesRoot` (AppModel `makeCodingAgent`).
- [x] Individual agent pause/resume/cancel: `Supervisor.pauseAgent/resumeAgent/cancelAgent`; in-flight call interrupted, paused step re-runs on resume (reply discarded), cancelled agent skipped + dependents skipped (`propagateSkips`), never marked done; parent result discloses skipped agents. Outcomes now applied as each agent finishes (no wave barrier on publishing). Wired into `AppModel.pause/resume/cancel` and Activity per-agent buttons.
- [x] Provider back-pressure: `AgentSlots.throttle` after a 429; rate-limited agent retries once (bounded); browser agents share the throttle.
- [x] Ghost Mode: `GhostMode.decide` (browser/coding/research/document only; any native surface → `needs_foreground`). `AppModel.startGhost` routes to hidden browser run / coding / ghost supervisor (checkpoint `ghost: true`); never takes the desktop input lease.
- [x] Voice: `task_control` gains `agents` (per-agent state from records), `ghost`, `foreground`/`background` (show/hide a browser agent's tab); pause/resume/cancel accept an individual agent id.
- Tests: Swift 758/758 (10 new `AgentControlTests`, real Supervisor/TaskStore/git).

## RESUME HERE — next
### Session after ad9d1a3 (five untouched workstreams)
- [x] A Perception: `OCRAugmentedEnvironment` (ThozhaCore) wraps the production `AXEnvironment` in `AppModel.makeEngine`; sparse/truncated AX trees get on-device Vision OCR text (`ocrtext`) as planner context. OCR text is excluded from facts, so it can never prove a postcondition; OCR elements cannot be pressed via AX (visual grounding path handles them). Tests: `OCRPerceptionTests` (5, includes production engine run).
- [x] B Design system: type scale, 4-pt spacing, `T.morph` in `Design.swift`; 79 ad-hoc font sizes across all main surfaces replaced by tokens (Island/VoiceOrb keep geometry-specific sizes). Light appearance NOT done (app forces dark).
- [x] C Island: morph spring on expand/width; per-agent rows (up to 3) with individual pause/resume/stop/approve; AgentGlyph moved from per-frame TimelineView to render-server repeat animation.
- [x] D Voice: real-transition spoken progress (`ProgressAnnouncer`: approval/paused/resumed, baseline on first snapshot, once each, queued behind user speech, never final results); measured latency rolling p50/p95 (`LatencyStats`) shown in voice diagnostics.
- [x] E Performance: per-surface frame pacing (main, browser, island) with 120 Hz preferred range and hitch count (`FramePacingSummary`); still env-gated `THOZHA_FRAME_PACING=1`; no measurements taken on this managed Mac.
- [x] Browser auth: user-initiated hand-off of https pages to the default browser for passkeys/iCloud Keychain. In-app WebKit passkeys/autofill remain blocked (associated-domains entitlement + Developer ID).
- [x] Light/dark appearance: `T` colour tokens now resolve dynamically per effective appearance; forced dark scheme removed (build verified; 60 hard-coded `.white` usages in views still need visual audit; island should stay dark). Not visually verified.
- [ ] Next: island idle/notification polish; barge-in latency tuning needs runtime; live benchmark.
- [ ] Live acceptance on an authorized Mac (concurrent browser agents, worktree integration with a real Codex run, voice `agents`/`ghost`); Codex patches 9bd159c..c31d986 still missing.
- [x] Browser agent per-run pause/resume (`BrowserAI.setPaused`; decisions made while paused are discarded and the page re-observed) wired into `AppModel.pause/resume` (session after ca04395).
- [x] Supervisor dynamic replanning: a failed agent is revised once by the planner using the failure as evidence (never for rate limits, never unchanged); unrecoverable failures skip only dependents, independent agents finish and keep results, objective reported failed with counts (`AgentReplanTests`).
- [x] Pointer-helper stale cache fixed permanently: `build_preview.sh` fingerprints the resolved pointer source set and clears only that cache on change.
- [ ] NOT DONE this session (still pending): perception/OCR improvements in ObjectiveEngine, voice latency work, main-UI redesign, island morph, frame-pacing instrumentation, passkeys/autofill (Apple platform: requires associated-domains entitlement + Developer ID — blocked), live 100-task benchmark (managed Mac).
- [ ] Native desktop remains serialized by the input lease — no isolation claimed.

## Session after 62e82d1 (source + automated tests; NOT live-verified)
- [x] Voice: local barge-in `BargeInDetector` (ThozhaCore) on the realtime capture path — ducks playback to 12% after 120 ms of sustained speech above ambient gate and learned AEC echo residue; server `interrupted` remains authoritative (flush), auto-restore after 1.2 s without confirmation. Counter `localBargeIns` in voice stats. Tap buffer 1600 → 960 frames (lower capture latency). Level meters: fast-attack/slow-release, no per-tick Task hop. Tests: `BargeInDetectorTests` (5). Latency improvement NOT measured (needs live mic, managed Mac).
- [x] UI: `glassSurface` (native material, rim, shadow, Reduce Transparency fallback), grouped sidebar with vibrancy + sliding `NavRow` pill, `HeaderChip`s, redesigned welcome (live orb, rounded display type, prompt starters that only fill the composer), glass composer, elevated cards app-wide (via `card()`).
- [x] Island: 5-bar voice visual distinguishing listening (mic) vs speaking (playback) from real levels; ThinkingDots moved off per-frame TimelineView to render-server animations.
- Regression: Swift 774/774, Rust 28, ext 38+4, runtime 45, harness self-test — PASS.
## Session after 3db417f (source + automated tests; NOT live-verified)
- [x] A: `InteractionStrategy` dynamic method selection — on a press/click failure that proves non-delivery (expired/changed AX ref, activation timeout, rejected), the engine re-observes and tries a fresh AX rebind, then the unique enabled same-named menu command; each once, policy re-checked; never after a possibly-delivered error. `OutcomeVerifier` (AX-only structural evidence; OCR changes ignored; Thozha-frontmost/unexpected quit = contradiction) now drives post-action effect verification. Tests: `InteractionStrategyTests` (6, incl. 2 production-engine runs).
- [x] B: `BrowserAgentRecovery` core used by `BrowserAI.runAgent` (paused/cancel decision discard, checkpoint skip of consequential repeats, stall tracker reset after resume). Tests: `BrowserAgentRecoveryTests` (6). Browser Intelligence panel shows every concurrent run as a card with individual Pause/Resume/Stop/Watch and step log.
- [x] D: Page redesign — `PageScaffold`/`PageCanvas`/`GlassRow`/`StatTile`/`GlassSearchField`; Activity (stats, glass task list, card agents, timeline), Memory (stats, segmented filter, card records), Settings (grouped icon nav with shared sliding pill, glass content panel), new Projects page (real projects root + authorized folders, off-main scan), Browser (glass suggestions, focused address rim, run cards).
- [x] E: Island contextual notice cards (`IslandNoticeQueue`, tested: dedupe/supersede, priority, idle rules — none over expanded island, outcomes wait while user speaks, completions suppressed when app frontmost, approvals sticky) with in-card Approve once/Deny through the same gate, Review → Activity, one-shot completion ring; morphs island to card size; no polling (single expiry wake-up). Tests: `IslandNoticeTests` (5).
- [x] F: meter timer adaptive 30 Hz ↔ 10 Hz in silence with tolerance (`ResourcePolicy.MeterCadence`); WebKit hidden-tab suspension driven by memory-pressure source + thermal + Low Power (`tabIdleThreshold`), agent tabs exempt; VoiceOrb ambient pulse moved off a 30 Hz TimelineView to render-server animation. Tests: `ResourcePolicyTests` (3). No measurements taken.
- [x] Security & privacy audit: `commercial/docs/BETA3_SECURITY_PRIVACY_AUDIT.md`.
- Regression: Swift 794/794, Rust 28, ext 38+4, runtime 45, harness self-test, Python 107 modules 0 failures — PASS.

## Session after 0db3107 — autonomous self-correction (source + automated tests; NOT live-verified)
- [x] `SelfCorrection.swift`: `FailureDiagnoser` (12 kinds from dispatch errors + fresh observation), `RecoveryMemory` (bounded, sanitized, persisted in checkpoint), `RecoveryBudget`, `PlanRevisionCheck`, `OutcomeAssessor` (5-way, UI + file evidence).
- [x] Wired into `ObjectiveEngine.run`: focus-anchor refocus, per-round diagnosis, evidence-fed planner context, revision rejection, visual targeting chained after rebind/menu, late-plan and post-dispatch cancellation, contradiction/error-dialog detection.
- [x] AppModel persists recovery memory as checkpoint; resume seeds the engine with it.
- [x] `SelfCorrectionIntegrationTests` (20). Doc: `commercial/docs/BETA3_SELF_CORRECTION.md`.

### RESUME HERE
- Remaining: live benchmark (authorized Mac only); visual verification of light mode + new pages; perf measurements (frame pacing env-gated); passkeys (entitlement-blocked); Codex patches unavailable; visual-grounding fallback for non-delivered presses is still the engine's existing path (not chained after menu).
- Release: `commercial/tools/build_preview.sh --build-only`, then DMG + bundle to Desktop.

## Session after 74974b8 — universal computer intelligence, increment 1 (source + automated tests; NOT live-verified)
- [x] Unified perception: `ComputerPerception.swift` — `PerceptionSnapshot` (AX/OCR/menu/dialog/document provenance, confidence, generation, freshness; OCR never actionable), `PerceptionCache` (invalidated after every dispatched action and on focus change; stale snapshots are never returned as current), redacted/bounded untrusted-fenced planner context, visible-error and loading detection. Engine updates the cache each planning round (`ObjectiveEngine.perception`), wired in `AppModel.makeEngine`.
- [x] Context references: `ContextReference.resolve` ("this error", "that file", "move this…") from fresh snapshot + verified recent files; stale view or multiple errors → clarification, never a guess. NOT yet wired into voice/intent routing.
- [x] Capability discovery: `ComputerCapabilities.swift` — live TCC (Accessibility, Screen Recording) + configured provider; per-app methods learned from observations (menus present, sparse AX) and failures; planner told which methods exist; visual not offered without Screen Recording; never claims an app that is not installed.
- [x] Permission failures on the production engine path: missing Accessibility stops before any observation/provider call/action with an actionable explanation (permission diagnosis recorded); `ObservationRetry` no longer retries `accessibilityDenied`.
- [x] Unified file evidence: `FileEvidence.swift` — `FileEvidenceVerifier` (exists/absent/exact/contains/excludes/suffix, written-during-task, unchanged-bytes contradiction, content-free audit notes, `effectAlreadyPresent` duplicate guard). NOT yet replacing `fileWrittenForRun` inside the engine (behaviour-preserving; next integration step).
- [x] Teach Once: `TeachOnce.swift` `DemonstrationSession` — explicit start/stop, named apps only, password managers refused, secure/credential-like values dropped, 15-min auto-expiry, 40-step cap, semantic steps (no coordinates), typed values → `{param}`, window changes → verification expectations, lands as proposed skill needing approval. `AppModel+TeachOnce.swift` 1 Hz AX driver only while recording. Multi-app demonstrations refused honestly. NOT yet exposed in Skills UI / voice tool.
- [x] Benchmark: +20 `universal` tasks (now 120; core 100 unchanged and scored separately). Live run NOT performed (managed Mac; harness refuses).
- Tests: `UniversalComputerIntelligenceTests` (10; 3 through `ObjectiveEngine.run`). Regression: Swift 824/824, Rust 28, ext 38+4, runtime 45, harness self-test — PASS.
- Browser God Mode worktree untouched; no shared interface changed (new engine properties are optional, default nil).

### RESUME HERE (universal intelligence)
1. Route deictic utterances through `ContextReference` in AppModel intent handling; expose Teach Once start/stop as a voice tool + Skills button.
2. Replace engine `fileWrittenForRun` internals with `FileEvidenceVerifier` and use `effectAlreadyPresent` before retrying uncertain save steps.
3. Feed `ComputerCapabilityRegistry.markUnavailable` from method-fallback rejections; installed-apps list from `ApplicationTargetResolver`.
4. Recovery-bundle verification (`git bundle verify`) as part of release step; live 120-task benchmark on an authorized Mac; perf measurements.

### PAUSED — universal intelligence workstream (deprioritized for AI-native browser)
State: stopped at `8b424a8` (last full regression green: Swift 824/824, Rust 28, extension 38+4, runtime 45, benchmark self-test). No code after that commit.
Open gaps, in priority order when resumed:
1. Deictic routing ("this/that/here/previous window") into Gemini Live + text router via `ContextReference`; needs focus-history ring for "previous window".
2. `FileEvidenceVerifier` replacing engine file checks; `effectAlreadyPresent` gate before retrying uncertain saves.
3. Method-failure → `ComputerCapabilityRegistry.markUnavailable` learning loop.
4. Generalized dialogs / Save-Open sheets / file pickers, drag-and-drop, custom controls, multi-display + fullscreen geometry.
5. Visual grounding: spatial relations, icon-only controls, unfamiliar-app exploration.
6. Teach Once end-to-end: voice tool, Skills UI (review/edit/delete/run), parameterized execution, multi-app demos, verification.
7. Multi-app workflows and verified browser → native → Codex handoffs (coordinate with browser workstream interfaces).
8. User takeover detection, pause/resume, environment-change re-observation and resumption.
9. Configurable proactive suggestions; workspace continuity + retention UI.
10. Perf measurement (AX/OCR latency, CPU, memory) and adaptive budgets.
11. Production-path integration tests, security audit refresh, live acceptance on an authorized (non-managed) Mac. Canonical DMG only after browser integration.

## Production intelligence upgrade (source-level) — see commercial/docs/BETA3_PRODUCTION_INTELLIGENCE.md
- DONE (unit): off-main ContextPipeline with versioned docs, stale rejection, coalescing, backpressure; async resolve.
- DONE (unit): cancellation protocol v2 (control lane, commit boundaries, explicit states, truthful reports).
- DONE (unit): confidence-aware multilingual reflex (underspecified/corrections/compound); generation-scoped preparation.
- OPEN: live Chrome/WebKit/audio validation; Codex benchmark rerun; speechEnd + extension ack telemetry logging;
  WKWebView in-process path still uses liveCancelRegistry, not protocol v2.

## Readiness round 2 (see commercial/docs/BETA3_READINESS_ROUND2.md)
- DONE (unit): WKWebView voice actions use the broker's cancellation states via InProcessActionLedger.
- DONE (unit): prepared references consumed on model paraphrase; hit/miss/discard logged.
- DONE (unit): partial-execution reporting for cancelled/blocked autonomous tasks.
- DONE: bounded coding sub-task wait; optional OpenAI onboarding + verified fallback routing; native-messaging peer UID check.
- OPEN: full AppModel review; audio/VAD; live acceptance on an eligible Mac.

## Final stabilization (see commercial/docs/BETA3_FINAL_STABILIZATION.md)
Open: measured prediction accuracy, full provider-controlled E2E tests, live acceptance on an authorized Mac.
