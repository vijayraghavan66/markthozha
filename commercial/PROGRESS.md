# Thozha commercial edition — progress (honest status)

Branch `commercial/foundation`. Personal edition (`develop`, `release/5.5`, `v5.5.1`, `~/Applications/Thozha.app`) untouched.

Current priority: [Preview parity execution](docs/PARITY-EXECUTION.md), starting with native voice. See the [parity matrix](docs/PARITY.md) for evidence and gaps; automated voice tests are not human acceptance.

## Implemented in this increment (`commercial/app`, Swift, Apple frameworks only)
| Area | File | Automated | Live |
|---|---|---|---|
| Isolated paths / atomic 0600 storage | `ThozhaCore/Store.swift` | yes | data dir created on launch |
| Conversations (explicit create, restore current, noise-proof titles, archive/delete/search/rename) | `Conversations.swift` | 3 tests | — |
| Memory + instructions (classify, newest-wins conflicts, history, revoke/forget, least-disclosure agent context, revision fingerprint) | `Memory.swift` | 3 tests | — |
| Central authorization, untrusted-content fencing, redaction | `Authorization.swift` | 3 tests | — |
| Keychain (namespace `com.vijayraghavan.thozha.preview.credentials`) | `Keychain.swift` | 1 real-Keychain test | — |
| Task store (terminal-final, restart → requeue/interrupted, conversation ownership) | `Tasks.swift` | 1 test | — |
| OpenAI Responses provider (BYOK), retries, usage ledger, spending limit | `Providers.swift` | budget test | **not run against the real API** |
| Objective engine (batched plans, fresh validation, no repeat, approval gate, proof-required completion) | `Objective.swift` | 5 tests (fake app) | **not run on real apps yet** |
| Native AX environment (elements, menus, press/type/menu) | `ThozhaAX/AXEnvironment.swift` | — | **not exercised** |
| Reviewed skills (semantic, secure input dropped, params, versioning, validated import) | `Skills.swift` | 1 test | — |
| Supervisor with real child tasks, safe artifact writing | `Agents.swift` | 1 test (fake provider) | **not run with real model** |
| Ed25519 offline licences + sandbox issuer CLI | `License.swift`, `ThozhaLicenseTool` | tamper/expiry test | — |
| SwiftUI workspace, onboarding, settings, memory, skills, activity, licence, diagnostics; notch island + Mini Thozha | `ThozhaPreview/*` | — | launched; see below |

`swift test`: **20 tests, 0 failures.** Provenance gate: **PASS** (0 third-party packages, no shared 6-line windows with personal Python sources).

## Live evidence
- `Thozha Preview.app` 0.1.0 built, signed with the local identity, installed at `~/Applications/Thozha Preview.app` beside the personal app (both running together).
- Links only system libraries. Idle after launch: 0.1 % CPU, 77 MB RSS.
- DMG + SHA-256 produced in `commercial/build/` (not committed).
- Screenshot after launch: window was behind another app; content was **not visually verified**. Accessibility text inspection of the SwiftUI window also failed. UI acceptance is outstanding.

## Not started / not done
Voice (Gemini Live, wake word), browser intelligence, pointer integration with the engine, Teach-mode capture, routines, autopilot pause/resume, updates, notarisation, payments, website, clean-machine install test.

## Checkpoint C3 — live core intelligence (this commit)

Live evidence (real Gemini provider, real apps; keys only from env, never logged):

| Area | Evidence file | Result |
|---|---|---|
| Natural-language routing (no prefixes) | `docs/evidence/c3-live-acceptance.json` | 10/10 incl. Tanglish, ~0.5–0.8 s per route |
| Identity | same | Thozha / developed by Vijay Raghavan P; rename to Friday honoured |
| Gemini Live voice | `docs/evidence/c3-live-voice.json` | setup ~0.5 s, first audio ~1.35 s, 3.7 s real audio; voice delegated `computer` tool call; Tamil/Tanglish reply |
| Desktop engine (AX + menus) | `docs/evidence/c3-desktop-acceptance.json` | 4/4 verified, each confirmed by an independent AppleScript probe (doc count, font, Finder view) |
| Browser read | `c3-live-acceptance.json` | correct answer from example.com |
| Agents | `c3-live-acceptance.json` | development child done, verification child honestly `unverified`; deliverable ran with exit 0 |

