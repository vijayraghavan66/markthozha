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
