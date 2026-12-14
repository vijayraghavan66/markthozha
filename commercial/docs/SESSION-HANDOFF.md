# Thozha Commercial — Development Session Handoff

Updated: 2026-12-14T19:35+05:30
Branch: `codex/commercial-integration` (remote `markthozha`)
Base Checkpoint Before This Handoff: `6d0acf7` (preceded by `8b45114`, `6d7d4e2`)
Current Verified Candidate Checkpoint: `08482b2`

## 1. Installed Application, Build & Rollback Locations

- **Installed Preview App**: `~/Applications/Thozha Preview.app` (`0.1.0/f39c7aa`, clean build — no `-dirty`), running PID 38051 with `--no-auto-listen`.
- **Bundle Audit (`f39c7aa`)**: `failures: []`, `signature_valid: true`, `Thozha 3.0 Local Code Signing`, `team_identifier: "not set"`, Main SHA-256 `c7ade5fbf22d5c30bf68904f67858e312a2e1debcb420dd531d51734b0517158`, Pointer SHA-256 `2a6dd876574426e4deb3ffbd6ecabecba525d4005489eedc8ef508f8f73bfd94`.
- **DMG**: `/Users/vijay-25589/Projects/Thozha-3.0/commercial/build/Thozha-Preview-0.1.0.dmg` (SHA-256 `005e8287680bac3ca1980c8b241a6d12e76305bc38646244c006d7f9a1d62c73`).
- **Current Candidate DMG**: `commercial/build/Thozha-Preview-0.1.0-08482b2.dmg` (SHA-256 `4415829c95744886906bd80b8561d632bcaa132e557c09f2186161381683f02b`; image verification and mounted bundle audit pass).
- **Installed Preview**: f39c7aa, PID 38051, auto-listening disabled; its bundle audit passes.
- **Preserved Rollbacks**:
  - `~/Applications/Thozha Preview.rollback-7e21cc2.app`
  - `~/Applications/Thozha Preview.rollback-540bfd1.app` (also referenced in prior ledger)
  - `~/Applications/Thozha Preview.rollback-6d0acf7-before-1e12e98.app` (exact pre-install bundle; audit passes)
  - `~/Applications/Thozha Preview.rollback-1e12e98-before-e1db342.app` (exact pre-install bundle; audit passes)
  - `~/Applications/Thozha Preview.rollback-e1db342-before-f39c7aa.app` (exact pre-install bundle; legacy audit reports embedded source paths; not a beta artifact)
- **User Profile Isolation**: Real user profile in `~/Library/Application Support/Thozha Preview/` (`userName: "Vijay"`) is preserved; `--selftest` runs in isolated temporary `AppPaths`.
- **Untracked Directory**: `commercial/.build/` remains untracked (do not delete without owner authorization).

## 2. Completed Implementation Work (through `6d0acf7`)

### A. General Entity Resolution, Dynamic UI & False-Success Fixes (`2b99a41`..`8b45114`)
- `commercial/app/Sources/ThozhaCore/EntityResolver.swift`: Unicode-folded Damerau-Levenshtein + consonant-class phonetic skeleton (`resolveBest`, `similarity`) for ASR errors (`"Serviz"` → `"Sarvesh"`, `"Dwarakes"` → `"Dwarakesh"`, `"Love Byte"` → `"Love Bite"`, `"Calculater"` → `"Calculator"`) with ambiguity refusal.
- `commercial/app/Sources/ThozhaAX/AXEnvironment.swift`: `app(named:)` and `installedURL(_:)` fall back to `EntityResolver.resolveBest(..., threshold: 0.78)`.
- `commercial/app/Sources/ThozhaCore/Objective.swift`:
  - Added `"wait"` action (0.5–5.0s bounded re-observation) to `PlanValidator`, `ObjectiveEngine.run`, and `ModelPlanner`.
  - Fixed `ObjectiveEngine.resolve` (`(...)`, `near`, `[id:...]`, strict `el.context` separation so adjacent 40px rows never cross-match).
  - Normalized `role “label”` completion proofs (including colons inside quotes) in `Observation.has`.
  - Extracted `incompleteObjectiveReason(...)` for both `done` and batch-end verification to prevent premature completion on `value:`/`selected:`/`window:` before closing/sending/playing.
  - Recognized verified item-removal (`“X” item removed`) across follow-up steps.
- `commercial/app/Sources/ThozhaPreview/AppModel.swift`: Routed multi-step `open_app` intents into `ObjectiveEngine`.
- `commercial/tools/provenance_check.py`: Only rewrites `commercial/SBOM.json` when content changes, eliminating recurring `-dirty` builds.

### B. Provider Rate-Limit Recovery, Model Fallback & Task Suspension (`6d0acf7`)
- `commercial/app/Sources/ThozhaCore/Reliability.swift`:
  - Added `RateLimitKind` (`rpm`, `tpm`, `daily`, `unknown`), `ProviderHealth.classify429(headers:body:)` (`Retry-After`, `retry-after-ms`, body quota text), `ProviderHealth.recordRateLimit`, `ProviderHealth.healthKey(provider:model:)`, and `ProviderHealth.availability(provider:models:)`.
  - `ProviderHTTP.send` sleeps through short (`<= 10s`) `blockedUntil` cooldowns, classifies 429s, and skips pointless retries on `.daily` exhaustion.
