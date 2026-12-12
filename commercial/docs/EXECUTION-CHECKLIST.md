# Thozha Commercial — Execution Checklist

Persistent tracker derived from the 36-section master specification and `IMPLEMENTATION-LEDGER.md`.
Status levels: `todo` · `impl` (implemented) · `unit` (unit tested) · `integ` (integrated in app build) ·
`live` (verified in the signed installed app) · `human` (accepted by user). Only evidence-backed states are recorded.

## Milestone 1 — Complete working assistant
| # | Item | Spec § | Status | Evidence / notes |
|---|------|--------|--------|------------------|
| 1.1 | Relevant-tab / relevant-app scoping of observed state | 10 | unit | `ObservationPrivacyTests` (67fe807) |
| 1.2 | Provider boundary scrub on every Live tool result (URL params, secrets, bounds) | 10 | unit | `ProviderBoundary`, `LiveSession.respondTool` |
| 1.3 | Tab URLs sanitized + titles redacted at snapshot scoping | 10 | unit | `ProviderBoundaryTests` |
| 1.4 | Focused-field value only sent when request is about the field | 10 | unit | `testScopedSnapshotDropsQueryAndFieldValue` |
| 1.5 | Screenshot scope at source: front app only by default; sensitive apps excluded; refuse when front app sensitive | 10, 12 | integ | `ScreenVision.captureJPEG(scope:)` — needs live check |
| 1.6 | Visible disclosure when screen data is sent externally | 10 | integ | system message + `lastExternalDisclosure`; UI badge todo |
| 1.7 | Settings UI for exclusion lists | 10 | todo | |
| 1.8 | Generalized observe→act→verify loop (click, scroll, menus, dialogs) | 11 | impl+fixture | `click` (hit-tested, window-clipped, revalidated) and `scroll` added to executor/validator/planner; TextEdit fixture: scroll verified via scroll-bar value, click dispatched (`evidence/scrollclick-*.json`). Planner-driven use in the signed app not yet live-tested |
| 1.9 | Dia scenarios 1–10 on disposable fixtures | 13 | todo | 395e292 harness results reported, not re-verified |
| 1.10 | Gemini Live computer tools from natural voice | 14 | todo | needs human speech |
| 1.11 | Pointer visible behaviour | 16 | todo | needs visual acceptance |
| 1.12 | Dynamic Island illumination | 17 | todo | needs visual acceptance |
| 1.13 | Concurrent agents + spoken results | 18 | todo | |
| 1.14 | Build (official pipeline) + install current checkpoint | 32 | live | `dc6d92a` installed via `build_preview.sh --dmg`; signature strict-verified, authority “Thozha 3.0 Local Code Signing”, Pointer helper bundled; prior 498c1a9 backed up to `~/Applications/.thozha-preview-backups/` |
| 1.15 | Signed-app test pass | 31 | partial | installed binary: `--offline-smoke` passed, `--ui-lifecycle-smoke` passed (synthetic levels). Voice/vision/Dia/Pointer visuals in the installed app not yet exercised |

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
