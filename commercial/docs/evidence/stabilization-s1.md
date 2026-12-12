# Stabilization S1 — crash, planner, observation (installed build 600b173)

## Crash (user-reported "quit unexpectedly")
- Report: `Thozha Preview-2026-12-12-130531.ips`, build **516efe9**.
- `EXC_BAD_ACCESS / SIGSEGV`, KERN_INVALID_ADDRESS 0x320, main thread.
- Stack: `swift_getObjectType` ← `swift_task_isCurrentExecutor` ← SwiftUI `Task.immediate` ← `_TaskValueModifier2` ← `onChange` dispatch.
- Root cause: `IslandView` used `.task(id: level > 0)` whose id flipped on almost every 30 Hz audio-level update, so SwiftUI cancelled and recreated the task continuously. The crash happened inside that task-restart path.
- Fix: removed the task loop. The glow is now a dedicated `IslandGlow` view driven by an isolated `AudioLevels` observable. The remaining `.task(id:)` (CLI status in onboarding) was replaced by explicit `onAppear`/`onChange`.
- Related performance defect: `micLevel`/`playLevel` were `@Published` on `AppModel`, so the whole workspace (including the chat transcript) re-rendered 30×/s while listening. Measured ~60% CPU on e69c428; ~20–25% on 600b173 with voice listening (auto-listen on). Not yet acceptable; idle without voice still to be measured.
- No new crash reports since install (observed ~2 min only; extended soak still pending).

## Planner `valueNotFound steps[0].target`
- `PlanStep.target` was a non-optional `String`; the model returned `null` for a `done` step.
- Fix: tolerant decode (null/missing/numbers normalised), then `PlanValidator` checks fields per action (press/menu/open_app need target; type/key need text; done/fail need none). Unknown actions are rejected.
- Bounded repair: the validation error goes back to the planner (max 3 attempts). Transient provider errors get one retry. Malformed steps are never executed.
- Unit tests: `PlannerRobustnessTests` (9 cases). 63/63 passing.

## "Could not observe the target application"
- `observe(app:)` threw a generic error whenever the app wasn't already running (exact `localizedName` match only). It never launched the app or waited for it.
- Fix: case-insensitive name/bundle-id resolution, launch if installed, bounded wait for an AX window (≤8 s, 120 ms polls), typed `ObservationError` (permission / not found / launch failed / not ready). The error is shown in the result.
- `AXStaticText` values are now observed, which exposes displayed results as `value:` facts. History/record entries are excluded (they caused false "already satisfied" verifications).
- New `key` action: unicode keystrokes posted to the target pid only.

## Real-app evidence (ThozhaAcceptance, Codex CLI planner, real Calculator/TextEdit/Finder)
| Objective | Status | Independent check | Planner calls | ms |
|---|---|---|---|---|
| Clear, 125 ÷ 5 | verified | display = 25 | 2 | 34694 |
| 24 × 17 | verified | display = 408 | 1 | 27595 |
| Clear, 19 + 23 | verified | display = 42 | 2 | 36433 |
| TextEdit new document | verified | docs 0→1 | 2 | 33242 |
| Select all + bold | verified | font → Helvetica-Bold | 1 | 17616 |
| Finder list view | verified | — (probe empty) | 1 | 10258 |
| Make plain text | verified | font → Menlo | 2 | 36018 |

Durations are dominated by Codex CLI latency (~10–15 s per call). They are well above Personal's 14 s median, so **performance parity: FAILED / pending**.

## Engine change
- The "already performed" guard no longer blocks intentional repeats within one plan (e.g. pressing "5" twice).
- An intermediate expectation miss no longer aborts a batch; the completion fact decides.

## Voice
- Task outcomes (computer + agents) are now sent as system text to the live session of the originating conversation.
- Native voice path is unchanged since 516efe9. **User acceptance pending.**
