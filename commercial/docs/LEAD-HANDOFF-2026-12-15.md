# Thozha Commercial — Lead checkpoint handoff

Saved 2026-12-15 (Asia/Kolkata) before session expiry. This is a continuation note, not a release certificate.

## Repository / branch

- Workspace: `/Users/vijay-25589/Projects/Thozha-3.0`
- Branch: `codex/commercial-integration`
- Base checkpoint: `3674de408ffb68e1520da7e05eb3ee6f80219eab` (`Add Antigravity continuation handoff`)
- Push only `codex/commercial-integration` to `markthozha` (`https://github.com/vijayraghavan66/markthozha.git`), never `origin`.
- Preserved untouched: untracked `commercial/.build/`, both existing stashes, all linked worktrees, installed app `~/Applications/Thozha Preview.app` (build `dfc61e1`), and existing rollback bundles.
- No candidate build or install was performed in this session.

## Completed in this checkpoint (Mission 1 root cause fixed and live-verified)

### Root causes found with live disposable TextEdit experiments

1. **Multi-character Unicode key events are ignored by TextEdit.** `typeKeystrokes` defaulted to `chunk: 16`. A single `CGEvent` carrying 16 UTF-16 units typed nothing at all; AXValue stayed empty and saved bytes stayed empty. That was the real reason the TextEdit direct-tool path reported an "unavailable" AX value: no text was ever entered.
2. **System-wide HID key events (`.cghidEventTap`) are intermittent on this host.** Direct `postToPid` events were reliable; repeated probes showed HID events sometimes dropped entirely. Native typing and app keys now target the app process directly and use the session tap only when keyboard focus belongs to an out-of-process panel/sheet.
3. **`AgentToolArguments.string()` trimmed whitespace from `text`.** Leading/trailing spaces and newlines were silently removed from typing input (for example typing `" works"` appended `"works"`). The `type` action now preserves the raw text value.
4. **Save verification was weak.** `cmd+s`/menu save previously accepted an unchanged file when the prior mtime was missing and only checked mtime. Verification now waits for a rewritten file and, for known plain-text extensions, compares saved bytes with the observed document body (trimmed only of surrounding newlines); rich-text/binary documents fall back to the independent file-modification check.
5. **TextEdit state restoration could open stale windows.** Acceptance fixtures launched TextEdit without `-ApplePersistenceIgnoreState YES`, so previously restored Probe windows appeared and broke unique-window checks. The self-test and `axfixture` now pass that argument for isolated disposable launches.

### Files changed

- `commercial/app/Sources/ThozhaAX/AXEnvironment.swift`
  - `typeKeystrokes` default chunk is now 1 (one character per key event).
  - Native `type` activates the app first, sets AX focus, confirms focus is on the intended target (clicks target centre once if AX focus did not take, refuses to type into another field), then sends single-character events.
  - Native `type` prefers `postToPid`; session tap is used only for out-of-process focused panels.
  - `key` also prefers `postToPid` and uses the session tap only when system focus is in another process while the target app is frontmost.
- `commercial/app/Sources/ThozhaAX/ComputerToolService.swift`
  - `type` preserves exact text (no trim).
  - Added `documentText`, `savedTextMatches`, and `verifyDiskSave`; `key cmd+s` and `menu Save` use independent disk verification with optional plain-text content comparison.
- `commercial/app/Sources/ThozhaPreview/SelfTest.swift`
  - `computer-tool-textedit` now requires the production tool's own `verified` result for both typing steps, `cmd+s`, and menu Save, plus independent exact file-byte equality.
  - Fixture launch passes `-ApplePersistenceIgnoreState YES`.
- `commercial/app/Sources/ThozhaAcceptance/main.swift`
  - `axfixture` TextEdit launch passes `-ApplePersistenceIgnoreState YES`.
- `commercial/SBOM.json`
  - Pre-existing uncommitted manifest updates (adds `AudioPreflight.swift` and related test entries) were preserved in this commit.

## Evidence recorded this session

- `ThozhaPreview --selftest computer-tool-textedit` (isolated ad-hoc `Thozha Preview.app` wrapper around the release build of this source, disposable empty `.txt` in a temp directory, no provider requests): **passed 3/3 consecutive runs** after the fixes. Each run reported:
  - first type `ok` + `verified: true`
  - `cmd+s` `ok` + `verified: true` + saved file bytes exact
  - second type (`" works"`, including leading space) `ok` + `verified: true`
  - `File > Save` menu `ok` + `verified: true` + exact saved bytes `"Thozha computer tool works"`
  - fixture process exit verified.
