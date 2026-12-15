# Thozha Commercial Progress Ledger

Updated: 14 December 2026 (branch `codex/commercial-integration`)

## Completed in this sprint

1. **Profile contamination & test isolation**:
   - Corrected `~/Library/Application Support/Thozha Preview/setup.json` `"userName"` from `"PasteTest"` back to `"Vijay"` without modifying conversations, memories, credentials, or preferences.
   - Isolated `--selftest` in `main.swift` to always use a temporary `AppPaths` directory (reading credentials read-only from `AppPaths.default()`), preventing any self-test from writing to the user's profile.

2. **Unified structured tool layer & text/voice parity**:
   - Wired `AgentToolSchemas.computer` and `AgentToolSchemas.files`, `ComputerToolService`, `FileToolPolicy`, `AgentToolCallGuard`, and `DesktopInputLock` serialization into both `LiveSession` / `AppModel.onLive` (voice) and `IntentRouter` / `AppModel.dispatch` (text).
   - Fixed `AXEnvironment.app(named:)` to match `.app` bundle names (e.g. `Visual Studio Code` -> `Code`).
   - Fixed `ObservationPolicy.same` to canonicalize `Visual Studio Code` / `Code` / `com.microsoft.vscode` so per-app Control and Share permissions apply consistently.
   - Fixed `ComputerToolService` to check `isCancelled()` at entry, check `ObservationPolicy` pre-observation when an app name is given, and verify `cmd+s` via `documentPath` on-disk modification time.

3. **Signed-app live acceptance (`Thozha Preview.app --selftest delivery`)**:
   - `ax_trusted`: `true`.
   - `calculator`: `verified: true` (`Calculated 408 from the displayed result`, `quit_verified: true`).
   - `finder`: `state: done`, Finder front window confirmed (`windows_count: 2`).
   - `textedit`: `type_status: ok`, `save_status: ok`, `disk_verified: true` (2.18 s).
   - `vscode`: `open_status: ok`, `observe_status: ok`, `windows_count: 1`, `control_denied_when_off: true`, `share_denied_when_off: true`.
   - `files_tool`: `write_ok: true`, `read_ok: true`, `find_ok: true`.
   - `contextual_followup`: `route: computer`, `objective: "close TextEdit"`, `resolved_textedit: true`.
   - `cancellation`: `status: cancelled`, `cancelled_ok: true`.

4. **General-purpose intelligence, entity resolution & reliability (`EntityResolver`, `ObjectiveEngine`, `Reliability`)**:
   - Added general-purpose Unicode/phonetic/fuzzy `EntityResolver` (no hardcoded name tables) wired into `ObjectiveEngine.resolve` (with `near`, `(...)`, `[id:...]`, and strict `el.context` separation), `ModelPlanner` control ranking, and `AXEnvironment.app(named:)` / `installedURL(_:)`.
   - Added `"wait"` action (0.5–5s bounded pause + fresh re-observation) for dynamic/streaming web responses, normalized `role “label”` completion proofs (including colons inside quotes), and extracted `incompleteObjectiveReason` so partial steps (typing into search/composer, selecting a row before closing/sending) cannot return premature `done`.
   - Updated `ProviderHTTP.send` to sleep through short (`<= 10s`) `ProviderHealth.blockedUntil` cooldowns instead of immediately failing on transient RPM bursts.
   - Updated `AppModel.dispatch` so `open_app` with multi-step verbs routes into `ObjectiveEngine` rather than stopping after opening the app.
   - Fixed `provenance_check.py` to only rewrite `SBOM.json` when content changes, eliminating recurring `-dirty` release builds.

