# Codex review handoff

Base checkpoint: `d497eae` (branch `codex/commercial-integration`). Installed candidate: `f3b00ce` (clean tree at build).

## Implemented
- Repair Setup: `SetupStore.reopen(at:)`, `AppModel.repairSetup()`, Settings → Profile button. Conversations, credentials and preferences are kept.
- `AppModel.runSetupChecks()` makes no inference request. Gemini uses the models-list GET only; the microphone uses the local full-duplex preflight; permissions come from real state; browser needs pairing and a live connection; coding agent uses CLI sign-in or key presence. Speaker check is Verified only after the user confirms the tone.
- **Completion gating (new):** `AppModel.setupResults` / `setupCanFinish` use `SetupReadiness.canFinish`. The Checks and Done stages disable Continue until every enabled capability is Verified (skipped capabilities are turned off with their toggle), and `finishOnboarding()` refuses to complete otherwise. Toggling a capability reruns checks.
- Voice auto-start requires microphone permission and a passing preflight. The Ready summary no longer treats a saved key as voice readiness.

## Issue register reconciliation (BETA-ISSUE-REGISTER.md)
- AUD-01 to AUD-16: the register already records each as Verified or verified-not-a-defect, with regression tests. I did not re-audit them and made no code change for them. The full suite still passes.
- ONBOARD-001: UI/AppModel wiring and finish gating are now done. Live UI acceptance is not done.
- AUDIO-001 and CRED-003: source fixes are installed in `f3b00ce`. Runtime verification needs mic permission and a Keychain-only restart check (see below).
- **Still open (not fixed):** T-01 to T-04 direct tool-action coverage for click, key, menu, scroll, drag and focus, plus singleton isolation. Visual recovery and browser page tasks are unit-tested only.
- Not applied: `stash@{0}` lead draft.

## Tests and builds
- Full Swift suite: 396/396, 0 failures, run after the gating change. Unit-level only.
- Not rerun: browser Node suite and localhost fixture (extension source is unchanged).
- `build_preview.sh --build-only` → bundle audit: no failures. Warnings: no Team ID, not notarized.
- The installed app launched (PID 58801, `--no-auto-listen`). The `sim-reliability` self-test printed no output, so I did not count it as passed.
- No live onboarding UI run, no microphone, no Gemini inference, no paid request.

## Installed version and rollback
- Installed: `~/Applications/Thozha Preview.app` = `f3b00ce` (local signature, no Team ID).
- Rollback: `~/Applications/Thozha Preview.rollback-cb5a2ce-before-f3b00ce.app`. Earlier rollbacks and `commercial/.build/` are untouched.

## Known limitations / required human acceptance
- Vijay must grant microphone access, hear the speaker tone and run spoken English/Tamil/Tanglish, wake-word, PTT and interruption cases.
- Vijay must confirm no-charge Gemini quota before any inference or visual test.
- Confirm Settings reports Keychain storage after this restart, then use "Verify saved key".
- Dia/Chrome page actions, Firefox terms consent and Safari remain unaccepted.
- Developer ID signing and notarization are external; no DMG was made.

## Independent review procedure
1. `cd commercial/app && swift test` → expect 396 passing.
2. `commercial/tools/build_preview.sh --build-only`, then `python3 commercial/tools/audit_preview_bundle.py <bundle>`.
3. With a temporary `THOZHA_PREVIEW_HOME`, open Setup → Checks. Confirm no generation request is made, that Continue stays disabled while an enabled check is unverified, and that it enables after verification or opting out.
4. Deny the microphone, return from System Settings and confirm the check refreshes automatically.
5. Settings → Profile → Repair Setup: confirm conversations and keys survive.

## Final acceptance update — 315d503 (15 December 2026)

The installed Preview is now 315d503, locally signed, audited, and backed up as `Thozha Preview.rollback-423da73-before-315d503.app`. Repair Setup completed in the installed UI. Actual Gemini/voice, Dia isolated browser actions/cancellation/reconnect, Codex CLI build/fix/cancel, and sanitized Diagnostics export evidence is recorded in `commercial/docs/FINAL-ACCEPTANCE-315d503.md` and the superseding section of `BETA-ISSUE-REGISTER.md`.

Final regression suite: Swift 396/396, browser 35/35 Node + 4/4 fixture, release tooling 12/12, provenance 148 Swift files/0 third-party packages. Remaining: comprehensive direct `ComputerToolService` action fixtures (the scroll/click CLI harness hung and TextEdit surfaced a pre-existing iCloud window, left untouched), Firefox/Safari packaging, long soak, parity benchmark, independent security review, and Developer ID/notarization. Gatekeeper rejects the local signature; do not distribute or bypass it.
