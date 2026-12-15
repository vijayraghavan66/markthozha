# Claude handoff — 15 December 2026 (evening)

Saved for continuation after the final release-preparation attempt ran out of time/credits. This is **not** a release certificate. Beta 1 is **not distributable** yet.

## Repository and installed state

- Workspace: `/Users/vijay-25589/Projects/Thozha-3.0`; branch `codex/commercial-integration`.
- Previous published checkpoint: `6fd25c5` (matches `markthozha/codex/commercial-integration`).
- New local source checkpoint: `63b2dd1` **Serialize voice engine operations and ignore duplicate voice starts**.
  - Files: `commercial/app/Sources/ThozhaPreview/VoiceEngine.swift`, `commercial/app/Sources/ThozhaPreview/AppModel.swift`.
  - Swift suite: **428/428 passed** after the change.
  - Push `codex/commercial-integration` to `markthozha` (`https://github.com/vijayraghavan66/markthozha.git`) only; never `origin`.
- Installed app: `~/Applications/Thozha Preview.app` = `0.1.0/63b2dd1` (local signature, no Team ID).
- Rollback preserved: `~/Applications/Thozha Preview.rollback-2c8fb62-before-63b2dd1.app` (audit passes).
- Installed audit: `/tmp/installed-63b2dd1-audit.json` and `commercial/docs/evidence/beta1-release-63b2dd1/installed-app-audit.json`.
- Preserved untracked: `commercial/.build/`, existing stashes, linked worktrees (including `/tmp/thozha-beta1-2c8fb62` detached at `2c8fb62`).

## Final candidate artifacts (built, audited, NOT releasable)

- App bundle built by `commercial/tools/build_preview.sh --build-only --dmg`:
  `/var/folders/qg/999j8n7s6rg9w4xmdzv1ywx00000gp/T/thozha-preview-build.7UOWur`
- Release DMG: `commercial/release/beta1-63b2dd1/Thozha-Preview-0.1.0-beta1-63b2dd1.dmg`
- SHA-256: `2ac3642124339d4918cb6d5fee3402389e87023baa2f9e22666f4421b4a9b465`
- Checksum file: `commercial/release/beta1-63b2dd1/Thozha-Preview-0.1.0-beta1-63b2dd1.dmg.sha256`
- Built/installed/mounted-DMG bundle audit: **0 failures**, local signature `Thozha 3.0 Local Code Signing`, `TeamIdentifier=not set`.
  - Main SHA-256: `9ea23b80c3033cc1653a06925d1f390d96d4aef48362ac6719efc613471e07a6`
  - Pointer SHA-256: `00a9d564665f4ff31a3ee13b31fe15a8ef08ba8417fceda1c05cd79c131efd09`
- Evidence: `commercial/docs/evidence/beta1-release-63b2dd1/` (audits, file list, checksum, Gatekeeper output, hashes, package scan).
- Exact-installed offline checks passed: `--offline-smoke`, `--selftest audio-full-duplex-preflight` (`status: ready`), `--selftest permission-probe` (AX trusted, Screen Recording granted, mic authorized), `--selftest stream-failure`.
- Stale previous artifact: `commercial/release/beta1-2c8fb62/…dmg` (contains the crashing build; do not distribute; can be removed/replaced).
- Gatekeeper verification on 63b2dd1 DMG: **rejected** (`spctl` app and DMG rejected; no stapled ticket). No Gatekeeper bypass was attempted. Developer ID/notarization remains blocked (EXT-002; no paid service used/available).

## Remaining release blockers and issues

### 1. P0 — Live voice start still crashes the installed app

Human retry on installed `63b2dd1` at 17:42:50 crashed the app (pid 20868) with:
- `EXC_BAD_ACCESS / SIGSEGV` in `objc_release` → `AutoreleasePoolPage::releaseUntil` → `objc_autoreleasePoolPop` on the **main thread**, inside a Swift concurrency job (`swift::runJobInEstablishedExecutorContext`).
- Crash report: `~/Library/Logs/DiagnosticReports/Thozha Preview-2026-12-15-174250.ips`
- Same signature on `2c8fb62` at 17:14:34: `~/Library/Logs/DiagnosticReports/Thozha Preview-2026-12-15-171434.ips`
- User report: "same issue -> screen recording thingy is crashing." The exact UI action (mic start vs a Settings/Screen-Recording-related action) was not confirmed before stopping.

Earlier `2c8fb62` crash at 16:42:34 (`Thozha Preview-2026-12-15-164237.ips`) was different and is fixed by `63b2dd1`:
- `SIGABRT` / uncaught `NSException` from `AVAudioPlayerNodeImpl::StartImpl` (`AVAE_CheckNodeHasEngine`) while the main thread was in `VoiceEngine.buildGraph` → `engine.attach(player)` and a second `connectVoice` was in `preflightFullDuplex` → `start` → `player.play()`.
- Root cause: `VoiceEngine.preflightFullDuplex` is nonisolated async (runs off MainActor) and `connectVoice` had no single-flight guard, so overlapping voice-start attempts mutated the same `AVAudioEngine`.
- Fix already committed in `63b2dd1`: engine graph/start/stop/play methods marked `@MainActor`; `connectVoice` guarded by `voiceConnecting`, sets/checks a `connectToken` across awaits, and cancels cleanly.