- `commercial/app/Sources/ThozhaCore/Gemini.swift` & `Streaming.swift`:
  - Added `GeminiProvider.compatibleFallbackModels` (`["gemini-3.5-flash-lite", "gemini-flash-lite-latest", "gemini-3.1-flash-lite", "gemini-2.5-flash-lite"]`) and `allowModelFallback` (same configured Gemini key / Pro quota; never switches to paid external providers silently).
  - Per-model `ProviderHealth` tracking in both `complete` and `stream`; `SSEClient.run` now honors short cooldowns and records classified 429s.
- `commercial/app/Sources/ThozhaCore/Objective.swift` & `AppModel.swift` & `AppModel+Coding.swift`:
  - On `provider_rate_limited`, `ObjectiveEngine` returns `suspendedByRateLimit = true` immediately instead of amplifying retries.
  - `AppModel.startObjective` durably suspends rate-limited tasks as `.paused`, `resumable = true` with `ObjectiveCheckpoint` JSON, and `AppModel.resume` / `task_control("resume")` resumes paused desktop tasks.

### C. Live Availability Sync, Ambient Speech & Listening Modes (`6d0acf7`)
- `commercial/app/Sources/ThozhaCore/Setup.swift`: Added `ListeningMode` (`continuous`, `wakeWord`, `pushToTalk`) and `allowGeminiModelFallback: Bool?`.
- `commercial/app/Sources/ThozhaCore/AmbientSpeechFilter.swift`: Stronger ambient attenuation during playback/noise (`0.12` / `0.22` floor) + `AddressedSpeechGate` (wake-word + fuzzy name match + 20s attention window + `isStayQuietCommand`).
- `commercial/app/Sources/ThozhaCore/LiveSession.swift`: Added `pauseListeningTool` (`pause_listening`).
- `commercial/app/Sources/ThozhaPreview/AppModel.swift`:
  - Wired `ListeningMode` (continuous, wake-word filtering in `onLive`, and `⌘⇧Space` push-to-talk via `NSEvent` monitor + thread-safe `micGateOpen` + `endAudioStream()` on release).
  - Immediate `"stay quiet"` / `"stop listening"` handling in `.userText` and `pause_listening` tool call.
  - Live `delegate` preflight checks `ProviderHealth.shared.availability(...)` and returns `status: "rate_limited"` with `retry_after_seconds` so Gemini Live never promises execution when the planner is unavailable.
  - Updated `liveContract` for ambient/background speech restraint, planner-availability honesty, and unrestricted multilingual support.
- `commercial/app/Sources/ThozhaPreview/SetupViews.swift`: Added Listening mode picker and compatible Gemini model fallback toggle in `AudioPanel`.

## 3. Confirmed Root Causes & Provider / Benchmark Findings

- **Runtime trace diagnosis (`task_cb0bca20f500490b`, `execution-traces.json`)**:
  - Planning model: `gemini-3.5-flash-lite` (11.6–11.8 s per planning call).
  - Live voice model: `models/gemini-3.1-flash-live-preview`.
  - Root causes of `"Planner unavailable: Rate limited by provider"`: `ProviderHealth` tracked cooldowns globally by `"Gemini"` instead of per-model, did not distinguish RPM/TPM/daily 429s, had no compatible Gemini model fallback for planning/streaming, and `ObjectiveEngine` amplified retries (3 × 3 attempts) instead of suspending durably.
  - Root causes of Live continuing on surrounding speech: `AmbientSpeechFilter` never muted or gated unaddressed speech, `wake_word` / `push_to_talk` were unimplemented, and `AppModel` had no `pause_listening` tool or planner-availability preflight.
- **Google Gemini quota notes**: Active models (`gemini-3.5-flash-lite`, `gemini-3.1-flash-live-preview`) have dynamic per-GCP-project RPM/TPM/RPD limits; `gemini-2.5-flash` and `gemini-2.5-pro` are deprecated (auto-redirecting to `3.5-flash-lite` / `3.8-flash`).
- **Local M5 16 GB Ollama benchmark (measured)**:
  - `llama3.2:3b`: 4.33 s (50.6 tok/s) — failed structured UI ER prompt (`"target": "exact label"`).
  - `qwen3.5:4b`: timed out (>30 s).
  - **Decision**: Per user constraint (*"no local models or use very fast and light local models as i dont want to slow my laptop down, max 3B"*), local LLMs remain **off** by default.
- **Open-source licensing verified**: Silero VAD (MIT), `smart-turn` v3 (BSD-2), WeSpeaker/SpeechBrain/Bifrost/RouteLLM (Apache-2.0), LiteLLM core (MIT). Avoided `ten-vad` (non-compete), `openWakeWord` weights (CC BY-NC-SA), `Qwen2.5-3B` (research license).

## 4. Executed Tests & Actual Results

- **`swift test`** (on `6d0acf7` source): **339/339 passed**, 0 failures.
- **Node extension tests** (`node --test`): **34/34 passed**, 0 failures.
- **Provenance gate** (`provenance_check.py`): **PASS** (141 Swift files, 0 third-party packages).
- **Bundle audit** (`audit_preview_bundle.py` on `6d0acf7`): **PASS** (`failures: []`).
- **Prior `--selftest sim` (`6d7d4e2`)**: 238/240 (99.17%) overall — 210/210 deterministic (100%), 28/30 live signed-app (93.33%), 0 false-successes, 0 unintended actions, 0 privacy violations.