5. **Provider rate-limit recovery, Live availability sync, & ambient voice modes (`6d0acf7`)**:
   - Implemented 429 RPM/TPM/daily classification (`ProviderHealth.classify429`), per-model health tracking (`ProviderHealth.healthKey`), compatible Gemini model fallback (`GeminiProvider.compatibleFallbackModels`), and durable `.paused`/`resumable` `ObjectiveCheckpoint` suspension/resumption.
   - Implemented `ListeningMode` (`continuous`, `wakeWord`, `pushToTalk` with `⌘⇧Space`), `AddressedSpeechGate`, immediate `"stay quiet"` / `pause_listening` support, and Live `delegate` planner-availability preflight.
   - See [SESSION-HANDOFF.md](SESSION-HANDOFF.md) for full benchmark, diagnostic, and resume details.

## Remaining blockers (human / external)

1. **Human & physical checks**: Live human spoken English/Tamil/Tanglish voice acceptance with interruptions, physical notch/multi-display visual approval, and Dia extension v0.1.6 reload in the browser UI.
2. **Commercial distribution (Gate B)**: Apple Developer ID signing, notarization, production licensing/payments, and legal/IP clearance.

## Verified reliability follow-up (`9dea4db`)

- Fixed a wake-word bypass: every Live tool call now passes a common deterministic authorization guard before any tool-specific handler. Wake-word actions require the assistant name in that same utterance; PTT actions require the hotkey still be held. `pause_listening` remains a permitted safety stop.
- Fixed quota-resume role mismatch and unsafe replay: a zero-action computer objective is durably claimed and resumed as the same task; any trace steps make the objective review-only/unverified. Duplicate claims are refused.
- Applied per-model Gemini health/fallback consistently to text, streaming, image description and visual grounding; known-cooled models are skipped, fallback remains controlled by the existing same-provider setting.
- Verification: Swift 351/351; extension 34/34 Node + 4/4 fixture; release native host 13/13; manifest and provenance pass (143 Swift files, 0 third-party packages); release-tool tests 12/12. `--selftest sim-reliability` passes 5/5 with zero external requests and zero desktop actions. Real `sim`/`sim-unfamiliar` and human voice testing were not run to preserve quota and avoid unscoped desktop access.
- The clean official Preview+DMG at checkpoint `e1db342` passed bundle audit and mounted-DMG audit; `hdiutil verify` passed. DMG SHA-256: `2b73a5b43e762b58acd65722977f6aeaea5106d53d022b3ced7f7907e5411410`. The installed Preview now runs `e1db342` as PID 13642 with auto-listening disabled; exact `6d0acf7` and `1e12e98` rollback bundles are preserved and audited. Dia v0.1.6 bridge paired/connected and forced reconnect pass; Gemini-planned page action acceptance remains outstanding without using live quota.
- The installed PID remained stable for a 20-sample, 9m32s idle soak; RSS ranged 16,192–32,640 KB. This is bounded idle evidence only, not active-load or multi-day soak.

- Provider-health cooldowns now persist across restart in `provider-health.json`; full Swift 351/351 includes the restart test.

## Customer artifact safety correction — f39c7aa

- A binary scan of the e1db342 package found SwiftPM embedding the absolute development workspace path in both executables. The official build pipeline now runs `strip -S` on the copied app and Pointer binaries before signing; the independent bundle auditor rejects `/Users/<name>/` or `/home/<name>/` paths. Release-tool suite: 12/12.
- f39c7aa DMG scan: 6 packaged files; zero embedded home paths, zero credential/private-data filenames and zero common API/private-key patterns. `hdiutil verify` passes; mounted bundle signature/provenance audit passes. DMG SHA-256 `93a0da2c5a5fb1fe5092a1eda02f39aaaae542fda1c02c643e4e44abfe090aa4`. The packaged app's isolated offline smoke passed.
- macOS `spctl --assess --type execute` rejects the local-signed app with no Team ID. No Gatekeeper bypass will be suggested; closed-beta distribution to friends is blocked until Developer ID signing/notarization and clean-machine acceptance. Installed f39c7aa (PID 38051, auto-listening disabled) and preserved rollbacks are verified.


## Closed-beta package audit — f39c7aa

