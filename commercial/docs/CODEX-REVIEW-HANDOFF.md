# Codex review handoff

Base checkpoint: `d497eae` (branch `codex/commercial-integration`). The implementing commit is the one that adds this file.

## Implemented
- `SetupStore.reopen(at:)`: Repair Setup reopens at a stage and keeps conversations, credentials and preferences.
- `SetupReadiness.enabling` and `SetupReadiness.outstanding`: skip handling and a list of unverified checks.
- `AppModel.runSetupChecks()` replaces `runLiveChecks()`. It makes no generation request. The Gemini credential check uses the models-list GET only. The microphone check runs the local full-duplex preflight. Accessibility, automation, Screen Recording and notification states come from real permission state. The browser check needs both pairing and a live connection. The coding-agent check uses CLI sign-in status or key presence.
- `AppModel.playSpeakerTest()` and `confirmSpeakerHeard()`: the speaker check is verified only after the user confirms they heard the tone.
- `AppModel.repairSetup()` and a Repair Setup button in Settings → Profile.
- `autoStartVoiceIfEnabled` now requires microphone permission and a passing `preflightFullDuplex` before voice starts.
- `LiveChecks` in `SetupViews.swift` was rewritten. It has per-capability opt-out toggles and shows Verified, Action required, Failed or Skipped, each with an action button. It rechecks automatically when the app becomes active after the user returns from System Settings.
- The Ready summary no longer treats a present key as voice readiness.

## Changed files
- `ThozhaCore/Setup.swift`
- `ThozhaPreview/AppModel.swift`
- `ThozhaPreview/SetupViews.swift`
- `Tests/ThozhaCoreTests/RepairSetupTests.swift` (new)
- this document

## Tests
- Full Swift suite: 396 tests, 0 failures. This is unit-level; it is not live acceptance.
- `commercial/tools/build_preview.sh --build-only` succeeded. The bundle audit reported no failures. The warnings were the dirty tree, no Team ID, and no notarization.
- Not run: the browser Node suite, the localhost fixture and any interactive onboarding on screen.

## Not done
- BETA-ISSUE-REGISTER.md items AUD-01 to AUD-16 and T-01 to T-04 (false success, duplicate action, visual grounding and similar) were **not** reconciled in this pass. They remain open.
- `SetupReadiness.canFinish` is not yet enforced on the "Done" button. The user can still advance, and the Ready summary is advisory.
- The stash draft was not applied.
- The new UI (toggles, Repair Setup flow, auto-recheck) has had no live UI test.
- The app was **not installed**. The installed Preview is still `cb5a2ce`, and the rollback bundle `~/Applications/Thozha Preview.rollback-38d07e0-before-cb5a2ce.app` is untouched.
- The built candidate is in a temp directory and will not persist.

## Known limitations and required human acceptance
- Vijay must grant microphone access, hear the speaker tone, and confirm no-charge quota in Google AI Studio before any inference test.
- Dia/Chrome pairing and Gemini-driven page actions need live acceptance.
- Developer ID signing and notarization are external requirements.

## Independent review procedure
1. Run `cd commercial/app && swift test` and expect 396 tests to pass.
2. Run `commercial/tools/build_preview.sh --build-only` and `python3 commercial/tools/audit_preview_bundle.py <bundle>`.
3. With a temporary `THOZHA_PREVIEW_HOME`, launch the build, open Setup → Checks and confirm no network generation occurs. Deny the microphone, return from System Settings and confirm the check refreshes. Confirm the speaker check only turns Verified after "I heard it".
4. Open Settings → Profile → Repair Setup and confirm conversations and keys survive.