## 5. Pending Tests, Unfinished Work & Next Steps

1. **Pending runtime checks (run when Gemini quota is fresh)**:
   - Verify `--selftest sim-unfamiliar` & `--selftest sim` on `6d0acf7`+ (note: `task-986` started `sim-unfamiliar` at handoff time).
   - Add controlled rate-limit + Live availability + `pause_listening` / wake-word E2E simulation cases to `UserSimulationHarness` and run them.
   - Measure latency/token reduction from Gemini Live direct tool calls (`mac_action`, `files`, `computer`, `observe_computer`, `click_control`) vs `delegate`.
2. **Unfinished / Future Enhancements**:
   - Optional local lightweight VAD (`silero-vad` ONNX / CoreML) if acoustic-only gating beyond `AmbientSpeechFilter` + `setVoiceProcessingEnabled(true)` is needed without CPU/RAM overhead.
   - Global hotkey (`NSEvent.addGlobalMonitorForEvents`) for push-to-talk when Thozha is not frontmost (requires Input Monitoring / Accessibility awareness; currently local monitor handles in-app `⌘⇧Space`).
   - Relaunch `~/Applications/Thozha Preview.app` normally after any `--selftest` run so the user's installed assistant is live.

## 6. Commands to Resume Development

```bash
cd /Users/vijay-25589/Projects/Thozha-3.0
git status -s
swift test --package-path commercial/app --scratch-path /tmp/thozha-full-tests
find commercial/browser-extension -name "*.test.*" -exec node --test {} +
python3 commercial/tools/provenance_check.py --sbom commercial/SBOM.json
bash commercial/tools/build_preview.sh --dmg
python3 commercial/tools/audit_preview_bundle.py "$HOME/Applications/Thozha Preview.app"
```

## 7. Security Considerations & Public Beta Blockers

- **Security**: Never log credentials or request bodies; `AllowFallback` to external paid APIs remains opt-in (`false` by default); Codex CLI stays Preview-only and sandboxed (`thozha_agent`, network disabled, credential paths denied); `commercial/.build/` preserved untouched.
- **Remaining Human / External Blockers (Gate B)**:
  1. Live human spoken English/Tamil/Tanglish voice acceptance with real ambient speech, interruptions, and physical notch/multi-display visual approval.
  2. Dia v0.1.6 live page-task acceptance; its paired bridge and reconnect are verified, but no Gemini-planned page action has been run.
  3. Apple Developer ID Team signing, notarization, production licensing/payments, and external legal/IP clearance.

## Verified continuation — 14 December 2026 (`9dea4db`)

The published handoff was verified against source. The installed Preview remains `6d0acf7`; no install, rollback replacement, microphone use, actual provider request, or browser-profile interaction was performed during this continuation.

### Corrections

- **Wake-word execution boundary:** wake-word gating existed only in the `delegate` handler and ignored an empty transcript; direct Live tool handlers could bypass it. A common pre-dispatch guard now blocks every Live tool unless the current transcript contains the assistant name in wake-word mode, or push-to-talk is still held. `pause_listening` remains available as a safety stop. A previous 20-second attention window no longer authorizes a new tool action without the wake word.
- **Quota pause/resume safety:** paused objectives are stored with role `computer`, while the resume path checked `desktop`. The old UI path marked the paused task done and started a new task, so it could replay side effects. Resume now atomically claims and continues the same task only when its durable checkpoint has zero action steps. If quota exhaustion follows any recorded step, the task becomes `unverified` and requires the user to review current app state before submitting a fresh objective. Duplicate claims are refused.
- **Visual Gemini quota routing:** `describe` and `locate` previously recorded health against global `Gemini`; `locate` used a separate ladder that ignored the user's Gemini fallback toggle. Both now use per-model health, the same explicit Gemini-only candidate list and known-cooldown skipping as text and streaming requests.

### Verification

- Full Swift suite: **348/348** passed.
- Browser extension: **34/34 Node** and **4/4 disposable-fixture Python** tests passed; manifest validation passed.
- Native host: release build plus **13/13** protocol/installer tests passed. Provenance: **142 Swift files, 0 third-party packages**. Release-tool tests: **7/7**.
- Quota fallback tests use a local `URLProtocol` fixture for completion, streaming, screen description and visual grounding. They prove a Gemini-only fallback, same-model cooldown reuse and the user opt-out; no external request or paid provider is used.
- The `--selftest sim-reliability` mode reported all four policy cases passed: RPM/TPM/daily classification; Gemini-only opt-in fallback; unaddressed tool/PTT release rejection with the mute exception; and zero-step-only, single-claim recovery. Report: `/tmp/thozha-sim-reliability.json`. It records zero external provider requests and zero desktop actions.

### Still pending

- No `sim` or `sim-unfamiliar` run was performed: those modes call Gemini and may consume the limited live quota. Human spoken-language/ambient acceptance and Dia extension v0.1.6 acceptance remain separate gates. Current source is built and installed as `e1db342` after preserving the 6d0 and 1e12e98 rollbacks.
- Keep `commercial/.build/` untouched. The source and verification commits are published on `codex/commercial-integration`; the final build/audit is recorded below. Local signing, no Team ID/notarization, legal/IP and production licensing/payment blockers remain unchanged.

