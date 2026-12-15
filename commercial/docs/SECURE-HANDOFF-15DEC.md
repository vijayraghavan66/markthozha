# Thozha Beta 1 — Secure Development Handoff (15 Dec)

Status: **Beta 1 NOT complete. No final DMG exists.** `Thozha Final 15thdec.dmg` must not be produced until the open items below pass in an authorized environment.

## 1. Environment restriction (binding)

- The current Mac is company-managed. Company security flagged `/private/tmp/dumpall` and `/private/tmp/axpress`; both were removed with their `.swift` sources. A running `--selftest heldout` (PIDs 65224/65225) was terminated.
- On this machine: **no** computer control, Accessibility automation, screen capture, browser automation, microphone use, native messaging, extension installation or self-test execution. Source edits, `swift build`, `swift test` and Node/Python unit tests only.
- Never recreate `dumpall`, `axpress`, `axclick`, `axtype`, `cgclick`, `act`, `listwin` or similar ad-hoc tools. Use only in-tree harnesses (`ThozhaAcceptance`, `--selftest`) and only on an authorized device.
- No MDM, endpoint-protection, monitoring, TCC or Gatekeeper changes were made.

## 2. Source state

- Branch `codex/commercial-integration`, remote `markthozha`. Published base `246f61b`.
- Work-in-progress checkpoint (this commit) contains the previously uncommitted Claude/Freebuff/OpenCode/Antigravity changes:
  - `ThozhaCore/Objective.swift`: role-qualified searchbox resolution; pre-run file snapshot so unchanged files cannot be proof; substitution check (old word gone, new word present); requested-name check; rename-without-typing rejection; keypad rule extended to `click` in Calculator.
  - `ThozhaCore/NativeBridgeProtocol.swift`, `ThozhaNativeHost/main.swift`: accept target-less `key` actions.
  - Browser extension v0.1.7 (`content.js`, `protocol.js`, `service-worker.js`, manifest/package): `key` validation, focus-before-fill, rich-text (`contenteditable`) fill, broader role discovery, realistic click/Enter events with single-submit guard, expanded-state change detection. Privacy/sensitive-page rules unchanged.
  - `ThozhaPreview/SelfTest.swift`, `main.swift`: `--selftest heldout` expanded to 10 objectives plus Dia browser acceptance harness.
  - Tests: `VerificationTests`, `UnevaluatedExpressionProofTests`, extension protocol/service-worker tests.
- Verified on this machine (unit level only, at this checkpoint): `swift build` OK; `swift test` **447/447**; extension Node tests and Python fixture tests **pass**.
- Stashes `stash@{0}`, `stash@{1}` preserved. Rollback archives preserved in `~/Thozha-Archive.noindex/` (last known good `104aebd`; obsolete crashing `63b2dd1`). `commercial/release/` (57c344f DMG + checksum) remains untracked and is **not** final.

## 3. Completed acceptance (reusable evidence)

| Capability | Evidence | Note |
|---|---|---|
| NSWindow over-release crash fixed | `f0f3195`, `104aebd`; sanitizer report `180817` | No new crash reports through 57c344f testing |
| Onboarding fixtures, auto-verification, optional integrations | `docs/evidence/onboarding-checks-2026-12-15/` | GUI click-through by a human still pending |
| Real Gemini reasoning + streaming | earlier handoff | Free tier, intermittent 503/quota |
| Background Supervisor, Codex delegation, cancellation | `ANTIGRAVITY-HANDOFF-15DEC.md` | |
| Amazon search through Dia (real planner + companion) | `docs/evidence/browser-dia-2026-12-15/dia5-amazon-pass.json` | Independent URL/title/AX checks true; 90 s duration |
| Live voice self-test (synthetic voices) | `docs/evidence/microphone-live-2026-12-15/` | Not human acceptance |

## 4. Held-out objectives (10 cases, 3 runs, real Gemini)

| Case | Run1 | Run2 | Run3 |
|---|---|---|---|
| calculator_area | pass | pass | budget |
| calculator_share | pass | pass | budget |
| cancellation | pass | pass | pass |
| replace_and_save | pass | pass | pass |
| unavailable_app (honest failure) | pass | pass | pass |
| followup_append | budget | false-unverified | pass |
| finder_new_folder | unverified | **wrong-name "verified"** | budget |
| finder_rename | **false success** | budget | unverified |
| uppercase_line | **false success** | budget | budget |
| word_swap | budget | wrong-content "verified" | budget |

Files: `heldout-10.json`, `heldout-10-run2.json`, `heldout-10-run3.json`. Run 3 was taken after the proof-hardening changes: false successes disappeared, but completion rate dropped (honest budget exhaustion).

### False-success cases and suspected causes

1. **finder_rename** — reported `Completed: window:box-…` though the file was not renamed. Cause: a Finder window/selection observation was accepted as proof; no check that the requested name exists on disk or that a rename was typed. Partial fix in this checkpoint (`requestedName`, rename-without-typing rejection). Still needed: proof must be the target file path existing under the new name and the old name absent.
2. **uppercase_line** — reported `Completed: file:…` though content was unchanged/incorrect. Cause: a file path was accepted as proof without comparing content to pre-run state or the requested transformation. Partial fix: pre-run snapshot rejects unchanged files. Still needed: a generic content postcondition (planner-declared expected text verified against disk), not a per-objective rule.
- Related: `finder_new_folder` "verified" with `untitled folder` (name ignored) and `word_swap` "verified" with wrong content — same root class: **proof accepted by existence, not by matching the requested outcome.**

