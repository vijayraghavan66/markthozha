# Thozha Commercial — Execution Checklist

Persistent tracker derived from the 36-section master specification and `IMPLEMENTATION-LEDGER.md`.
Status levels: `todo` · `impl` (implemented) · `unit` (unit tested) · `integ` (integrated in app build) ·
`live` (verified in the signed installed app) · `human` (accepted by user). Only evidence-backed states are recorded.

## Current continuation state — 13 December 2026

This is an active engineering plan. Historical milestone statuses below describe their recorded evidence and are not a current release verdict. Branch: `codex/commercial-integration`; publish only to `markthozha`, never `origin`. Preserve untracked `commercial/.build/`. The MDM rules prohibit installing the extension/app, registering a real host, desktop/browser automation, synthetic input, screenshots and microphone acceptance on this Mac.

Current source work completed in this pass: desktop parity fixture ownership hardened using TextEdit's supported document names; exact-ID Chrome host install/uninstall tooling added; CLI subprocess timeout/output handling tested; restore-token signing errors now propagate; queued coding is recognized as accepted and persistence failures prevent process launch; login submission now requires approval; Chrome `open_tab` integrated through the shared objective engine; simple URL-in-new-tab requests use the deterministic local browser fast path; capability routing gates execution on live provider/permission readiness and exposes supported-operation/security/verification metadata; duplicate optional-host manifest key removed; optional tab metadata is scoped and schema-validated; sensitive form values are excluded; Pointer mode labels, disabled-state gating and no-overlap panel placement are testable and corrected; browser settings copy reflects the working relay and permission gates. Current isolated checks pass: Swift 258/258; extension 14/14; packaged native-host protocol/installer 10/10; Pointer release build; provenance-policy unit 3/3 and gate 119 Swift files/zero third-party packages. The official `--build-only` pipeline and independent audit pass at `e4ba04c`; capability catalog metadata is in the build; the worker integration fixture now covers open, navigation and active-tab refusal, and the current handoff was refreshed at `e4ba04c`. Consolidated acceptance package verified at `/tmp/thozha-authorized-browser-bundle-e4ba04c-dybrxjtv/`; it includes desktop, Pointer, voice, coding, recovery, distribution and rollback runbooks. No real browser, app, provider or hardware acceptance is claimed.

Next tasks, in order:

1. Continue source-level completion of remaining integration and adversarial verification gaps across router, ObjectiveEngine, memory, coding lifecycle, voice, task recovery and Pointer; update this plan and ledger with evidence.
2. Prepare the consolidated authorized acceptance session from the handoff bundle; do no active browser/desktop/mic acceptance until a personally owned or explicitly authorized isolated environment is available.
3. Keep Gate A technical acceptance and Gate B public-sale authorization separate. Neither is currently passed.

