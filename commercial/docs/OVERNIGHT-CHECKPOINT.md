# Thozha overnight continuation checkpoint

Updated: 15 December 2026, 02:46 Asia/Kolkata
Branch: `codex/commercial-integration`
Latest published source: `7e400ea`

## Current source changes

Already published in `84a664b`:

The Firefox safe-skip harness, diagnostics privacy clarification/export regression, cancellation-aware computer wait, and reconciled issue/checkpoint docs are pushed.

Uncommitted implementation/evidence changes:

- `commercial/app/Sources/ThozhaAX/ComputerToolService.swift`: `computer.wait` now checks both task cancellation and the task cancellation signal at most 100 ms apart.
- `commercial/app/Tests/ThozhaCoreTests/AgentToolsTests.swift`: directly verifies a running `computer.wait` returns cancelled promptly.
- `commercial/app/Sources/ThozhaPreview/SelfTest.swift`: adds a direct TextEdit `ComputerToolService` fixture that refuses to proceed when TextEdit is already running and requires one uniquely owned fixture window before each action.
- `commercial/docs/BETA-ISSUE-REGISTER.md`: adds verified TOOL-001 and updates the test-quality reconciliation; remaining direct action-surface coverage is still partial.
- Preserve untracked `commercial/.build/`.

## Verification

- Full Swift suite on this working tree: **378/378 passed**. Focused `AgentToolsTests`: **15/15**; diagnostic-export tests: **7/7**; planner/visual-recovery suite: **19/19**.
- Native Firefox AX fixture: **skipped safely**. Firefox 161 launched only with the disposable profile and exposed the local fixture window, but displayed first-run Terms of Use. The harness did not accept terms or click controls; no provider request was made. No Firefox process remained afterward.
- Browser companion source is unchanged: latest verified **35/35 Node + 4/4 local fixture**; Manifest V3 validation passes.
- Official `7e400ea` build/audit passed before the new direct TextEdit self-test. Provenance: 144 Swift files, zero third-party packages. Bundle main/Pointer hashes `941750d79e28560049f2e5f0954c5288bfaffac00f4fdc1e1df05d54ac91b6c3` / `45480f1278dc85dac5672b3c2c5720b83c965508330f96aa53731c180ee4fbee`. Offline smoke, permission probe and local visual capture/OCR pass with zero provider requests; Firefox fixture skips safely on Terms. The exact candidate is signed locally without a Team ID and is not distributable.
- The direct ComputerToolService TextEdit fixture compiled in the debug target but safely skipped at runtime because TextEdit was already running; it left the process and windows untouched. Re-run only when TextEdit is not running, against its disposable document. Full Swift suite: **378/378**.

## Installed Preview and rollback

- Installed bundle: `~/Applications/Thozha Preview.app`, version `0.1.0`, local source checkpoint `38d07e0`; main SHA-256 `1df6ef3c97d0fae6eca697fc45b088e342c7552078456215a9942a04fbf4c3f2`, Pointer SHA-256 `5d9c745e0311f75207d9e07e3df3d6de51f297d313f8b8a4a9df69228f0c5298`.
- Read-only bundle audit passes; local signature has no Team ID. No Thozha process was running when inspected. Do not replace the installed app while live acceptance remains incomplete; preserve the existing rollback.
- Do not create a DMG before functional acceptance and Developer ID/notarization. No Gatekeeper bypass.

## Current actionable plan

1. Run `git diff --check`, commit and push the direct TextEdit test harness and updated durable records; preserve `.build/`.
2. Build that clean commit with `commercial/tools/build_preview.sh --build-only`; audit it and run offline smoke, permission probe, visual-capture fixture, Firefox fixture, and the guarded TextEdit fixture (expected safe skip while TextEdit is active). No provider inference, microphone, user-profile browsing or Terms acceptance.
3. Update `BETA-ISSUE-REGISTER.md`, `SESSION-HANDOFF.md`, `PROGRESS-LEDGER.md`, and `CAPABILITY-OWNERSHIP.md` with exact build/self-test evidence; publish the docs checkpoint.
4. Keep the incomplete installed build untouched. Remaining direct `ComputerToolService` action-surface tests are a coverage gap; pursue only if they can reveal a concrete defect without broad refactoring. Do not claim completion while live Gemini, human voice, consent-gated Firefox/Safari, or Apple signing gates remain open.

## External and human gates

- Real Gemini browser/visual inference requires confirmation that the authorized project permits no-charge generation; paid usage is not authorized. No generation was sent.
- Microphone is not authorized; Vijay must participate in full-duplex voice, wake-word and interruption acceptance.
- Firefox 161 requires Terms of Use acceptance in its disposable profile; no legal consent was automated. Safari has no proven safe isolated-profile pathway.
- Developer ID identity/notary profile are unavailable. Local signing is not distribution readiness.
- Dia extension v0.1.6 previously passed pairing/openTab/cancel/reconnect against a disposable fixture. The original host manifest is restored byte-for-byte, and the wrapper/server are stopped. Provider-driven page clicks/forms remain unverified.

## Session resumption

The overnight directive explicitly prohibits task-tracking automations; none is configured. Resume this Codex thread with this file as the authoritative pending-action list. A context recovery can start with:

```sh
cd /Users/vijay-25589/Projects/Thozha-3.0
git status --short --branch
git rev-parse --short HEAD
```