## 5. Remaining failures

- **Throughput**: Gemini free-tier fallback planner calls take 17–45 s (up to 114 s total for 3 calls); most "budget" results are timeouts, not wrong actions. Investigate observation TTL vs. planner latency and step/time budgets.
- **Calculator run 3**: keypad `click` refused after the keypad-rule change (`click button "4" → refused`) — likely regression of the extended keypad rule; recheck before acceptance.
- **Finder rename/edit flows**: planner does not reliably enter rename mode (Return) or confirm.
- **Browser**: only Amazon search verified. Not yet verified: other unfamiliar sites, scrolling, tab management, rich-text editor fill, duplicate-submit guard on a live page. `independent_ax_contains_results` is weak; URL/query is the reliable proof.
- **Native**: nested-folder discovery (`folders`), `native-matrix`, drag, double-click, menus, unexpected dialogs not re-run on current source.
- **Human-dependent**: onboarding GUI journey (fresh + incomplete profile), speaker/mic confirmation, English/Tamil/Tanglish, barge-in, wake word, ambient/third-party rejection, Dynamic Island.
- **Normal GUI Gemini**: app blocks inference when using dev credentials; Keychain-stored key path needs the user's login.

## 6. Remaining mission (authorized environment only)

1. Make proof outcome-based generically (path under requested name, content postcondition) and retest the four affected cases.
2. Fix the Calculator `click` refusal; tune budgets vs. planner latency.
3. Browser reliability on unfamiliar sites; reload companion v0.1.7 and rebuild native host.
4. Native control matrix and nested folders.
5. 10 unfamiliar objectives passing in consecutive runs with independent checks.
6. Recovery, cancellation, progress, responsiveness evidence.
7. Onboarding + voice human session.
8. Full regression, docs, SBOM, push.
9. Build/audit `Thozha Final 15thdec.dmg` via `commercial/tools/build_preview.sh`; one DMG on Desktop; do not install; Gatekeeper rejection remains (no Developer ID/notarization, ₹0 budget).

## 7. Transferable-artifact hygiene

- Do not commit or transfer: `~/Library/Application Support/Thozha Preview/` (credentials, conversation/task history), `/tmp/thozha-*` outputs, crash reports, screenshots, or any company data.
- Committed evidence contains only disposable fixture paths and public Amazon URLs; scanned for API key patterns before commit.

## 8. Follow-up (source + unit tests only, company Mac — no runtime testing)

- Calculator regression: the "refused (already performed)" loop in `calculator_share` run 3 is covered by `CalculatorKeypadRegressionTests` (keypad `click` re-entry after All Clear on a non-arithmetic word problem now verifies 12 in the keypad fixture). The current keypad rule passes this test, so the run-3 refusal appears to be fixed in source; it has not been confirmed on a real Calculator and must be retested live on an authorized Mac.
- Generic rename proof: `requestedRename` + `incompleteObjectiveReason` now require the new name to be the listed/on-disk name and the old name to be absent. Window titles and typing alone are rejected. Tests: `testRenameProofRequiresNewNameAndOldNameAbsent`.
- Not done: planner latency/inference reduction, content postcondition for case transformations (`uppercase_line` still relies on the unchanged-bytes and typed-text checks), live browser reliability. All runtime acceptance and the final DMG remain pending on an authorized Mac.
- Unit level: `swift test` 450/450, browser extension tests pass.

## Follow-up (source-level reliability checkpoint)

Source changes and isolated unit tests only. No runtime testing on the company-managed Mac.

- **Content postconditions** (`ObjectiveEngine.contentPostconditionFailure`): a `file:` proof now also requires the saved text to reflect the requested edit, derived from the request's structure — case conversion of the first/last/numbered line or whole document (other lines unchanged), quoted text appended/added (at the end, original preserved), and requested removal (text absent). No intent → no extra check. This closes the `uppercase_line` false-success class.
- **Inference efficiency**: the completion-check observation is reused for the next planning round when no action has completed since (≤1.5 s old), saving one Accessibility observation per replan. Planner budget is adaptive: a round with verified progress and no outstanding failures earns one extra call, capped at 2× `maxPlannerCalls`; step, time, failure and cancellation limits are unchanged.
- **Browser v0.1.7 review**: `keypress` cancellation now counts as page-handled Enter, and Enter never calls `requestSubmit` on multi-line fields (textarea/rich editors), preventing duplicate or unintended submissions.
- **Tests**: `ContentPostconditionTests` (9), two Enter/submit tests in `content-runtime.test.js`. Swift 459/459; extension 38/38 JS + 4/4 Python.
- **Not addressed**: planner latency itself (free-tier Gemini 17–45 s per call) remains the main cause of budget exits; only live runs can tune `maxDuration`.

Remaining work requires an authorized Mac: the 10 unseen objectives in consecutive passing runs, unfamiliar-site browser checks, native control, recovery/cancellation/progress, onboarding and voice with Vijay, then `Thozha Final 15thdec.dmg`.