- Release artifacts now strip SwiftPM debug sections before codesigning; the independent auditor detects absolute user-home paths. The e1db342 DMG had leaked build/source paths, so it is superseded and its rollback is not a distribution artifact.
- f39c7aa DMG scan: six files; no development paths, credential/private-data filenames or common credential patterns. DMG SHA-256 `93a0da2c5a5fb1fe5092a1eda02f39aaaae542fda1c02c643e4e44abfe090aa4`; mounted bundle audit and `hdiutil verify` pass; packaged offline smoke passes.
- `spctl --assess --type execute` rejects f39c7aa because this is local-signed without a Team ID. No Gatekeeper bypass is advised. Friend distribution remains blocked on Developer ID/notarization and clean-machine onboarding acceptance.

## Closed-beta acceptance preparation — f39c7aa

- Added a customer setup guide with an explicit non-distribution warning until Gatekeeper accepts the notarized candidate. Fresh-profile and denied-permission UI acceptance remain blocked by the current Gatekeeper rejection.
- Setup field persistence (names, voice/style/language, model/fallback, listen mode, auto-listen, trace settings) and mocked Gemini validation (valid/403/429) are covered. Sanitized diagnostic export tests verify private context is omitted.
- Developer ID timestamp mode and `notarize_preview_dmg.sh` are prepared, fail closed without the exact identity/profile, compare the signed app against the mounted DMG, and require notarization acceptance before stapling. Tool tests pass 12/12; no Apple credentials or notarization call.


## Latest clean beta candidate — 08482b2

- Build-time SwiftPM path leak is fixed with `strip -S` before signing; the bundle auditor fails closed on embedded home-directory paths. Current DMG scan and mounted audit pass with zero credential/private-data paths or patterns.
- Current DMG: `commercial/build/Thozha-Preview-0.1.0-08482b2.dmg`, SHA-256 `4415829c95744886906bd80b8561d632bcaa132e557c09f2186161381683f02b`.
- `spctl` rejects this local-signed/no-Team-ID package. Notary preparation now requires a Developer ID identity and a preconfigured notary Keychain profile; the workflow has not been executed without credentials. No Gatekeeper bypass or friend distribution is authorized.

- Latest documentation/package checkpoint `08482b2` was built clean with the path-stripping/audit pipeline; DMG is hashed and mounted content scan passed. `spctl` still rejects it, so friends must not install it until Developer ID/notarization and clean-machine acceptance are complete.


## Freebuff correction cycle — 15 December 2026 (working tree after 9fcf2dd)

- Implemented turn-scoped PTT authorization that survives key-up, stable wake transcript authorization across multiple tool calls, multilingual/mode-aware pause gating, and corresponding synthetic regressions.
- Tightened native computer result checks so typing must change the addressed control and accepted AXPress never triggers a second pointer click. Numeric result facts now require exact numeric token boundaries. A wait re-observes and continues the same valid plan batch.
- Added FIFO-bounded live tool-call deduplication; a duplicate remains suppressed until its ID is evicted rather than clearing the entire set. Failed text routing clears partial streamed UI content.
- Moved execution-trace writes off the caller thread onto the existing ordered serial queue; preserved eventual persistence and added regression coverage. User-facing task text now uses credential-only redaction while diagnostic exports retain broader sanitization.
- Rate-limit advice now derives candidate providers/models and fallback behavior from the actual `ModelPlanner`/`TieredPlanner`; text execution and voice delegate preflight share the same provider-aware check. A no-network synthetic test covers configured-model cooldown and fallback off/on.
- VoiceEngine now prepares the connected output graph before applying configured output/input AudioUnits. The full suite passes after the source-order correction; actual non-default device startup still requires hardware acceptance and was not attempted.
- Verification: full Swift suite **367/367**; targeted voice/agent/verification/planner tests **66/66**; planner/cooldown **14/14**; execution diagnostics **6/6**. The first attempted suite found a duplicate test declaration and the first trace test had a test-only ISO-8601 decoder issue; both were corrected. Runtime `sim-reliability` **6/6**, zero provider requests and zero desktop actions. No browser code changed in this batch; prior extension evidence is 34/34 Node and 4/4 fixture.
- The exact Dia host manifest is restored. Real provider page actions remain blocked by the no-paid-use rule and unknown billing tier; microphone and visual acceptance remain human/device gates. No DMG created.


