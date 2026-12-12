# Personal 5.5.1 module audit for the hybrid architecture

Method: every `.py` file at `v5.5.1` (b6069c5, excluding `commercial/`) was compared to the upstream Mark LVIII
commit `87ae1c6` that CREDITS.md names. Line matching is an engineering estimate, **not a legal finding**.

## Totals (304 Python files, 104,313 lines)
| Class | Files | Lines | Notes |
|---|---|---|---|
| Path exists upstream (modified upstream file) | 128 | 67,997 | 53,067 lines identical to upstream lines → CC BY-NC 4.0 restricted |
| New Thozha path | 176 | 36,316 | Written after the fork |

## New Thozha files: are they reusable?
| Status | Non-test | Tests |
|---|---|---|
| Clean (no upstream lines, no imports of derived modules) | 16 | 3 |
| Imports derived modules (would need those rewritten) | 27 | 92 |
| Contains ≥3 lines that also appear upstream | 27 | 11 |

Clean, potentially reusable after review: `core/computer_intent.py`, `core/diagnostics.py`, `core/file_open.py`,
`core/project_profiles.py`, `core/temp_capture.py`, `core/voice_catalog.py`, `core/clipboard_privacy.py`,
`core/tasks/snapshot.py`, `core/workflows/__init__.py`, `gui/cursor_motion.py`, `gui/island_motion.py`,
`gui/design.py`, `gui/app_shell.py`, `memory/private_io.py`, `core/preview_server.py`.
(GUI files are PyQt; not usable in a Swift UI anyway.)

Most of Personal's intelligence (`core/desktop_agent.py`, `core/native_desktop.py`, `core/codex_computer_use.py`,
`core/ui_observation.py`, `core/teach_mode.py`, `memory/conversations.py`, `providers/llm_codex_cli.py`,
`gui/island.py`) either contains upstream-matching lines or depends on upstream-derived modules
(`core/__init__`, `memory/config_manager`, `core/tasks/store`, `core/screenview`…). Per-file detail is in the CSVs.

**Conclusion:** reusing Personal's Python code does not make the commercial engine clean. The hybrid engine here
is written new; Personal is used only as a functional/performance benchmark. Third-party licenses: Personal
depends on PyQt6 (GPL/commercial) — the hybrid avoids it; also opencv, mss, pyautogui, playwright, faster-whisper
(all permissive) are not needed in the slice. The `hey_jarvis` wake-word model is not used.

## Why Personal felt smarter than Swift Preview (architectural differences)
1. **Voice-first tool routing.** Personal let Gemini Live decide when to call computer tools; Swift Preview
   routes many requests through its own intent layer and a Codex router. The hybrid restores model-side tool calls.
2. **One planner call per batch.** Swift Preview's measured 3.3 s between actions came from replanning; the hybrid
   executes the whole batch locally (30–125 ms between actions).
3. **Conversation-scoped history fed to the planner** (objectives + executed steps) makes "do that again" work.
4. **Schema-constrained planner output** (`codex exec --output-schema`) removes the malformed-JSON class of failures.
5. **Screen self-knowledge** is a tool backed by real permission checks instead of model guesswork.

None of these require Python. They could be ported to Swift; the Python engine's advantage measured so far is
development speed, not runtime capability.