Engine fixes found by live runs: submenu discovery (Format > Font > Bold), window titles and menu
availability as checkable facts, completion proof anchored at objective start, `press` on a menu path
routed to the menu action, honest stop when the planner keeps re-proposing an already-performed action.

Not yet verified live: speaking into the installed Preview app with a real microphone, pointer
guide-me completion detection on a real user action, Teach Mode capture of a real demonstration,
simultaneous voice + agent run inside the app, clean-machine install, sandbox payments.

## Checkpoint C4 — reliability, skill reuse, autopilot pause/resume, routines, browser control (this commit)

| Area | Code | Automated | Live |
|---|---|---|---|
| Provider reliability: shared retry with Retry-After, exponential backoff + jitter, circuit breaker, per-provider health in Diagnostics | `Reliability.swift` (used by OpenAI + Gemini) | 2 tests | health panel in installed app; no live 429 reproduced this round |
| Skill reuse without model calls: whole-phrase local matching, single-parameter extraction, ambiguity falls through to routing | `Skills.matchWithArgs` | 2 tests | 3 replays in TextEdit, **0 provider calls, 115–311 ms**, each +1 document by independent count |
| Verified objective runs become *proposed* skills (expectations kept, typed text parameterised) | `Skills.proposeFromTrace`, `AppModel.startObjective` | 1 test | not yet exercised in the installed app |
| Autopilot pause at child boundary, paused tasks survive restart, resume without repeating children | `Agents.swift`, `Tasks.swift` | 1 test | Pause/Resume buttons in Activity; not exercised live |
| Routines (low disk, task finished, unfinished reminder, daily reminder, app crash report) — notify only, quiet hours, pause, rate limit, history | `Routines.swift`, Diagnostics panel | 1 test | timer runs in installed app; no firing observed yet |
| Interactive browser control (open/new tab/navigate/back/tabs/close) via the browser's scripting interface, re-read after acting | `ThozhaAX/BrowserController.swift` | — | **FAILED live**: Safari Apple Event timed out (Automation consent not granted to the test binary) |
| Guide-me completion detection | `GuideSession.userCompleted` | — | no false positive while idle; change detected 597 ms after the action — **the action was an AppleScript stand-in, not a human** |

`swift test`: 36 tests, 0 failures. Provenance gate PASS (`UserNotifications` added to the Apple-framework allowlist). Preview rebuilt and reinstalled; idle 0.0 % CPU, ~76 MB. Personal app still running, untouched.

### Still outstanding (honest)
- Speaking into the installed Preview with a real microphone; voice + agent concurrently inside the app (needs the user, and a Gemini key entered in Preview's Settings — no key is stored in Preview's Keychain and I did not copy personal credentials).
- Browser control acceptance after granting Automation consent.
- Human-performed Guide-me and Teach Mode demonstrations.
- UI visual inspection, clean-machine install, update channel, sandbox payments, website.

## C2.1 — Guided onboarding & settings overhaul (this checkpoint)

Root cause of "can't paste the Gemini key": the app had **no main menu**, so AppKit had no Edit-menu route for ⌘V/⌘C/⌘X/⌘A. Fixed by installing standard app/Edit/Window menus; credential fields also get an explicit Paste button and show/hide.