## Milestone 1 — Complete working assistant
| # | Item | Spec § | Status | Evidence / notes |
|---|------|--------|--------|------------------|
| 1.1 | Relevant-tab / relevant-app scoping of observed state | 10 | unit | `ObservationPrivacyTests` (67fe807) |
| 1.2 | Provider boundary scrub on every Live tool result (URL params, secrets, bounds) | 10 | unit | `ProviderBoundary`, `LiveSession.respondTool` |
| 1.3 | Tab URLs sanitized + titles redacted at snapshot scoping | 10 | unit | `ProviderBoundaryTests` |
| 1.4 | Focused-field value only sent when request is about the field | 10 | unit | `testScopedSnapshotDropsQueryAndFieldValue` |
| 1.16 | Screen description (“what is on my screen”) | 12 | live | Human FAIL at dc6d92a. Exact failing stage: provider submission — Gemini 3.5 rejects `thinkingBudget: 0` (HTTP 400 INVALID_ARGUMENT; reproduced in `selftest-stream.json`), so every vision call failed after a successful capture. Fixed (budget ≥512 on Gemini 3). Signed `cb425ad`: front-app capture described fixture and named its button, 2.0 s. Privacy scope unchanged. Needs human re-check |
| 1.5 | Screenshot scope at source: front app only by default; sensitive apps excluded; refuse when front app sensitive | 10, 12 | integ | `ScreenVision.captureJPEG(scope:)` — needs live check |
| 1.6 | Visible disclosure when screen data is sent externally | 10 | integ | system message + `lastExternalDisclosure`; UI badge todo |
| 1.7 | Settings UI for exclusion lists | 10 | todo | |
| 1.8 | Generalized observe→act→verify loop (click, scroll, menus, dialogs) | 11 | live | Human: scroll PASS, click FAIL at dc6d92a. Fixed by `click_control` (AX match → press → hit-tested fallback → window-capture visual grounding → before/after state verification; ambiguity refused). Signed `cb425ad` fixture: 4/4 unfamiliar controls clicked and page-title-confirmed (2 accessibility, 2 visual incl. canvas) — `evidence/cb425ad-failure-regression.json`. Needs human re-check |
| 1.9 | Dia scenarios 1–10 on disposable fixtures | 13 | partial | Human at dc6d92a: “is ChatGPT open in Dia” PASS, switch FAIL. Root causes: voice objectives routed to `startBrowser`, which used the *default* browser (Safari), not Dia; tab matcher needed whole-query containment (“ChatGPT in Dia”, “chat.openai.com” failed). Fixed (token/alias matcher, named/frontmost/running browser, `switch to X in Dia` local parse, Live prompt directs focus_tab). Signed `cb425ad` Safari fixture: 3/3 focus_tab verified. Dia needs human re-check |
| 1.10 | Gemini Live computer tools from natural voice | 14 | human (partial) | Natural conversation, active-app awareness, ChatGPT-in-Dia detection: human PASS (dc6d92a). New `click_control` tool needs voice re-check |
| 1.11 | Pointer visible behaviour | 16 | human | Visible ghost cursor: human PASS (dc6d92a) |
| 1.12 | Dynamic Island illumination | 17 | human | Human PASS (dc6d92a) |
| 1.13 | Concurrent agents + spoken results | 18 | human | Conversation while background tasks run + spoken completion: human PASS (dc6d92a) |
| 1.14 | Build (official pipeline) + install current checkpoint | 32 | live | `cb425ad` installed via `build_preview.sh --dmg`; strict signature OK, authority “Thozha 3.0 Local Code Signing”, Pointer helper bundled; backups of 498c1a9 and dc6d92a in `~/Applications/.thozha-preview-backups/` |
| 1.15 | Signed-app test pass | 31 | live | `cb425ad`: offline smoke, UI-lifecycle smoke, `--selftest failures` (describe/click/tab) all pass; 151 unit tests |

## Human acceptance — dc6d92a (Vijay, installed app)
9/12 PASS: natural conversation, active-app awareness, ChatGPT-in-Dia detection, scrolling, visible ghost cursor, Island illumination, Tamil/Tanglish, conversation during background tasks, spoken completion results.
3 FAIL: describe the screen, switch to existing ChatGPT tab, click a visible control → fixed in `cb425ad`, awaiting human re-check.

## Milestone 2 — Advanced intelligence
| 2.1 | Memory / global instruction propagation | 19 | todo | |
| 2.2 | Teach Mode demonstration + replay | 20 | todo | |
| 2.3 | Scheduled Autopilot | 21 | todo | |
| 2.4 | Execution budgets + restart recovery | 18, 21 | todo | |

## Milestone 3 — Commercial product
| 3.1 | Onboarding (10 stages) | 22 | todo | |
| 3.2 | Updater UI | 25 | todo | core exists in `Updater.swift` |
| 3.3 | Licensing UI | 26 | todo | core exists in `Commerce.swift` |
| 3.4 | Backup and restoration UI | 27 | todo | |
| 3.5 | Sandbox checkout (local stand-in, not a real provider) | 26 | todo | |
| 3.6 | Website backend (local) | 28 | todo | |
| 3.7 | Current DMG + customer documentation | 29 | todo | |

## Milestone 4 — Release candidate
| 4.1 | Performance comparison with Personal | 15 | todo | |
| 4.2 | Extended stability / profiling | 31 | todo | |
| 4.3 | Security + provenance checks | 5, 24 | todo | |
| 4.4 | Consolidated human acceptance | 33 | todo | |

## External blockers (not technical)
IP/licensing clearance · employment authorization · provider terms · Developer ID · notarization · business setup · real payment provider · final user approval.

### 863682e
- [x] Verifier sandbox (integration evidence) · [x] cancel during verification (integration) · [x] repair from failed test (integration, real Codex) · [x] workspace escape refused · [x] concurrent writer refused · [x] cross-conversation task refused (code; unit-level only)
- [ ] Desktop self-healing scenarios in signed app · [ ] Dia tab scenarios · [ ] voice acceptance · [ ] Personal vs Commercial timing comparison · [ ] 48 s Gemini request investigation · [ ] initial-build-failure recovery (repair path covers it, not separately demonstrated) · [ ] resume-without-duplication evidence

### Parity sprint (04d533f)
- [x] Personal vs Commercial, same 10 desktop objectives, same independent checks: Personal 9/10, Commercial 10/10
- [x] Signed-app click and tab fixtures rerun on 63108db
- [ ] Dia existing-tab scenarios (needs safe personal Dia window)
- [ ] Human voice acceptance (EN/Tamil/Tanglish)
