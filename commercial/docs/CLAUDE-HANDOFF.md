# Claude implementation handoff

Updated: 15 December 2026, 09:27 Asia/Kolkata

## Repository checkpoint

- Repository: `/Users/vijay-25589/Projects/Thozha-3.0`
- Branch: `codex/commercial-integration`
- Latest code integration: `f909e42` (`Model setup readiness and permission recovery`); current branch is synchronized to `markthozha` with this documentation-only handoff descendant.
- Remote: `markthozha` → `https://github.com/vijayraghavan66/markthozha.git`
- The main branch is pushed to `markthozha`. Tracked working tree is clean; preserve untracked `commercial/.build/`.
- A root implementation draft is safely preserved in `stash@{0}` (`cd0fcde832a5a61bcfc4fc6fcb8b027b0dc27c84`); it touches `Setup.swift`, `AppModel.swift`, `VoiceEngine.swift`, and `SetupTests.swift`. It overlaps newer committed work and must be reviewed selectively, not applied wholesale. `stash@{1}` is an older task-event bridge preservation; leave it untouched.
- Three clean implementation worktrees remain available: audio `b9abb40` at `/private/tmp/thozha-audio-implementation`; onboarding `08efb00` at `/private/tmp/thozha-onboarding-implementation`; credentials `50ea400` at `/private/tmp/thozha-credentials-implementation`. Their equivalent commits are already integrated into main as `433a78c`, `f909e42`, and `bb82d7f`. No subagents remain active.

## Architecture and decisions

- Commercial is the independent Swift app under `commercial/app`; do not modify the Personal app or its data.
- `SetupStore` persists user selections in `setup.json`; functional readiness must remain transient and be recalculated from actual permission/provider/device checks. Do not equate saved preferences or a present key with readiness.
- Keychain service is `com.vijayraghavan.thozha.preview.credentials`, account `gemini`. `KeychainStore.insertIfAbsent` is the non-overwriting migration primitive. Development JSON is Preview-only and requires explicit opt-in; release editions reject it.
- The extension/native host never receives provider credentials. Browser tests must remain app-authorized, tab-scoped and bounded; use only the named localhost fixture and do not inspect unrelated pages or employer data.
- Do not reset TCC, change MDM, bypass Gatekeeper, transmit audio/screen content without the user’s explicit action, or make a billable inference without an explicit free-tier/budget authorization.

## Completed implementation in `f909e42`

- **Provider readiness:** `ProviderReadiness` in `ThozhaCore/Gemini.swift` separates credential validation from inference allowance. `checkGeminiProviderReadiness` uses only the models-list GET. A 200 validates the credential but leaves inference allowance `.unknown`; inference requires explicit `.confirmedNoCharge` or `.paidUsageAuthorized`. It distinguishes missing, Keychain access required, unverified, validated and rejected. No value is returned or logged.
- **Audio source fix:** `VoiceEngine.start` now configures voice processing before preparing/materializing the I/O AudioUnit. This addresses the exact `-10849` ordering failure and reports stage-specific errors with cleanup. `-10849` is `kAudioUnitErr_Initialized`; mic authorization failure is separate (`-10847`). Apple's docs note that [`prepare()`](https://developer.apple.com/documentation/avfaudio/avaudioengine/prepare%28%29) preallocates engine resources and [`setVoiceProcessingEnabled`](https://developer.apple.com/documentation/avfaudio/avaudioionode/setvoiceprocessingenabled) configures I/O voice processing. Local `preflightFullDuplex()` captures no persisted/transmitted audio and uses no provider. `playLocalTestTone()` is output-only and local.
- **Setup model/permission helpers:** `SetupCapability`, `SetupCheckState`, `SetupCheck`, `SetupReadiness.canFinish`, and backward-compatible `SetupState.enabledCapabilities` exist. Permission state refreshes on app activation. Denied mic/notification/automation/screen-recording requests route to the corresponding System Settings pane instead of repeating an ineffective request.
- **Credential migration:** The app’s “Copy keys to Keychain” action was run with user authorization. It reported the Gemini Keychain item already existed and left it unchanged; the development file was retained. The `devCredentialStore` preference was deleted and `THOZHA_DEV_CREDENTIALS` is not set.
- **Focused tests after integration:** **41/41** across `AudioPreflightTests`, `CredentialCacheTests`, `DevelopmentSecretStoreTests`, `ProviderReadinessTests`, and `SetupTests`; debug package build completed. No full suite or final Preview build has been run after these commits.
- Earlier baseline at app source `cb5a2ce`: full Swift **378/378**, browser companion **35/35 Node + 4/4 local fixture**, Manifest V3 validation passed. Those are pre-change baselines, not verification of `f909e42`.

