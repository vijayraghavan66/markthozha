# Commercial Edition — Architecture Decisions

## ADR-001: Native Swift shell instead of PyQt6 (accepted, done in stages)

**Problem.** PyQt6 is GPL-3.0. Selling a closed-source app needs either a Riverbank commercial licence or a different UI toolkit. The current UI (`ui.py`, inherited `gui/`) is also Mark-derived, so it would need rewriting anyway.

**Options compared.**
| Option | Licence | Cost | Native feel | Rewrite effort |
|---|---|---|---|---|
| Keep PyQt6 + Riverbank commercial licence | Commercial | About £550/developer/year (check current price) | Medium | Small, but the inherited UI still has to be replaced |
| PySide6 | LGPL-3.0 | Free | Medium | Small. Same LGPL relinking duties. |
| **SwiftUI/AppKit shell + Python engine as a separate process** | Apple SDK | Free | **Best** (notch, display sync, Keychain, notarisation) | Medium |
| Full rewrite in Swift | — | Free | Best | Large. Loses the Python agent stack. |

**Evidence.** The native pointer built here (`commercial/pointer`) holds a steady 8.33 ms frame interval at 120 Hz (p50 = p99, 673 frames), never takes focus, uses no idle CPU (its display link pauses when nothing moves) and starts in under 1 s. The PyQt6 pointer runs on a Qt timer and needs a Python event loop.

**Decision.** UI surfaces (Dynamic Island, Pointer, workspace, onboarding) become native Swift. The intelligence engine stays in Python and runs as a separate process, talking over newline-delimited JSON on stdio or a Unix socket, with the same protocol style as the pointer. Keeping it a separate process keeps the boundary clear and lets each side be tested on its own. **We are not migrating everything at once.** The personal edition stays on PyQt6.

## ADR-002: Code layout and branches
- `commercial/` holds only code that is cleared or a candidate for clearance. Each module records its provenance in `PROVENANCE.md`.
- Restricted code is never imported from `commercial/`. A test will enforce this (TODO C1.3).
- Branches: `commercial/foundation` (this branch, from `develop`). `release/5.5`, `v5.5.1` and `develop` are untouched. A clean commercial repo with no Mark history gets created once the engine rewrite starts, so the source you sell has no restricted git history.

## ADR-003: Pointer is a renderer only
The pointer process draws only. It doesn't click, type or make authorization decisions. The controller sends commands that return in under 0.1 ms, so visuals can't add delay between batched desktop actions. Waiting for the cursor to arrive is optional and only used for guidance.

## ADR-004: Engine rewrite boundary (planned)
The capabilities to keep, each re-specified in plain functional terms before it's rewritten:
- Gemini Live session
- GPT planner
- desktop loop (observe → plan → act → verify)
- menu toolkit
- conversation store
- global memory and instructions
- task engine and its child agents
- identity

Each rewritten capability has to pass the matching personal-edition acceptance check (the 5.5/5.5.1 desktop suite, the 5.1 conversation tests and the identity probe), which gives a measurable check that the two editions match.

## ADR — Sandboxed verification via Seatbelt (863682e)
Decision: run generated code only under `sandbox-exec` with a deny-default profile on a staged copy. `sandbox-exec` is deprecated but present and enforced on current macOS; a startup self-probe guards against silent loss of enforcement. Alternative (Codex verifier turn as in Personal) rejected for commercial builds because it depends on CLI availability/terms. No unsandboxed fallback.
## ADR — Direct click and ObjectiveEngine share one task (863682e)
Escalation reuses the click task id (`startObjective(continuing:)`); one `DesktopInputLock` owner across both.