## Final Preview install and DMG verification — 14 December 2026 (`1e12e98`)

- Official `build_preview.sh --build-only --dmg` passed provenance and built `/var/folders/qg/999j8n7s6rg9w4xmdzv1ywx00000gp/T/thozha-preview-build.SWD2cw/Thozha Preview.app`. Audit checkpoint `1e12e98`: arm64 Preview, expected bundle ID/icon/entitlements, valid local signature, no failures; no Team ID. Main SHA-256 `454131832bc08ad0edc8c5cb49224d250285a6a091730924ea9f92e0989cf463`; Pointer SHA-256 `f540c1e1f7f177f34553f3efa134fb74b3a1f8e058f3830fbf13370c16777aa1`.
- The generated DMG passed `hdiutil verify`. It was mounted read-only and the app inside independently audited with the same source checkpoint and hashes. The persistent package is `commercial/build/Thozha-Preview-0.1.0-1e12e98.dmg`, SHA-256 `b5eff9f41c0439af91c9b9d5103eaa0a97135583d291909d6bec877b03b2c9c6`. The packaging tool emitted a deprecation warning, but the image checksum and mounted bundle audit are valid.
- The previous installed `6d0acf7` bundle was copied to `~/Applications/Thozha Preview.rollback-6d0acf7-before-1e12e98.app` and independently audited before replacement. The official installer replaced only Preview; it launched from the installed path as PID 85958 with auto-listening disabled. The installed bundle audit passes. No microphone, Gemini/paid request, company app/data, or Dia tab was accessed.
- Regression gates on source `9dea4db`: Swift 348/348; extension 34/34 Node + 4/4 local fixture; release native host 13/13; manifest/provenance and release-tool tests pass. The local `sim-reliability` run passed all four cases with zero provider requests and zero desktop actions.
- Dia v0.1.6 bridge paired/connected, forced reconnect, and paused-before-action cancellation are verified. Live Gemini-planned page action, live quota, `sim-unfamiliar`, human spoken English/Tamil/Tanglish, and physical visual acceptance remain open. Local signing only; no Team ID/notarization, legal/IP clearance, production licensing/payment or public launch authorization.


## Provider cooldown restart persistence and final artifact — 14 December 2026 (`e1db342`)

- Normal Preview now persists per-model provider health to `provider-health.json` using the existing atomic owner-only store. This preserves daily/RPM/TPM cooldowns across app restart without persisting credentials or request contents. A regression test recreates `ProviderHealth` and verifies the cooldown remains active and clears after model success.
- Final full Swift suite: **349/349**. Browser extension remains **34/34 Node + 4/4 fixture**; native host **13/13**; provenance **143 Swift files, zero third-party packages**; release-tool tests **7/7**. The quota-free `sim-reliability` harness passes **5/5** with zero external requests and zero desktop actions.
- The e1db342 app is installed and running as PID 13642 with auto-listening disabled after temporary headless acceptance ended. Its exact installed bundle audit passes. The e1db342 DMG is preserved under `commercial/build/`, SHA-256 `2b73a5b43e762b58acd65722977f6aeaea5106d53d022b3ced7f7907e5411410`; image verification and mounted bundle audit pass.
- Dia v0.1.6 is paired/connected; forced reconnect and paused-before-action cancellation passed without a provider call. Gemini-planned page-task completion, real quota exhaustion, spoken human acceptance and physical visual acceptance remain open. Apple Developer ID/notarization, legal/IP and production commercialization are separate unresolved gates.

## Post-install verification — 14 December 2026

- The installed e1db342 Preview remained alive for 20 idle samples over 9m32s (PID 95684, exact installed executable path, `--no-auto-listen`); RSS ranged 16,192–32,640 KB. This is an idle soak, not active-load or multi-day stability evidence.
- Final full Swift suite after cooldown persistence: **349/349**. Extension **34/34 Node + 4/4 fixture**; native host **13/13**; manifest/provenance and release-tool tests pass. `sim-reliability` is **5/5** with zero external requests and zero desktop actions.
- The initial script DMG attempt returned `hdiutil create failed - Resource busy` after building the app. Packaging the same audited bundle with a unique volume name succeeded; `hdiutil verify` passed and the mounted bundle audit matched e1db342. Persistent DMG: `commercial/build/Thozha-Preview-0.1.0-e1db342.dmg`, SHA-256 `2b73a5b43e762b58acd65722977f6aeaea5106d53d022b3ced7f7907e5411410`.
- Latest published ledger checkpoint is `b7cece7` (documentation-only descendant of code checkpoint e1db342). `commercial/.build/` remains untouched/untracked.


## Scoped Dia bridge check — 14 December 2026

- Dia's extension details page for the exact extension ID reported v0.1.6, enabled, with the localhost fixture grant. The authenticated Preview bridge returned `paired=true`, `connected=true`, `extensionVersion=0.1.6`. Forced reconnect succeeded (poll sequence 32→33). An owner-authenticated task queued paused before the first command was cancelled and reached terminal `cancelled`; no browser action or provider call was issued.
- The temporary owner-only acceptance token was removed when headless acceptance stopped. The normal installed Preview relaunched as PID 13642 with auto-listening disabled.
- The Dia accessibility snapshot incidentally surfaced unrelated tab labels; no such tab was selected, opened or read. CUA interaction stopped. This leaves live fixture observation/click/form completion unverified; avoid tab enumeration and await a safely scoped fixture-only interaction route.