## Observation, privacy and acceptance corrections — 15 December 2026 (working tree after 27390ea)

- Observation facts now use a lock-protected per-value cache invalidated on relevant mutations. The new 700-control test verifies one fact-index build across repeated checks and protects the original value after a copied observation mutates.
- Native and extension browser privacy policies now parse web hosts, separate host rules from title phrases, and apply user exclusions only to exact domains/subdomains. Lookalike host/title cases and sensitive-site pre-collection blocking are tested.
- Routed stream failure uses a shared AppModel handler; the installed-app self-test injects an artificial 429 after a partial reply and confirms the partial stream is cleared without any request.
- Audio playback graph preparation is verified on an available non-default output using playback-only, with zero audio buffers and no microphone capture. Full duplex remains a human acceptance gate.
- Verification after the complete correction batch: Swift 370/370, extension 35/35 Node + 4/4 local fixture, Manifest V3 structural validation. Stream-failure, reliability simulation 6/6, and non-default audio-output injection pass with zero provider requests.
- Installed app is still 27390ea while this source batch awaits commit/build/install. No DMG or live Gemini generation.


## Installed privacy/audio/observation correction — 255e972 (15 December 2026)

- The 255e972 candidate is installed and running as PID 790 with auto-listening disabled; exact 27390ea rollback is preserved. Both bundle audits pass. Main/Pointer SHA-256: a67bf3fc025b7199e07e72700b1f16d494b03a504a9e3ec93afaac04946449fe / 78fad63bf3ccfe190a75e92ac2881f97a7e22fd50ccfa44bf909609463990732.
- Full Swift **370/370**, browser extension **35/35 Node + 4/4 fixture**, and Manifest V3 validation pass. Installed offline smoke confirms conversation/task reload and bundled Pointer. Stream-failure cleanup, reliability simulation **6/6**, and silent non-default output setup pass with zero provider calls.
- Native and extension sensitive-domain policies now share parsed-host boundary semantics and separate title rules. Observation fact caching and AppModel stream failure cleanup have direct regression evidence.
- No real Gemini inference was requested, microphone was not opened, and no DMG was created. Remaining gates are the ones listed in the current checkpoint and issue register.


## AX interleave verification — repository checkpoint 2f71aff

- Added a test using isolated Accessibility reference caches to interleave two observation maps. The stale ID returns nil after replacement; current ID is resolved only for its bound PID. Existing input-lock tests cover exclusive ownership/wait/cancellation. No physical AX event was sent.
- Full Swift suite is now **371/371**; the browser/manifest suites remain **35/35 Node + 4/4 fixture** and valid. This checkpoint only adds test and audit-state updates; installed app source stays 255e972.


## Head refresh — eab1a59

- Repository head eab1a59 contains only evidence/status updates after the 2f71aff test commit; installed executable remains source 255e972. Full Swift suite 371/371, browser 35/35 Node + 4/4 fixture, manifest validation passes.
- Closed audit classification: PRIV-001's shared memory is an explicit UI setting, with local-only provider exclusion tests; AUD-15 interleaving was simulated and stale IDs fail closed under the existing lock ownership model. No real concurrent app actions were issued.
- Remaining acceptance is external or requires a scoped authorized fixture: paid-safe Gemini page tasks, visual grounding/Screen Recording, full-duplex human voice, notarization.


## Current checkpoint — 8a8ebd5

- Installed/running Preview source is 255e972; repository head 8a8ebd5 adds audit reconciliation only. Rollback 27390ea is preserved.
- Swift 371/371; extension 35/35 Node + 4/4 fixture. No new DMG.
- Remaining work is not a test-count gap: multi-step visual fallback, no-charge live Gemini/browser acceptance, human full-duplex voice, and Developer ID notarization remain open.