## Release-blocking work still open

### P1 — Onboarding is not yet wired to the readiness model

`Setup.swift` and `AudioDevices.swift` are updated, but `SetupViews.swift` and `AppModel.swift` still use the old flow. `LiveChecks.onAppear` calls `runLiveChecks()`, which sends a real Gemini generation and may call the selected reasoning provider without a free-tier/budget confirmation. The wizard can continue through Permissions, Checks and Done without confirmed functional outcomes; the Ready summary treats a present Gemini key as voice readiness. Existing Settings → Profile “Run setup again” restarts the full flow; there is no targeted **Repair Setup** UI yet.

Integrate the new capability selections/results into `SetupViews` and `AppModel`: no automatic generation; no voice auto-start without microphone permission and successful full-duplex preflight; show **Verified**, **Action required**, **Failed** and **Skipped** with recovery actions; gate completion on functional results or an explicit skip; add Repair Setup starting at permission/check stages without resetting conversations, credentials or preferences. Keep credential validation non-generative. Only make an inference test available after explicit confirmation of no-charge quota or an authorized spend cap.

### P1 — CoreAudio runtime verification is still pending

The source ordering fix is implemented. The installed app is still the older `cb5a2ce`, and the full-duplex preflight safely returned `permission_required` because microphone TCC is not granted. No mic capture occurred. After the user grants mic permission, run the local `audio-full-duplex-preflight`, verify real input-buffer arrival/voice processing, then run the local speaker tone and have Vijay confirm he heard it. Neither test sends audio to Gemini.

### P1 — Keychain-only runtime verification is pending

The installed process was launched before `devCredentialStore` was disabled and still shows the development-file backend. Restart after integrating the setup changes, confirm Settings says Keychain, then use **Verify saved key** (models-list only) and confirm the key is available. The existing Keychain entry was not overwritten; development JSON remains unchanged. Do not print, copy to chat, or replace the credential.

### P1 — Free-tier inference availability is unknown

No model generation has been made since the morning checkpoint. A successful models-list check does not establish free-tier quota or billing. Vijay must inspect the key’s Google AI Studio project quota/billing and confirm no-charge inference before any generation is tested. Do not infer free tier from the key or model list.

### P2 — Interactive acceptance still needs Vijay

- Microphone TCC is currently unauthorized. The installed app showed CoreAudio `-10849` and `Listen on launch` enabled; do not rely on the old build’s auto-start. Guide Vijay to enable **Thozha Preview** under System Settings → Privacy & Security → Microphone after the corrected app presents its request.
- Fresh-profile onboarding must cover denied permission, returning from System Settings, app restart, successful recovery, keychain verification, speaker/mic tests, Accessibility, optional Screen Recording, browser pairing/reachability, automation and coding integration.
- Dia previously passed pairing/openTab/cancel/reconnect against the local fixture. Gemini-driven page click/form and independent outcome verification remain unverified. Do not use unrelated tabs.
- Firefox 161 native AX was safely skipped because first-run Terms of Use require human acceptance; Safari has no verified isolated profile path. Do not accept legal terms on Vijay’s behalf.
- Direct `ComputerToolService` coverage remains partial for click/key/menu/scroll/drag/focus. The guarded TextEdit fixture skipped because TextEdit was already running.

### Distribution — blocked outside implementation

