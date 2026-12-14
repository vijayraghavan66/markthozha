# Commercial Provenance Register

| Module | Author | Written from | Inherited code used | Checks |
|---|---|---|---|---|
| `commercial/pointer/Sources/ThozhaPointer/main.swift` | Vijay Raghavan P (AI-assisted) | `POINTER-SPEC.md` | None. Different language (Swift), only Apple frameworks, no Qt | Written new on 2026-12-12. No import of the project's Python code. |
| `commercial/pointer/pointer_client.py` | Vijay Raghavan P (AI-assisted) | ADR-003 protocol | None. Standard library only | `grep` shows no `core`/`gui`/`main` imports |
| `commercial/pointer/acceptance.py` | Vijay Raghavan P (AI-assisted) | — | None. Uses pyobjc (MIT) | Test harness, not shipped |

The pointer's design came from *behaviour* seen in the personal edition (spring motion, a hotspot, highlighting). The personal edition's `gui/ghost_cursor.py` and `gui/cursor_motion.py` are Vijay's own new files anyway (they don't exist in Mark LVIII), so no third-party expression was copied.

**Note on AI-assisted code:** if you register copyright, describe your own creative contribution accurately and keep this register.

- 3e80aa1: `CodingAgent.swift`, `AppModel+Coding.swift`, click recovery ladder — original Swift written for commercial; Personal `actions/dev_agent.py`, `core/codex_workspace.py`, `core/codex_verifier.py` consulted as behavioural reference only; no Personal code copied or translated. Uses official Codex/Claude CLIs via documented flags; never reads CLI auth files.

### 863682e
New files `CodingSandbox.swift`, `ExecutionLearning.swift`, `SelfHealingSecurityTests.swift`: original. Behavioural reference only: Personal `core/codex_verifier.py`, `core/codex_workspace.py`. No Personal Python module is included in the commercial distribution. Provenance gate: PASS.

### 68953ae / visual fixture follow-up
The installed-app visual-capture self-test uses Apple's Vision framework for local OCR of a disposable Thozha-owned fixture window. The captured image remains in memory and is neither persisted nor sent to a provider. Vision is an Apple SDK framework, not a third-party package; the provenance allowlist and SBOM include it.