## Closed-beta artifact safety audit — f39c7aa (historical, 14 December 2026)

- SwiftPM release binaries originally embedded absolute developer workspace source/object paths. This was a confirmed customer-package leak, not app runtime content. `build_preview.sh` now strips debug sections from the copied main executable and Pointer helper before codesigning, and `audit_preview_bundle.py` fails if either executable contains an absolute user-home development path. The new audit check has a regression test.
- f39c7aa DMG scan found zero user-home paths, credential/private-data filenames or common API/private-key patterns in its six packaged files. Main and Pointer executables pass the stricter bundle audit. The DMG at `commercial/build/Thozha-Preview-0.1.0-f39c7aa.dmg` has SHA-256 `93a0da2c5a5fb1fe5092a1eda02f39aaaae542fda1c02c643e4e44abfe090aa4`; `hdiutil verify` passes. Its exact mounted bundle audit passes.
- Packaged-app offline smoke passed: conversation/task stores reloaded, Pointer helper was present, test data was isolated and removed. It emitted `sandbox_extension_issue_file_to_process failed` while launching from the mounted image; this is recorded as a package-launch warning, not hidden.
- macOS `spctl --assess --type execute --verbose=4` rejected the locally signed, no-Team-ID app. **Do not distribute this DMG to friends and do not ask testers to bypass Gatekeeper.** Developer ID signing/notarization and a fresh-machine launch/onboarding test are required first.
- Installed Preview is now f39c7aa (PID 38051, `--no-auto-listen`), with exact `e1db342` rollback preserved before replacement; earlier `6d0acf7` and `1e12e98` backups remain. Existing Preview data path was not changed.
- Closed-beta acceptance remains incomplete: no fresh-profile onboarding/settings/permission-denial run, no live human voice or visual review, and no Gemini-planned Dia page action (quota preserved). Dia v0.1.6 bridge pair/version/reconnect and paused-before-action cancellation were verified; no page content was read or mutated.

## Customer acceptance preparation and distribution blocker — f39c7aa

- Added `commercial/docs/CLOSED-BETA-GUIDE.md`. It is explicitly marked not distributable until signing/notarization and clean-machine launch pass. It covers install, Gemini key handling, permissions, optional browser companion/Codex CLI, sanitized reports, privacy and uninstall/data retention.
- Setup persistence tests now cover user/assistant identity, voice/style/language, provider selection/fallback, listening mode, auto-listen and trace settings across a `SetupStore` reopen. Mocked key-validation tests cover valid, rejected and quota-limited HTTP replies. No real API key was used. Sanitized diagnostic export already has regression tests proving conversation IDs, app names, objectives and page text are excluded.
- The packaged offline smoke passed from the mounted DMG using a temporary profile; this verifies AppModel/store/helper startup, not onboarding UI. `spctl` rejects the current locally signed DMG; therefore fresh customer UI flow, TCC denial/permission guidance, and real first launch cannot be accepted for friends until Developer ID/notarization is available. Do not bypass Gatekeeper.
- Developer ID build timestamping and a guarded `notarize_preview_dmg.sh` are prepared. The script requires the exact Developer ID identity and a preconfigured notary Keychain profile, verifies that the audited app exactly matches the DMG, requires `Accepted`, staples, validates and assesses with Gatekeeper. Fail-closed tool tests pass; Apple credentials are absent, so real notarization is not tested.
- Final source test count: Swift 351/351; extension 34/34 Node + 4/4 fixture; native host 13/13; release-tool 12/12; provenance 143 Swift files/zero external packages. The f39c7aa package scan found no user-home path, credential/private-data filename, or common credential-pattern match.
- Remaining distribution blockers: Gatekeeper rejection/local signer, absent Developer ID/notarization identity, no signed extension package, no fresh-profile onboarding and permission-denial acceptance, no human voice/physical Island review, and no Gemini-dependent browser page action while quota is constrained. Dia v0.1.6 pairing/version/reconnect and paused cancellation work; they are not full page-action acceptance.


## Latest clean beta candidate — 08482b2 (14 December 2026)

- The current clean committed candidate is `/var/folders/qg/999j8n7s6rg9w4xmdzv1ywx00000gp/T/thozha-preview-build.JtdbWI/Thozha Preview.app`; `audit_preview_bundle.py` passes. Main SHA-256 `ce985995eb8ebbb8986b4ae3fc572dd22bc08a3dacc0da0bc202a0009d285bfd`; Pointer SHA-256 `5e859d0df01e78b2f862421760383ebeb0d9261a2404994e102d6fca020ce007`. Both binaries are stripped and the auditor confirms no absolute user-home path.
- Persistent DMG: `commercial/build/Thozha-Preview-0.1.0-08482b2.dmg`, SHA-256 `4415829c95744886906bd80b8561d632bcaa132e557c09f2186161381683f02b`. The mounted bundle audit and file scan pass: six files, zero embedded home paths, credential/private-data filenames, or common credential-pattern matches.
- `spctl --assess --type execute --verbose=4` rejects the candidate because it is locally signed without a Team ID. It remains blocked from closed-beta distribution; no Gatekeeper bypass is permitted. The installed f39c7aa Preview remains in place.
- The Developer ID build/notarization script and customer guide are published. No Apple signing identity/profile is configured, so the notarization path remains fail-closed and unexecuted.