## Visual recovery installed — a3bab27 (15 December 2026)

- Multi-step ObjectiveEngine now invokes an optional app-provided visual recovery only after Accessibility misses a press/click target. The Preview reuses the single-control Gemini locator, captures only the app window, checks user target authorization and sensitive browser state before capture, applies existing consequential approval, validates hit-test/window freshness, caps recovery at three per objective, and requires a fresh postcondition. A dispatched but unverified action is terminal; cancellation does not replay it.
- Synthetic tests verify recovery success with proof, no-replay without proof, approval denial, cancellation after dispatch and per-objective cap. No screenshot or provider request was sent.
- Installed a3bab27; audit passes, main/Pointer hashes 8c555315eff05c13e0e33d337b065532664f329a509106e6747211773c9b69bb / c841cbcb10e3b4dc72013eb0f6894d90591a17f8cff3c2986899d207c0de598d. Rollback 255e972 preserved. Full Swift 376/376, extension 35/35 Node + 4/4 fixture.
- Permission probe reports Screen Recording granted, Accessibility trusted, microphone not authorized; it made no capture, prompt or provider request. Real visual and Gemini browser acceptance remain pending no-charge eligibility.


## Diagnostics export and Firefox boundary — working tree after `187a1ad`

- A detailed local-trace privacy regression now places arbitrary personal text in an explicitly captured objective, target window and event detail, then verifies the sanitized support export excludes it. Settings distinguishes local opt-in capture from export behavior. Focused diagnostics **7/7**; full Swift **377/377**.
- The isolated native Firefox fixture on Firefox 161 verified its temporary profile and sole-process boundary but encountered first-run Terms of Use. The harness now safely reports `skipped`, records no user consent, sends no provider request, and cleans the disposable profile.
- No browser-extension source changed; latest browser evidence remains **35/35 Node + 4/4 local fixture** and Manifest V3 validation.
- Candidate build/audit after these changes is pending. Installed Preview is `38d07e0` and was not running; no install/DMG was made. Do not distribute the locally signed build.


## ComputerToolService wait cancellation — working tree after `84a664b`

- T-02 review exposed a real cancellation defect: native `computer.wait` slept to completion and reported success even if cancellation arrived after start.
- Fixed the service to poll in bounded 100 ms intervals and stop on the task cancellation signal or Swift task cancellation. A direct `ComputerToolService.execute` regression returns `cancelled` in 111 ms. `AgentToolsTests` **15/15**; full Swift **378/378**.
- The exact candidate build audited immediately before this fix was `84a664b`; rebuild/audit after committing the correction. Direct click/key/menu/scroll/drag/focus action coverage remains incomplete and is recorded as a non-closed T-02 test gap.


## Guarded ComputerToolService TextEdit harness — working tree after `7e400ea`

- Added a disposable no-provider direct-service self-test for launch, window listing/focus, observe, type, key save, menu save, and quit. It refuses pre-existing TextEdit processes and verifies ownership of exactly one filename-bound window before each tool call.
- The debug harness returned the expected safe skip because TextEdit was already running; it did not read or modify that window. Integrated Swift remains **378/378**. Actual service action results are not claimed; the fixture must be rerun in an idle TextEdit environment.
- The latest audited Preview is `7e400ea` before the new test code. Run the official build-only pipeline and exact-bundle self-tests after committing this harness; keep installation and DMG blocked by the remaining external acceptance gates.


## Candidate verification — `cb5a2ce`

