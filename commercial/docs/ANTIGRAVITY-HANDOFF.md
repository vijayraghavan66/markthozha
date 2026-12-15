# Thozha Commercial — Antigravity Handoff

Captured 2026-12-15 (Asia/Kolkata). This is a factual continuation note, not a release certification.

## Checkpoint and workspace

- Repository: `/Users/vijay-25589/Projects/Thozha-3.0`
- Branch: `codex/commercial-integration`
- Source HEAD before this handoff: `2563198d836f16d1a4998fe25f5b3a40747bd54b` (`Verify direct text entry via saved fixture bytes`).
- Tracked working tree was clean. Preserve untracked `commercial/.build/`; do not clean it.
- Existing stashes (preserved): `lead onboarding/audio draft before isolated implementation`; `preserve task-event bridge before Gemini worktree`.
- Existing linked worktrees and their branches/commits were left untouched. See `git worktree list --porcelain`; do not prune them during takeover.
- No test/build/fixture process was active at handoff. The Thozha Preview UI process was not present. Existing Thozha native-host helper processes and Thozha Setup gateway supervisor were left running to avoid disrupting the user’s browser/setup environment.
- Current source HEAD must be committed/pushed together with this handoff. Push only `codex/commercial-integration` to remote `markthozha` (`https://github.com/vijayraghavan66/markthozha.git`), never `origin`.

## Installed and candidate builds

- Installed at `~/Applications/Thozha Preview.app`: version `0.1.0`, build `dfc61e1`; executable SHA-256 `32c3443aba84c0bea01c3e493acf9d1379801a99a5220b6a6aecac78f4c40b01`.
- Latest source candidate: build `2563198`, version `0.1.0`, at `/var/folders/qg/999j8n7s6rg9w4xmdzv1ywx00000gp/T/thozha-preview-build.60Zhoa/Thozha Preview.app`. It was built using `commercial/tools/build_preview.sh --build-only`, **not installed, independently audited, or live-tested**. Do not call it the installed/accepted candidate.
- Rollback bundles preserved: `~/Applications/Thozha Preview.rollback-819e0c7-before-43c26c3.app` and `~/Applications/Thozha Preview.rollback-43c26c3-before-dfc61e1.app`, plus older bundles. Do not replace or delete them.
- Signing/notarization remain deferred external distribution requirements; no paid developer membership or Gatekeeper bypass is authorized.

## Verified runtime evidence

These results came from the installed app and authorized disposable acceptance, not mocks:

- Onboarding/Repair Setup was completed in the actual app. Keychain Gemini model-list check, a user-confirmed no-charge Free-tier Gemini response, Gemini Live output, local microphone capture, and speaker tone were verified. Vijay confirmed hearing the tone and the spoken reply. Optional Screen Recording was deliberately skipped/disabled; do not mark it verified.
- CoreAudio -10849 did not recur in the accepted microphone capture. The fix was exercised on this Mac with microphone permission; retain the exact initialization and cleanup changes already in source. This is one hardware session, not extended hardware stability evidence.
- Live Gemini voice covered English, Tamil/Tanglish and interruption. Calculator `2+2` displayed `4`; a front-app visual check and Vijay independently confirmed the display before Calculator was closed. Gemini calls were within the user-confirmed Free tier; do not enable paid/cross-provider fallback.
- Dia extension v0.1.6 against the authorized localhost disposable fixture: open tab; click advanced fixture state/revision 1; fill/save “Acceptance note”/revision 2; cancellation before first action and at first action boundary left fixture state unchanged; reconnect remained paired/connected. No unrelated tabs were enumerated. Fixture server and temporary acceptance token were removed afterward.
- Actual Codex CLI coding acceptance in disposable workspaces: generated a word counter and passed 3 sandboxed tests; fixed a seeded defect and passed 1 test; cancellation left zero child processes. Usage report recorded provider none and zero API calls.
- Calculator direct tool acceptance: 9/9 arithmetic cases showed independently checked results; a real All Clear click changed display `684` to `0`. That observation exposed and led to a fix for local AX display-value fingerprinting.
- Sanitized Diagnostics UI export: 97 rows in `/tmp/thozha-sanitized-traces-315d503.json`; allowlisted schema contained no instruction, target/window/app/bundle, conversation/task, or page-text fields.
- Personal TextEdit direct-tool probe is **not accepted** (details below). The user saved/closed their TextEdit document for the probe; do not open or inspect any restored iCloud/user document.