## Latest candidate 08482b2 — 14 December 2026

- A clean official `--build-only --dmg` build from 08482b2 passed the stricter bundle audit. Build-only bundle hashes: main `ce985995eb8ebbb8986b4ae3fc572dd22bc08a3dacc0da0bc202a0009d285bfd`, Pointer `5e859d0df01e78b2f862421760383ebeb0d9261a2404994e102d6fca020ce007`. DMG path: `commercial/build/Thozha-Preview-0.1.0-08482b2.dmg`, SHA-256 `4415829c95744886906bd80b8561d632bcaa132e557c09f2186161381683f02b`. Mounted scan: six files, no home paths, credential/private-data filenames or common credential patterns.
- Gatekeeper assessment still rejects the local-signed/no-Team-ID 08482b2 candidate. Do not distribute this candidate or bypass Gatekeeper. The notarization workflow is ready but has not been executed; no Apple Developer ID identity or notary profile is available. Installed Preview remains f39c7aa and its rollback is preserved.

## Functional acceptance continuation — 7e33748 (14 December 2026)

- Fresh-profile UI acceptance used a temporary bundle identifier (`com.vijay.thozha.customer-ui-fixture`), temporary data root under `/tmp`, in-memory secrets and offline fixture mode. Onboarding completed with no provider keys. The UI identified voice as off/text-only, reasoning as unconfigured, and computer control as unavailable without Accessibility; Checks showed Accessibility denied and microphone not requested, and Ready retained those limitations. No OS permission was granted.
- Reopened the same temporary app after restart. Assistant/user identity, voice style/language/listening mode/fallback and Pointer size/glow/speed/visibility/trail/panel/reduce-motion values persisted. Routines and glow settings were written in the isolated profile. A sanitized empty trace export was created and checked as `[]`. Test app, profile and export were removed. The installed Preview remains f39c7aa (PID 60070, `--no-auto-listen`); its `pointerSize` preference remains unset.
- Confirmed browser privacy defect: selecting another tab previously observed the active page first, and the native adapter also retained active-tab metadata even when unrelated. Tab-selection objectives now use a narrowed metadata-only `listTabs` request; the extension avoids querying or injecting into the active page for named-tab requests, applies user and sensitive-site exclusions before returning metadata, and permits only the exact local acceptance fixture exception. Native code independently filters sensitive metadata and binds tab actions to the current observation. Browser tests cover the target fixture, absent active-page content/metadata, excluded domains, sensitive sites, stale targets and cancellation.
- Verification after the correction: Swift **353/353**; extension **34/34 Node + 4/4 local fixture**; Manifest V3 validation and `git diff --check` pass. No DMG was built. Code and README are committed at `7e33748`.
- Sandbox warning investigation: the installed f39c7aa signature has Apple Events and audio-input entitlements but no App Sandbox entitlement. Its exact installed executable passes `--offline-smoke` with exit 0 and empty stderr; the earlier warning was recorded only when launching the mounted DMG, and no matching unified-log event is available. It cannot yet be attributed conclusively to app code versus the mounted-image launch path, so the warning remains an unresolved diagnostic rather than a reproducible functional failure. No Gatekeeper bypass or DMG relaunch was attempted.
- Still open: no live Gemini request (no disposable provider key/quota supplied), human voice/wake-word/interruption/ambient acceptance (mic not requested), live Dia page task/cancellation, or Firefox/Safari acceptance. Browser inventory exposed no direct Firefox/Safari browser API binding; source package/host tooling explicitly targets Chromium/Chrome/Dia. The current Preview's native acceptance endpoint is not running, and the isolated UI fixture deliberately disables native messaging. Do not use employer tabs or the installed Preview's stored provider credentials to fill these gaps. Developer ID signing/notarization and Gatekeeper remain separate distribution gates.


## Overnight continuation update — 15 December 2026

- Resumed from local source checkpoint 9fcf2dd and preserved the in-progress tree. No subagents were used.
- Full Swift suite passed 367/367 after current implementation changes. Focused regressions cover turn-scoped PTT/wake authorization, target-specific typing, no duplicate click fallback, exact numeric postconditions, wait-within-batch, configured cooldown advice, asynchronous ordered trace persistence, bounded tool-ID deduplication, and user-facing redaction. Runtime `sim-reliability` passed 6/6 with zero provider requests or desktop actions. Exact findings/statuses are in BETA-ISSUE-REGISTER.md.
- Restored the exact saved Dia native-host manifest with the official host scripts and verified byte-for-byte; the temporary localhost fixture server is stopped. Earlier fixture-backed openTab/cancel/reconnect and native TextEdit results remain evidenced in prior entries; no real Gemini generation has been issued.
- Outstanding: AUD-07 lacks an injected AppModel streaming-failure test; AUD-13 needs a large-tree benchmark; AUD-14/15 remain unconfirmed. Real Gemini page actions need verified no-charge quota, microphone acceptance needs Vijay, and Developer ID/notarization credentials remain unavailable.
- Current committed HEAD remains 9fcf2dd; this source/test/documentation batch is uncommitted. Preserve commercial/.build/. Exact next action is to close AUD-07/AUD-10, then run the official build-only pipeline for the final verified source checkpoint.