Implemented
- 10-stage guided setup (Welcome → You → Voice → Conversation → Reasoning → Sign in → Permissions → Pointer → Checks → Ready), persisted to `setup.json` after every change; resumes after relaunch; Back keeps values; skipping voice/reasoning gives limited mode. Readiness is never stored — recomputed from real checks.
- Gemini Live set up inside onboarding: Keychain key with real validation, Live model choice, real Live audio test.
- Reasoning cards: CLAUDE (Claude Code CLI / Anthropic API) and OPENAI (Codex CLI / OpenAI API); primary + optional secondary; fallback only if the user enables it, and never past the spending limit.
- New `AnthropicProvider` (Messages API). `CLIReasoningProvider` drives `codex exec` / `claude -p` through their documented non-interactive modes; sign-in/out opens the CLI's own login in Terminal; Thozha never reads CLI credential files. CLI paths are labelled personal-use-only and are disabled when `ThozhaEdition=commercial`.
- Voice: 30 Gemini prebuilt voices grouped masculine/feminine (a listening description; Google doesn't publish gender), real Live audio previews (mic stays closed), calm/friendly/professional styles, Auto/English/Tamil/Tanglish, sensitivity, real CoreAudio input/output device selection, local mic meter. Changes via text ("use a feminine voice") or the voice `set_voice` tool — never opens macOS settings.
- Permissions read live from macOS (Accessibility, Microphone, Automation, Notifications, optional Screen Recording); granted ones aren't requested again.
- SceneKit intelligence core: reacts to stage, verified connections, granted permissions and real audio level; stops rendering when hidden; follows Reduce Motion.
- Settings rebuilt into Profile / Conversation / Reasoning / Voice & audio / Pointer / Permissions / Privacy & memory / Usage; "Run setup again" keeps all data. Pointer overlay helper now bundled in the app.

Verified in the installed app (driven with real mouse and ⌘V key events, not test hooks)
- Typing and ⌘V paste into the name field, chat composer, and the secure Gemini field (41 characters received).
- A fake Gemini key was rejected by Google's real API ("Key rejected by Google") and was **not** stored.
- Codex CLI detected (`codex-cli 0.174.0`, signed in via its own login); a real test request answered in 8.9 s; live checks passed for reasoning and routing ("open a new TextEdit document" → computer).
- Relaunch mid-setup resumed at the same stage; Back preserved choices; finishing opened the workspace; relaunch went straight to the workspace.
- Pointer demo opened a scratch TextEdit document via the menu (no Apple Events) and pointed at the real text area.
- Chat after setup, no prefixes, answered by the chosen engine (Codex CLI): "17 × 23" → "391"; Tanglish → "Hi, eppadi irukkeenga?".
- 46 Swift tests pass (10 new onboarding tests); provenance gate passes.

Not verified (need the owner)
- Real Gemini key in Preview, so voice previews, live voice, voice during background work, and voice-preference persistence in a live session are untested. No personal credential was copied.
- Anthropic API path with a real key; Claude Code CLI (not installed on this Mac).
- Microphone/Notifications/Automation prompts (left for the owner to accept).

## C2.3 — streaming, island, bounded visual pass (this checkpoint)
- Streaming replies (SSE) for OpenAI Responses, Gemini streamGenerateContent and Anthropic Messages; chat text renders while the router JSON is still arriving (route must be `chat` first). CLI providers deliver whole replies (no streaming mode). First-token and total latency recorded on the model. 4 new unit tests (50 total, 0 failures). **Not live-verified**: Preview has no API key in its Keychain.
- Dynamic Island rewritten: exact notch geometry, independent horizontal extent (thinking dots / one agent glyph), click-through outside the visible shape, hover grace period, pin, typing keeps it open, Mini Thozha with Chat / Chats / Activity → task → agents → events → result → artifacts, back navigation, pause/resume/cancel, explicit "open workspace". Rim glow configurable (colour/intensity/spread/softness) and driven only by real RMS; smoothing loop stops in silence.
- Bounded visual pass: clear-coat metal + strip lighting on the entity; setup panel now hugs content and centres (verified by screenshot `docs/evidence/c23/window.png`).
- Measured: ~15% CPU / ~110–280 MB while onboarding 3D renders (SceneKit at 120 Hz dominates per `sample`).
