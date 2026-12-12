# Thozha commercial edition — progress (honest status)

Branch `commercial/foundation`. Personal edition (`develop`, `release/5.5`, `v5.5.1`, `~/Applications/Thozha.app`) untouched.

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