- Official build-only provenance and bundle audit pass. App/Pointer hashes: `bfd7f3803b5f6354fbd0f57b71116491f0b4eb04b9ccdb4601ee162ede61609d` / `1d21b3355129c8b5eac9883ec6dd73a5205f45183dd729e78e3adb97343845af`. Swift **378/378**.
- On the exact candidate, offline smoke passes; permission probe reports AX/screen capture preflights without capture/provider/mic; local visual capture/OCR passes with no image saved. Firefox safe-skips on first-run Terms; direct TextEdit tool fixture safe-skips because TextEdit is already open.
- Repeated temporary-path launch diagnostic `sandbox_extension_issue_file_to_process ... Operation not permitted`; candidate is not app-sandboxed and selftests succeed. Cause remains unattributed.
- Installed bundle remains `38d07e0`; no install/DMG. Live provider inference, human voice, Firefox consent/Safari profile, idle TextEdit runtime actions and Apple signing are still open.

## Installed candidate — `7075f58` (15 December 2026)

- Native save verification is fail-closed; typing preserves exact content and refuses focus outside the observed window; double-click, coordinate drag, sheet detection and fixture cleanup were added with 21 new unit tests.
- Installed `~/Applications/Thozha Preview.app` = `7075f58`, version 0.1.0, local signature, Accessibility granted. Binary hash and evidence in `evidence/native-control-2026-12-15/installed-build.json`.
- Integrated Swift **419/419**. Installed-bundle native matrix passes every step it covers; TextEdit acceptance **3/3**; fixture cleanup closes its windows and restores the TextEdit session.
- No DMG built in this pass, no signing/notarization, no voice or browser acceptance. Rollback `dfc61e1` bundle preserved.

## Microphone granted; live Gemini verified — `09ce5bf` (15 December 2026)

- Bundle identity is unchanged (`com.vijayraghavan.thozha.preview`, local signature, no Team ID); only the CDHash differs from earlier builds, which is why the installed copy had not appeared in the microphone list.
- Repair Setup triggered the real system request; access is now authorized and survived a rebuild. Real capture verified with audible input; no audio persisted or transmitted.
- Added in-app recovery when permission changes while running, plus a `--repair-setup` support entry point. Normal launch refreshes setup checks without a restart.
- Live free-tier acceptance: one planning call resolved its target; a Gemini Live session returned 4.94 s of audio, a valid tool call and a Tamil answer. Evidence in `evidence/microphone-live-2026-12-15/`.
- Installed build `09ce5bf`, binary SHA-256 `a9a6889c…`, unit suite 419/419. Native-control evidence remains from `7075f58`; both are recorded separately.

## Final local beta — `2c8fb62` (15 December 2026)

- Preserved OpenCode commits `683ab8e` (Live usage metering, held-out objective mode) and `2a934a2` (diagnostics/cancellation criteria). Added `9d21ee3` (already-saved documents verify with `write_observed=false` instead of a timeout) with two regression tests, and `2c8fb62` (held-out Calculator guard uses the real `com.apple.calculator` bundle identifier).
- Swift suite **428/428**; provenance **PASS** (151 Swift files, zero third-party packages).
- Official pipeline installed `~/Applications/Thozha Preview.app` (`0.1.0/2c8fb62`); audit 0 failures, valid local signature, no Team ID. Main SHA-256 `3ab24753e19301cf3b8070e678cf25dd93df605251337af64a1ca91b415b4ee8`; Pointer SHA-256 `200bca426eaf4b12b08aef71535c99aeb5c2431153c288b0dc37f5e4e95bff86`. Rollback `2a934a2` preserved and audited.
- Installed held-out acceptance passed **4/4** (exact TextEdit replace/save, append keeps both tokens, Calculator area `391` verified, cancellation 0 post-cancel steps) with 7 free-tier Gemini calls and no paid provider. `sim-reliability` 6/6, stream-failure cleanup, playback-only audio setup, offline smoke, permission probe (Accessibility + Screen Recording true) and local visual capture/OCR fixture all passed on the final build. Evidence: `evidence/final-beta-2c8fb62/`.
- Voice metering live evidence from `2a934a2` records measured tokens (3593/432) rather than zero. No new human voice, live vision or browser action was run. No DMG; local signing/notarization, human wake-word/ambient voice, Firefox/Safari and clean-machine acceptance remain open.