- Live probes confirmed: TextEdit AX exposes `AXTextArea` with `AXValue`, `AXDocument` path, and menu `File > Save` works; chunk-16 events fail while single-character events succeed.
- Latest build of `ThozhaPreview` and `ThozhaAcceptance` release targets succeeded locally from this tree.
- No unit test suite was run after the final code edits; this remains required.

## Known issue observed at stop time (not yet diagnosed)

- `ThozhaAcceptance axfixture` (offline, provider `none`, 0 usage) failed with:
  `"disposable TextEdit document" opened but its window didn't become readable in time`
  after adding `-ApplePersistenceIgnoreState YES`. Calculator was skipped because it was already running.
  - Likely cause to check: `axFixture` polls `AXEnvironment().observe(app: "TextEdit")` until `observation.window.contains(windowToken)`, but TextEdit may not have made the new document the focused/main window yet, or a stale/existing TextEdit state interfered. Reproduce with a clean disposable TextEdit launch and inspect `AXFocusedWindow`/`AXMainWindow` titles before changing the wait logic; do not bypass the token check.
- `ThozhaAcceptance native-textedit-fixture` (Gemini planning) was **not** run to preserve quota.
- TextEdit state restoration from earlier experiments may leave stale windows in `~/Library/Saved Application State/com.apple.TextEdit.savedState`; future isolated launches should keep using `-ApplePersistenceIgnoreState YES`. Do not inspect or delete the user's unrelated TextEdit/restored documents.

## Remaining required work (in priority order)

1. **Mission 1 completion / generalization**
   - Re-run the full Swift regression suite (`swift test` in `commercial/app`) and fix any failures from the typing or save-verification changes.
   - Add/execute a focused second-app native text-edit fixture (no user data) to prove generalization beyond TextEdit, or document why only TextEdit plus Calculator evidence exists.
   - Diagnose and fix `ThozhaAcceptance axfixture` failure above, then re-run offline `axfixture`, `scrollclick`, and `folders`/`savepanel` fixtures as appropriate without touching user documents or unrelated apps.
   - Ensure save-dialog behavior (untitled document Save panel) still works after the `type`/`key` process-targeting changes; test with a disposable untitled fixture only.
2. **Mission 2 — held-out general intelligence**
   - No live Gemini-planned unfamiliar/held-out objective execution was performed in this session because of the user instruction to preserve inference quota. Existing `sim-unfamiliar` uses the real model provider; do not run it until free-tier availability and quota allowance are explicitly confirmed for acceptance.
   - In the meantime, exercise the production `ObjectiveEngine`/`AXEnvironment`/`ComputerToolService` path with offline fixtures and explicitly record what is modeled vs. live acceptance.
3. **Mission 3 — remaining release acceptance**
   - Fresh onboarding/permission recovery, wake-word/ambient rejection, voice interruption/reconnection, optional Screen Recording readiness, browser cancellation/recovery, task progress/cancellation, stability/resource usage, and security/privacy boundaries remain at the states recorded in `ANTIGRAVITY-HANDOFF.md`; none were newly changed in this session.
4. **Mission 4 — delivery**
   - After focused fixes: full regression suite, provenance/SBOM check, build isolated candidate with `commercial/tools/build_preview.sh --build-only`, independently audit the bundle, preserve the installed `dfc61e1` as rollback and install the accepted candidate, launch the installed app, run real acceptance (including the installed-app TextEdit fixture), update `BETA-ISSUE-REGISTER.md` and `CAPABILITY-OWNERSHIP.md`, then push the final checkpoint.
   - Existing acceptance evidence may be reused where explicitly allowed; do not repeat hundreds of already-verified checks after small changes.

## Exact resume sequence

1. Confirm branch `codex/commercial-integration` and tracked clean state; preserve untracked `commercial/.build/`, stashes, worktrees, installed app, and rollback bundles.
2. Run `cd commercial/app && swift test` (full suite) or focused `AgentToolsTests`/`VerificationTests` first; fix genuine failures.
3. Reproduce `ThozhaAcceptance axfixture` and fix its TextEdit readiness wait without weakening the unique-window/token isolation.
4. Add a second disposable native-app text fixture for generalization, or record the exact remaining limitation.
5. Continue Missions 2–4 only under the quota and environment constraints above.
6. Keep all evidence truthful; distinguish unit/fixture evidence from signed-app, real-provider, hardware, and human acceptance.