- Installed Preview: `/Users/vijay-25589/Applications/Thozha Preview.app`, version `0.1.0`, checkpoint `cb5a2ce`; main/Pointer SHA-256 `bfd7f3803b5f6354fbd0f57b71116491f0b4eb04b9ccdb4601ee162ede61609d` / `1d21b3355129c8b5eac9883ec6dd73a5205f45183dd729e78e3adb97343845af`.
- Rollback: `/Users/vijay-25589/Applications/Thozha Preview.rollback-38d07e0-before-cb5a2ce.app`, independently audited. Keep both until the corrected candidate passes.
- Candidate is locally signed without a Team ID. Apple Developer ID/notarization credentials are unavailable; no DMG was made. Do not bypass Gatekeeper.

## Important source entry points

- `commercial/app/Sources/ThozhaPreview/SetupViews.swift`: `Onboarding`, `LiveChecks`, `SettingsView`, `PermissionsPanel`, `AudioPanel`, `DevelopmentCredentialsPanel`.
- `commercial/app/Sources/ThozhaPreview/AppModel.swift`: `finishOnboarding`, `runLiveChecks`, `restartOnboarding`, `autoStartVoiceIfEnabled`, `startVoice`, `connectVoice`, `validateStoredKey`, `toggleMicTest`.
- `commercial/app/Sources/ThozhaPreview/VoiceEngine.swift`: `buildPlayback`, `buildFullDuplex`, `start`, `preflightFullDuplex`, `playLocalTestTone`, `startMeter`.
- `commercial/app/Sources/ThozhaPreview/AudioDevices.swift`: `Permissions.refresh`, microphone/accessibility/automation/screen-recording request and Settings-routing helpers.
- `commercial/app/Sources/ThozhaCore/Setup.swift`: setup stages, enabled capabilities, transient result policy, persistence.
- `commercial/app/Sources/ThozhaCore/Gemini.swift`: `ProviderReadiness`, `checkGeminiProviderReadiness`.
- `commercial/app/Sources/ThozhaCore/Keychain.swift`: `KeychainStore`, `insertIfAbsent`, `CachedSecretStore`.
- `commercial/app/Tests/ThozhaCoreTests/SetupTests.swift`, `AudioPreflightTests.swift`, `ProviderReadinessTests.swift`, `CredentialCacheTests.swift`, `DevelopmentSecretStoreTests.swift`.
- `commercial/docs/BETA-ISSUE-REGISTER.md`: Freebuff AUD-01…AUD-16 and remaining T-01…T-04 audit findings.

## Security and verification notes

- No credential value was exposed. Development file remains owner-only (0600 in 0700 parent); Keychain item exists and migration retained both stores.
- No Gemini generation, microphone capture, screen capture, or speaker tone playback occurred in this handoff phase. The local audio preflight required mic permission and correctly returned `permission_required`.
- One earlier global CUA `getState` emitted browser tab metadata from unrelated tabs. No unrelated tab was opened, navigated, read, or acted on. Do not repeat global browser inventory; use targeted `cua.getApp("Thozha Preview")` and direct browser APIs scoped to the disposable localhost fixture.
- No development continuation scheduler is configured. No subagents remain active; implementation worktrees are clean and preserved.

## Exact next steps

1. Finish AppModel/SetupViews integration of readiness and recovery; remove auto-generated `ping` requests from setup.
2. Add Repair Setup and tests for preserved profile data/preferences plus missing, denied, returned, restarted and recovered permissions.
3. Gate voice start on mic permission and successful `preflightFullDuplex`; surface CoreAudio stage errors. Add explicit local speaker tone and user-heard confirmation.
4. Run the fresh profile fixture in a temporary `THOZHA_PREVIEW_HOME`; test no-key/denied recovery, Keychain-only startup, browser/automation/coding status, and explicit optional skips without modifying TCC or real profile data.
5. Run focused tests as changes land, then the complete suite once. Build only with `commercial/tools/build_preview.sh --build-only`, audit the exact bundle, install only after checks pass, preserving the current `cb5a2ce` rollback.
6. Ask Vijay to approve microphone in macOS when prompted and confirm Google AI Studio no-charge quota before any Gemini inference. Then conduct interactive voice, conversation, computer-control and localhost browser fixture acceptance.