## Continued correction pass — 15 December 2026 (working tree after 27390ea)

- Closed AUD-07 with a shared AppModel routing-failure handler and offline installed-app injection: partial streamed text was cleared, a sanitized system failure message was recorded, and provider requests stayed at zero.
- Closed AUD-13 with a thread-safe per-value Observation fact cache. A 700-control regression verifies reuse across repeated checks and isolation after a value-copy mutation.
- Corrected native and extension sensitive-site policies to parse HTTP(S) hosts and match domain/subdomain boundaries, preserving separate title checks and the exact localhost fixture exception. Native privacy tests 8/8; browser extension 35/35 Node + 4/4 local fixture; manifest validation passes.
- AUD-14 playback setup ran on a real non-default output through the isolated self-test: graph start/stop passed, zero buffers scheduled, microphone not opened, provider requests 0. This is playback-only evidence, not full-duplex voice acceptance.
- Full Swift suite now passes 370/370. Current installed/running app is still 27390ea; source fixes are uncommitted. Next: commit/push, official build-only, audit and install while preserving 27390ea rollback. Do not build a DMG.
- Still open: live Gemini page actions (quota/billing unknown and no paid calls), full-duplex/human voice, INT-001 visual fallback and AUD-15 concurrent AX cache hypothesis. No unrelated pages/tabs were touched.


## Installed correction checkpoint — 255e972 (15 December 2026)

- Source changes from 27390ea are committed and pushed as 255e972. Official build-only provenance and bundle audit pass; installed Preview is 255e972 (main hash a67bf3fc025b7199e07e72700b1f16d494b03a504a9e3ec93afaac04946449fe, Pointer hash 78fad63bf3ccfe190a75e92ac2881f97a7e22fd50ccfa44bf909609463990732). PID 790 runs from the installed bundle with --no-auto-listen. Exact 27390ea rollback is independently audited at ~/Applications/Thozha Preview.rollback-27390ea-before-255e972.app.
- Full Swift suite 370/370; browser 35/35 Node + 4/4 local fixture; Manifest V3 validation passes. Installed bundle offline smoke, stream-failure cleanup injection, reliability simulation 6/6, and playback-only non-default audio setup pass; provider calls are zero and the audio test scheduled no buffers or microphone capture.
- Closed this cycle's confirmed P3 items AUD-07, AUD-10, AUD-12, AUD-13 and PRIV-002 with the evidence recorded in BETA-ISSUE-REGISTER.md. AUD-14 playback-only path passed; full duplex remains a human gate.
- Remaining: no paid-safe Gemini page actions, microphone/full-duplex voice, INT-001 visual-grounding acceptance, AUD-15 interleaving reproduction, Apple Developer ID/notarization. Dia manifest is restored exactly; no fixture server runs. No DMG.


## Repository test checkpoint — 2f71aff (15 December 2026)

- Commit 2f71aff adds a synthetic AX cache interleave regression to the previously installed 255e972 code checkpoint; the application binary is unchanged, so 255e972 remains the exact installed source build and 27390ea remains rollback.
- Full Swift suite passed 371/371; AgentToolsTests 14/14. The test confirms stale observation IDs and mismatched process IDs fail closed. It does not simulate concurrent physical applications or dispatch an AX action.
- Remaining scope is unchanged: INT-001 visual fallback review, paid-safe live Gemini page actions, and human full-duplex voice acceptance. No model generation or microphone capture.


## Current repository head — eab1a59 (15 December 2026)

- eab1a59 updates the register/checkpoint after 2f71aff's AX cache interleaving test. Installed app source remains 255e972 (binary unchanged); PID 790 runs it with auto-listening off. Rollback 27390ea is intact and audited.
- Full Swift suite is 371/371; extension is 35/35 Node + 4/4 fixture; manifest validation passes. No mic, provider generation, live page action, or unrelated tab access occurred in this last test batch.
- PRIV-001 is explicitly shared global memory per Memory UI; local-only records are excluded and covered by tests. AUD-15 stale references fail closed; concurrent physical interaction was not generated.
- Continue at the remaining external/human gates: no-charge Gemini inference eligibility, Screen Recording/visual path, and Vijay's full-duplex voice session. No DMG until Developer ID/notarization and functional acceptance close.


## Head reconciliation — 8a8ebd5

- Repository head 8a8ebd5 reconciles the beta register after the AX-cache regression; installed app source is 255e972, PID 790, mic-off. Rollback 27390ea remains audited.
- Full Swift 371/371 and extension 35/35 Node + 4/4 fixture pass. Remaining scope is explicit: multi-step visual fallback is not integrated; live Gemini browser actions have no paid-safe quota evidence; full-duplex voice requires Vijay; notarization requires Apple Developer ID credentials.


## Installed visual-recovery source — a3bab27 (15 December 2026)