## Changes and last test evidence

- `315d503`: same-key Gemini model fallback for readiness test and explicit quota messaging; avoids cross-vendor fallback.
- `7527567`: Calculator `AXScrollArea` edit-field display value is hashed locally for post-action state comparison; raw display content is not persisted/returned. Regression: `testClickOutcomeFingerprintDetectsLocalEditFieldDisplayChange`.
- `819e0c7`: avoids redundant launch of an already-running app during focus acquisition; rechecks focus and requires unique-window acknowledgement.
- `ac1b747`: native field typing uses keystrokes rather than setting AXValue (which can change visible text without marking a document dirty); out-of-process Save/Open panel behavior remains supported; save verification uses file modification time.
- `dfc61e1`: TextEdit self-test targets the observed text area and reports actual status/summary.
- `2563198`: self-test continues from an AX `.unverified` type result to independently inspect saved fixture bytes; this improves the harness and does not make an unverified action pass.
- Last reported suite evidence: 398/398 Swift acceptance/regression checks passed on source candidate `2563198`; browser 35/35 Node + 4/4 fixture; release tooling 12/12; provenance check PASS (148 Swift files, no third-party packages). Do not rerun these suites just to refresh the handoff.
- Direct TextEdit service acceptance on installed `ac1b747` failed at typing because the AX field value was not exposed for confirmation. The `2563198` harness change subsequently passed the suite by allowing a saved-file byte postcondition, but no live direct TextEdit retest or installation of `2563198` occurred. Treat direct TextEdit interaction as unresolved/unverified, not fixed by a green harness.

## Gate status

1. **Install/onboarding:** actual setup flow completed on installed `dfc61e1`; core enabled checks passed. Optional Screen Recording was skipped. A fresh-profile denial/restart/recovery matrix was not repeated in this final acceptance session.
2. **Voice:** actual mic capture, tone, Gemini Live English/Tamil/Tanglish and interruption passed in one session. CoreAudio fix was exercised on hardware. Long-duration/repeated reconnect stability remains unverified.
3. **Native computer control:** Calculator direct interactions verified, including independent visible result and state-change fingerprint. TextEdit scroll/click/type/save path remains unresolved/unverified as described above.
4. **Browser:** bounded Dia v0.1.6 isolated-fixture click/form/cancel/reconnect checks passed. Do not infer acceptance for Firefox/Safari or arbitrary production pages.
5. **Unfamiliar multi-step intelligence:** no adequate live evidence in this handoff record to claim the broad gate passed. Continue bounded disposable-fixture scenarios and require independent postcondition checks.
6. **Coding delegation:** Codex CLI generation, bug-fix, sandboxed test and cancellation checks passed in disposable workspaces.
7. **Reliability/privacy/security:** cancellation and sanitized export evidence above passed. Screen Recording optional skip, TextEdit gap, and lack of prolonged soak leave this gate partially verified.
8. **Final local candidate/publication:** not complete. `2563198` is not audited/installed/live-accepted. This handoff commit must be pushed; do not claim final release readiness.

## Outstanding defects / exact limitations

