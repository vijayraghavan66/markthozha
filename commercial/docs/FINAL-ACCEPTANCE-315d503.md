# Final local acceptance evidence — 315d503

Date: 15 December 2026  
Branch: `codex/commercial-integration`  
Installed candidate: `/Users/vijay-25589/Applications/Thozha Preview.app`

This is a local Preview acceptance record. It does not authorize public sale or distribution.

## Candidate and rollback

- Source checkpoint: `315d503` (`Use compatible Gemini quota fallback in setup test`).
- The official `build_preview.sh --build-only` pipeline built the candidate and provenance gate passed: 148 Swift files, zero third-party packages.
- Bundle audit passed with no failures. Main executable SHA-256: `7019fc4a6d25dc8066061a3eb8818253ed595b27a6c17ebffe2cb2852676044f`; Pointer helper SHA-256: `dcdb9378c4f91bef947b21bae5be3fd68d98033eabe4792627403758ea473603`.
- The installed app was copied to `Thozha Preview.rollback-423da73-before-315d503.app` and verified before replacement. Earlier `f3b00ce` and `cb5a2ce` rollback bundles remain.
- Candidate uses the official Thozha Dock icon and bundle ID `com.vijayraghavan.thozha.preview`. It is locally signed with no Apple Team ID. `spctl --assess --type execute` rejects it. Gatekeeper was not bypassed; no DMG was made.

## Installed UI, onboarding and provider

- Opened the installed candidate normally with `--no-auto-listen`; Repair Setup preserved the existing conversations and Keychain credential.
- The actual Setup UI verified the Keychain key through the non-generative models-list request, received a short text inference under the user-confirmed Free Tier, and received Gemini Live audio. A first text check hit HTTP 429; this exposed that Setup disabled compatible Gemini model fallback. Commit `315d503` aligned the Setup probe with the production same-key Gemini fallback preference. The final installed check passed. Cross-provider paid fallback remains disabled in acceptance mode.
- Microphone permission was granted. The local mic test received input and sent/saved no audio. Vijay confirmed he heard the local test tone.
- The app-only Screen Recording/OCR probe passed earlier on the same installed source line, captured only a disposable Thozha-owned fixture, recognized its random label locally, and saved no image. In Setup, optional Visual Help was left disabled and shown as Skipped.
- Accessibility observed and pointed at a unique disposable TextEdit control; the fixture window closed. Finder Automation returned only Finder's application name. The paired browser completed a fresh native-bridge check without tab or page collection. Codex CLI authentication and the isolated coding sandbox check passed. Continue enabled; Vijay finished Setup and opened Thozha.

## Live voice and native control

- On the installed app, a user-started Gemini Live session handled short English, Tamil and Tanglish speech and an interruption. The local mic meter observed input. The app stopped the previous reply and continued the arithmetic request.
- Calculator's Accessibility tree did not expose the displayed result as a resolvable control. The user asked Thozha to look at it; the app used its existing authorized front-app visual path, disclosed that the screenshot was sent to Gemini, excluded Terminal, and did not save the image. Thozha reported the displayed result as 4; Vijay confirmed he saw 4. Calculator was then closed and its process exit was independently confirmed.
- This verifies the real objective and user-observed result, while the initial AX result check was unverified and required visual recovery.
- The production `ObjectiveEngine` deterministic Calculator path was also exercised against the live Calculator with its model planner deliberately refused: **9/9** expressions, including Tanglish, decimal and chained arithmetic, reached the expected fresh Accessibility display with zero planner calls. Calculator was launched for the test and closed afterward.

## Dia isolated browser fixture

The installed Preview exercised Dia extension v0.1.6 and the existing native host only against `http://127.0.0.1:18766/`. No unrelated tabs were listed, observed or acted on.

| Task | Result | Independent fixture state |
|---|---|---|
| `task_94eca6d47e6e4221` open fixture tab | `done` | exact localhost tab confirmed by extension |
| `task_fcacbbd648804c19` click Toggle fixture | `done` | server returned `State: advanced`, revision 1 |
| `task_fe8221fac47a49e8` fill and Save note | `done` | server returned `State: Acceptance note`, revision 2 |
| `task_4be287c44d1947a9` cancel before first action | `cancelled` | state remained unchanged |
| `task_9b75307cde844266` cancel at first action boundary | `cancelled` | state remained `State: Acceptance note`, revision 2 |

Reconnect advanced extension polls 188→191 and returned paired/connected. The local fixture server was stopped and the temporary browser-acceptance token was removed.

## Codex delegation and diagnostics

- Real Codex CLI integration ran in disposable temporary projects. Build acceptance created a Python word counter and passed 3 sandboxed tests; bug-fix acceptance repaired a seeded `add` defect and passed its test. Both reported progress and independent verification.
- Cancellation acceptance reached the CLI process, cancelled the task, and confirmed all five tracked process IDs were gone afterward. Provider/API usage recorded by the acceptance harness was zero.
- Diagnostics UI exported `/tmp/thozha-sanitized-traces-315d503.json`. The artifact had 97 rows; automated schema inspection found only allowlisted fields and no instruction, target, window, application, bundle, conversation, task or page-text fields.

## Regression results

- Swift: **396/396**.
- Browser companion: **35/35 Node + 4/4 local fixture**.
- Release tooling: **12/12**.
- Provenance: **PASS**, 148 Swift files, zero third-party packages.
- Installed bundle audit: **PASS**, zero audit failures.

## Remaining verification limits

- The comprehensive direct `ComputerToolService` click/key/menu/scroll/drag/focus fixture matrix is not complete. The existing `scrollclick` CLI acceptance hung for 2m30s in its synchronous main-thread semaphore wait; it was terminated and only its exact disposable test directory was removed. Do not repeat TextEdit testing without first confirming the user's current TextEdit state. A pre-existing iCloud TextEdit window surfaced after the disposable fixture was closed; it was left untouched.
- A first `calculator_keypad` CLI run with no Calculator process returned “model planner not expected”; it had not opened the test app. After explicitly launching the disposable Calculator fixture, the same acceptance passed **9/9** with zero provider calls and fresh Accessibility display checks, then Calculator was closed. This supersedes the initial harness-only failure.
- Firefox and Safari companions are not packaged; current browser acceptance covers Dia. Long-duration resource soak, Personal 5.5.1 parity benchmarking and a dedicated independent security review remain open.
- Local signing is not Developer ID signing. Apple notarization and Gatekeeper acceptance remain deferred by the owner. Do not distribute this candidate to other machines or advise bypassing Gatekeeper.