Next investigation for the remaining `objc_release` crash:
- Reproduce with a single mic click on `63b2dd1` and capture the full main-thread/Swift task context; the release crash report hides Swift frames. Use a debug build or add signposts/logging around `connectVoice`, `preflightFullDuplex`, `voice.start()`, `LiveSession.connect()`, and `onLive` callbacks.
- Check for use-after-free/over-release in `LiveSession` callbacks, `onEvent`/`onMic` closure capture, `AVAudioEngine` deallocation, or SwiftUI/SceneKit state. Recent `683ab8e` changes added Live usage/`onLive` handling and may be relevant (but no direct stack evidence yet).
- Do **not** ship or distribute `63b2dd1` until live voice starts, speaks, wakes by word and ignores unaddressed speech without crashing.

### 2. Human-assisted voice acceptance (blocked by issue 1)

- Earlier accepted scenarios on `315d503`: local mic meter, English, Tamil/Tanglish, interruption, audible playback confirmed by Vijay.
- Remaining: wake-word mode, unaddressed/ambient speech rejection, third-party "stop listening" rejection, wider pronunciation, speaker confirmation on the current build. Retest after fixing issue 1.
- Installed app was left crashed/stopped; app data `~/Library/Application Support/Thozha Preview` shows `setup.json` (`completed: false`, `stage: 8`, watching="continuous" default, `language: tamil`). Do not reset user data.

### 3. Distribution / Gatekeeper (EXT-002)

- `spctl --assess --type execute` rejects the locally signed app and `spctl --assess --type open` rejects the DMG; `stapler validate` reports no ticket.
- **Friends-only Beta 1 distribution is not authorized yet.** Developer ID signing + notarization require Apple credentials/paid membership, which were explicitly out of scope ("no paid services"). Do not advise quarantine-removal commands, disabling Gatekeeper or bypassing macOS security. Revisit only if owner provides Developer ID/notarization credentials or explicitly changes the distribution plan.
- An authenticated GitHub Release/prerelease could host the DMG and SHA-256 later, but Gatekeeper would still reject it until notarized.

### 4. Release documentation not finalized

Existing docs still reference the old `08482b2` artifact and must be updated only after the voice crash is fixed:
- `commercial/docs/CLOSED-BETA-GUIDE.md` — installation/onboarding, currently warns 08482b2 is blocked.
- `commercial/docs/DISTRIBUTION.md`, `commercial/docs/RELEASE-RUNBOOK.md`, `commercial/docs/PREVIEW-SETUP-DRAFT.md`.
- No separate Gemini BYOK configuration guide was created in this session.
- Known limitations/privacy information exists across `KNOWN-LIMITATIONS.md`, `KNOWN-LIMITATIONS.md`, `CLOSED-BETA-GUIDE.md`, `BETA-ISSUE-REGISTER.md`; needs final pass for Beta 1.
- `BETA-ISSUE-REGISTER.md` / `CAPABILITY-OWNERSHIP.md` / `PROGRESS-LEDGER.md` were **not** yet updated with the 63b2dd1 crash/fix evidence.

### 5. Existing open items unchanged

- Firefox/Safari companion packages unsupported (BROW-002); Chromium/Dia only.
- Visual live recovery, screen-recording and permission flows previously verified, but current crash may involve Screen Recording UI — recheck once voice crash is fixed.
- T-01…T-04 direct `ComputerToolService` click/key/menu/scroll/drag/focus coverage remains partial.
- Legal/IP, production licensing/payments, clean-machine onboarding and public-sale gates remain separate.

## Exact resume sequence

1. Confirm branch and `git status`; preserve installed rollback `2c8fb62`, untracked `commercial/.build/`, stashes and worktrees.
2. Reproduce the live voice `objc_release` crash on installed `63b2dd1` using a single clean start (check both mic start and any Screen Recording/Setup action). Record exact UI step and crash timestamp.
3. Diagnose and fix with a debug build or focused logging; add a regression test where possible. Run `swift test --package-path commercial/app` (last pass 428/428) and the relevant installed self-tests.
4. Commit the fix as a new source checkpoint; rebuild with `commercial/tools/build_preview.sh --build-only --dmg`; audit built and mounted DMG; preserve rollback; install exact candidate; rerun human wake-word/ambient/speaker acceptance.
5. Re-run Gatekeeper/notarization check; if still local-signed, keep distribution blocked and state it honestly.
6. Update release docs, issue register, ownership ledger, progress ledger and evidence; replace stale `beta1-2c8fb62` artifacts; commit docs/evidence; push `codex/commercial-integration` to `markthozha` as the final published checkpoint.