- **TextEdit direct tool:** observed AX text field value was unavailable to the verifier, so post-action text could not be confirmed. Earlier AXValue writes could leave a document clean; `ac1b747` switched typing to keystrokes, but the installed direct test still failed to obtain AX confirmation. `2563198` changes only the self-test to independently inspect saved bytes after `.unverified`; live app/service behavior remains unresolved. Reproduce only in a newly created disposable local file/window and verify bytes plus visible content. Never touch user/iCloud documents.
- **General multi-step intelligence:** insufficient held-out live evidence to claim unfamiliar objective planning/adaptive recovery passed. Use the existing installed pipeline with authorized disposable native/browser fixtures, record actions and independent outcomes.
- **Fresh onboarding denial/recovery matrix:** not rerun in this final session; prior actual onboarding success does not prove all denial/restart branches.
- **Screen Recording:** intentionally skipped; user-facing setup should remain accurately optional/action-required if that capability is enabled.
- **Candidate promotion:** build `2563198` has automated tests but no independent product audit, install, or runtime acceptance. Latest installed build remains `dfc61e1`.
- **Distribution:** unsigned/local Preview only; Developer ID signing/notarization and clean-machine distribution are deferred. Do not bypass Gatekeeper.

## Source entry points

- `commercial/app/Sources/ThozhaApp/Setup/SetupChecks.swift` and related onboarding/settings sources: setup readiness and repair checks.
- `commercial/app/Sources/ThozhaApp/Audio/` (locate the existing session manager/startup implementation): CoreAudio initialization, permission and cleanup fix.
- `commercial/app/Sources/ThozhaApp/Computer/ComputerToolService.swift`: focus, click/type, action verification and UI accessibility observations.
- `commercial/app/Sources/ThozhaApp/Acceptance/SelfTest.swift`: deterministic acceptance harness; current TextEdit handling change is harness-side and does not establish live acceptance.
- `commercial/browser-extension/` and `commercial/app/Sources/ThozhaNativeHost/`: paired Dia companion and native host; do not broaden tab access.
- `commercial/docs/BETA-ISSUE-REGISTER.md`, `commercial/docs/CAPABILITY-OWNERSHIP.md`, `commercial/docs/FINAL-ACCEPTANCE-315d503.md`: reconcile status with this later evidence before closure.
- Build only when the user’s freeze is lifted, using `commercial/tools/build_preview.sh --build-only`. Preserve the installed app and rollbacks until a candidate is explicitly accepted for replacement.

## Credentials, data, privacy and authorization

- Do not print, copy, migrate, remove, or overwrite keys. Production credential access must remain Keychain-only. The development credential file and Keychain contents were not exposed in this handoff.
- Gemini inference in this acceptance was user-confirmed Free tier; no paid API use was authorized. Live audio/visual input was explicitly used for the disposable acceptance only.
- Browser acceptance was restricted to the user-authorized disposable localhost fixture. Never enumerate unrelated tabs or inspect employer/client data.
- Preserve conversations, user settings, credentials, `.build`, stashes, worktrees, and rollback bundles. Do not alter MDM, Gatekeeper, or macOS security controls.

## Exact continuation sequence

1. Confirm current branch and clean tracked state; preserve untracked `commercial/.build/`, stashes, and all linked worktrees. Do not prune or reset.
2. Push source HEAD `2563198d836f16d1a4998fe25f5b3a40747bd54b` plus this handoff commit to `markthozha codex/commercial-integration`.
3. Start with the unresolved isolated TextEdit direct-tool path; identify whether failure is focus, keystroke delivery, save, or verification using only a disposable local document. Keep the implementation truthful if AX cannot independently verify.
4. Complete held-out multi-step native/browser objectives with explicit independent postconditions; then test onboarding denial/recovery branches only in a genuinely separate profile.
5. After these focused gaps pass, run the agreed final regression once, build an isolated candidate, independently audit it, and perform a controlled install preserving the current app and rollbacks. Do not promote solely on unit/self-test results.
6. Reconcile every row in `BETA-ISSUE-REGISTER.md`, record evidence states in `CAPABILITY-OWNERSHIP.md`, and distinguish local technical readiness from signing/notarization and public distribution.
