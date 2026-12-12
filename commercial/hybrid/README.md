# Thozha hybrid prototype (branch `hybrid/prototype`)

Status: **experimental vertical slice. Not integrated into the Swift app. Not a decision to rewrite.**

## Architecture
- Swift app (existing `commercial/app`): UI, Island, Pointer helper, onboarding, settings, credentials.
- Python engine (`engine/thozha_engine`): Gemini Live voice, screen status/understanding, batched desktop planner, background agents.
- IPC: JSON lines over the stdin/stdout pipes of a child process spawned by the signed app. No socket or port. Secrets only in the first `configure` message; never argv/env/logs. Engine emits `pointer`, `level`, `voice_state`, `task`, `transcript`, `result` events; Swift forwards `pointer` to its own ThozhaPointer helper and `level` to the Island.
- `tools/drive.py` drives the engine over that same IPC (stand-in for Swift until the Swift client exists).

## Provenance
All engine files were written new for this branch. None import or copy Personal modules.
Dependencies: PyObjC (MIT), numpy (BSD), sounddevice (MIT), google-genai (Apache-2.0). No PyQt.
Personal's module audit: `docs/HYBRID-AUDIT.md`, `docs/personal-module-provenance.csv`, `docs/personal-new-module-dependencies.csv`.

## Measured (disposable fixtures, Codex CLI, engine run from development venv, 2026-12-12)
| Objective | Path | Result | Planner calls | First action | Between actions | Total |
|---|---|---|---|---|---|---|
| Open Safari and go to YouTube | local | verified (active tab URL) | 0 | – | – | 1.89 s |
| Open google.com in Chrome | local | verified (active tab URL) | 0 | – | – | 0.68 s |
| Calculator: clear, 37 × 46 (cold launch) | planned | verified (display read 1,702) | 1 | 11.5 s | ~33 ms | 12.0 s |
| "do that again but with 52 instead of 37" | planned, context | verified (display read 2,392, independently re-read) | 1 | 11.5 s | ~33 ms | 12.1 s |
| TextEdit: new plain doc + type sentence | planned | verified | 1 | 9.5–13.0 s | 35–125 ms | 10.1–13.9 s |
| "now save it as … in ThozhaAcceptance" | planned | **FAILED** (file absent, 3 plans, 34–50 s) | 3 | – | – | – |
| Two concurrent background objectives (Codex) | agents | both verified (RESULT.md present, hashed) | 1 each | – | – | 14.4 s / 20.4 s |
| "Can you see my screen?" (`screen_status`) | local | correct facts: Accessibility on, Screen Recording on, no continuous watching | 0 | – | – | 0.03 s |

Inter-action latency inside a batch is now 30–125 ms (Personal's optimized median was 3.6 s; Swift Preview measured 3.3 s). First-action latency is still dominated by one ~8–13 s Codex call.

## Not verified
- Gemini Live voice through this engine (code exists in `voice.py`; not run, because reading the Gemini key needs the Swift app's Keychain path).
- Swift ↔ engine integration and bundled Python runtime.
- Pointer visibility: 112 pointer commands reached the real helper during a TextEdit run; no frame-accurate visual check was made.
- Save-panel workflow: keystrokes reached TextEdit, but `cmd+s` produced no visible save panel on a duplicated document; root cause open.