- a3bab27 is installed and running as PID 38105 with auto-listening disabled. Bundle audit passes; main/Pointer hashes are 8c555315eff05c13e0e33d337b065532664f329a509106e6747211773c9b69bb / c841cbcb10e3b4dc72013eb0f6894d90591a17f8cff3c2986899d207c0de598d. Rollback 255e972 is preserved and audited.
- Full Swift suite: 376/376. Browser tests: 35/35 Node + 4/4 fixture; manifest validation passes. Installed offline smoke, stream-failure cleanup, reliability simulation 6/6, silent non-default output setup, and no-prompt permission probe pass.
- Permission probe: Screen Recording granted, Accessibility trusted, microphone not authorized. No screenshot, provider request or microphone capture occurred.
- Multi-step visual recovery is wired to the existing one-control vision path with explicit target authorization, sensitive-app/page checks, consequential approval, freshness/hit-testing, three-attempt task cap, cancellation, and independent proof. Synthetic tests pass; real visual fallback remains blocked by unknown no-charge Gemini vision eligibility.
- No live Gemini browser/page action, human full-duplex voice, notarized DMG, or dynamic visual acceptance has been claimed.


## Overnight continuation — pending build after `187a1ad`

- The installed Preview is currently `38d07e0` (0.1.0, local signature/no Team ID); read-only audit passes. It is not running. Do not replace it while the external live-acceptance gates remain open. Keep `commercial/.build/` untouched.
- The working tree adds a Firefox safe-skip path for first-run Terms of Use, a clear local-versus-export diagnostics UI message, and a detailed-trace export regression. Focused diagnostics **7/7**, planner/recovery **19/19**, full Swift **377/377** pass. Firefox native AX is skipped because acceptance of Mozilla's first-run Terms requires a human; no button was clicked, no profile data was reused, and provider requests were zero.
- BETA-ISSUE-REGISTER now records Dia's restored original manifest, Firefox's exact consent blocker and DIAG-001's explicit export allowlist. Browser extension remains **35/35 Node + 4/4 fixture**, Manifest V3 valid.
- Next: diff check; commit/push the coherent source/test and checkpoint updates; official `build_preview.sh --build-only`; audit and run offline/permission/visual-fixture/Firefox checks on that exact candidate. No DMG or install until functional acceptance closes.
- No-charge Gemini eligibility, human microphone acceptance, Firefox consent/Safari isolation, and Apple Developer ID/notarization remain external/human gates. No model generation, paid request, mic capture, or Gatekeeper bypass was made.
- Resume from `commercial/docs/OVERNIGHT-CHECKPOINT.md`; no task-tracking automation is configured or permitted by the overnight directive.


## Computer wait cancellation fix — source after `84a664b`

- T-02 review found `ComputerToolService.wait` only slept once and could return success after a mid-wait cancel. It now polls at 100 ms, honors both the service cancellation callback and Swift task cancellation, and verifies cancellation before completion.
- Regression `AgentToolsTests.testComputerWaitStopsPromptlyWhenCancelledAfterStarting` passes in 111 ms. Focused AgentTools **15/15** and full Swift suite **378/378** pass.
- Official candidate `84a664b` predates this correction. Commit/push the fix with the updated checkpoint, then build/audit exactly once and rerun offline smoke, permission, visual and Firefox fixtures. Do not install/DMG while live Gemini, voice, Firefox-consent/Safari and Apple-signing gates remain open.


## Direct `ComputerToolService` fixture — pending final build after `7e400ea`

- Added `--selftest computer-tool-textedit`, guarded to run only when TextEdit was not already running and when one process exposes exactly one window with the unique disposable filename token. It calls the production service for open, list/focus/observe, type, Cmd+S, File > Save and quit, then verifies the file bytes and process exit; no Gemini provider is used.
- The compiled debug harness safely skipped because TextEdit was already running; it left the existing app/windows untouched. The tool sequence is not yet runtime-verified. Full Swift suite **378/378** passes.
- Run the fixture only after TextEdit is closed and the idle window is authorized. Then perform the clean official build/audit/self-tests; preserve the installed `38d07e0`, do not install or package until blocked live acceptance is resolved.


## Exact build and acceptance checkpoint — `cb5a2ce`

- Official build-only provenance passes (144 Swift files; zero third-party packages). Bundle audit passes for `/var/folders/qg/999j8n7s6rg9w4xmdzv1ywx00000gp/T/thozha-preview-build.BgXsL7/Thozha Preview.app`; main/Pointer hashes `bfd7f3803b5f6354fbd0f57b71116491f0b4eb04b9ccdb4601ee162ede61609d` / `1d21b3355129c8b5eac9883ec6dd73a5205f45183dd729e78e3adb97343845af`. Local signature without a Team ID.
- Full Swift **378/378**. Candidate offline smoke and permission probe pass; visual capture/OCR fixture passes with image_saved=false/provider_requests=0. Firefox and TextEdit direct-service fixtures report safe skips for Terms acceptance and an already-running TextEdit process.
- `sandbox_extension_issue_file_to_process` stderr warning repeats when executing the temporary candidate. The bundle lacks the App Sandbox entitlement; all self-tests complete successfully. Keep as nonfatal but unattributed diagnostic.
- Installed Preview remains `38d07e0`; do not replace it or generate a DMG. Remaining gates: no-charge Gemini inference, human mic, Firefox consent/Safari isolation, direct TextEdit action run when idle, and Developer ID/notarization.
