# Intelligence recovery — Swift port of the hybrid architecture (2026-12-12)

Branch `commercial/foundation`. Reference: `hybrid/prototype` @ `eeb9967` (independently written; used as a functional reference, no code copied from Personal).

## Implemented
- **Batched execution**: `key` and focus `type` steps run back to back without a full Accessibility rescan; any step after a `menu`/`press`, and any step binding a named control, is still rebound against a fresh observation. Menu-bar snapshot cached ≤1.5 s per PID and invalidated by any menu/key action.
- **Engine timings**: `ObjectiveResult` now records first-action, inter-action and planner time measured inside the engine; shown in task results.
- **Per-conversation execution history** (`ExecutionHistory`): actual executed steps feed the planner and the Gemini Live system prompt for follow-ups. Another conversation never inherits it (unit-tested).
- **Saving**: `file:<path>` completion facts are checked on disk (mtime after run start). Save/open panels are driven through the system-wide focused field (measured: AXValue set drives the panel; Unicode keystroke chunks did not). Keys go to the HID tap only when the target is verifiably frontmost.
- **Stale process fix**: after relaunch, actions bound to a dead PID from `NSWorkspace.runningApplications` (root cause of Calculator "press All Clear → failed").
- **Value normalisation**: `value:1,702` matches displayed `1702`.
- **Planner prompt**: all top-level menus represented (alphabetical truncation hid Format/View); no `done` on stale pre-existing results.
- **Gemini Live tools**: `screen_status` (live permission facts), `look_at_screen` (one-off ScreenCaptureKit capture, Thozha windows excluded, in-memory JPEG, Gemini vision, discarded), `remember` (goes to Memory review, never auto-saved), plus existing `delegate`/`set_voice`.
- **Typed path**: "Can you see my screen?" answered locally from real state; "What is on my screen?" performs capture + vision.

## Real-app measurements (production `ObjectiveEngine` + `AXEnvironment`, live Codex CLI planner, independent read-back)
Same four objectives as hybrid: Calculator 37×46 (cold launch), "do that again but with 52 instead of 37", TextEdit new doc + sentence, "now save it as … in ThozhaAcceptance".
Last 3 consecutive runs (12 objectives): **12/12 verified, 12/12 independently confirmed.**

| metric | median | p95 |
|---|---|---|
| first action (ms) | 8326 | 11151 |
| total (ms) | 14692 | 40972 |
| inter-action gap (ms) | 1082 | 13981 |

Planner calls per objective: Calculator 1–3, TextEdit type 1, save 3–6. Earlier runs this session before the fixes: Calculator failed (dead PID), save never succeeded.

| | Personal 5.5.1 (documented) | Swift before | Hybrid eeb9967 | Swift now |
|---|---|---|---|---|
| Calculator + follow-up | n/a same set | failed / unverified | 12.0 / 12.1 s | ~10–13 s verified |
| Inter-action (batched) | ~200 ms batched, 3.6 s median | 3.3 s | 33–125 ms | 0 ms keys; ~1.1 s after menu/press (rescan) |
| Save to named folder | – | failed | failed | verified (31–51 s, 3–6 planner calls) |

Not a like-for-like Personal comparison: Personal's 14-objective benchmark was not re-run (restricted code; requires its own runtime).

## Raw data
[
 {
  "objective": "Calculate 37 \u00d7 46",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 13182,
  "first_action_ms": 9722,
  "planner_ms": 8299,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1124
  ]
 },
 {
  "objective": "Do that again but with 52 instead of 37",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 11962,
  "first_action_ms": 8655,
  "planner_ms": 7619,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1075
  ]
 },
 {
  "objective": "Create a new document and type: Thozha parity sentence 8328.",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 14466,
  "first_action_ms": 11151,
  "planner_ms": 9885,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1136
  ]
 },
 {
  "objective": "Now save it as parity-1797074032.txt in the ThozhaAcceptance folder on the Desktop",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 40972,
  "first_action_ms": 8864,
  "planner_ms": 32096,
  "planner_calls": 4,
  "observations": 6,
  "inter_action_ms": [
   0,
   0,
   0,
   0,
   1182,
   13981
  ]
 },
 {
  "objective": "Calculate 37 \u00d7 46",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 11198,
  "first_action_ms": 7773,
  "planner_ms": 6403,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1126
  ]
 },
 {
  "objective": "Do that again but with 52 instead of 37",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 10227,
  "first_action_ms": 6921,
  "planner_ms": 5877,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1067
  ]
 },
 {
  "objective": "Create a new document and type: Thozha parity sentence 4198.",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 14919,
  "first_action_ms": 11476,
  "planner_ms": 10205,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1161
  ]
 },
 {
  "objective": "Now save it as parity-1797074119.txt in the ThozhaAcceptance folder on the Desktop",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 50599,
  "first_action_ms": 7998,
  "planner_ms": 39465,
  "planner_calls": 6,
  "observations": 8,
  "inter_action_ms": [
   0,
   0,
   0,
   0,
   1151,
   11913,
   14200
  ]
 },
 {
  "objective": "Calculate 37 \u00d7 46",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 38275,
  "first_action_ms": 7969,
  "planner_ms": 20631,
  "planner_calls": 3,
  "observations": 16,
  "inter_action_ms": [
   1089,
   1135,
   2090,
   2103,
   2112,
   2122,
   17263
  ]
 },
 {
  "objective": "Do that again but with 52 instead of 37",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 25119,
  "first_action_ms": 7492,
  "planner_ms": 13305,
  "planner_calls": 2,
  "observations": 11,
  "inter_action_ms": [
   1039,
   1044,
   1053,
   1064,
   1073,
   1075,
   8993
  ]
 },
 {
  "objective": "Create a new document and type: Thozha parity sentence 4008.",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 13044,
  "first_action_ms": 9624,
  "planner_ms": 8319,
  "planner_calls": 1,
  "observations": 4,
  "inter_action_ms": [
   1139
  ]
 },
 {
  "objective": "Now save it as parity-1797074212.txt in the ThozhaAcceptance folder on the Desktop",
  "status": "verified",
  "independent_ok": true,
  "total_ms": 30811,
  "first_action_ms": 7527,
  "planner_ms": 21982,
  "planner_calls": 3,
  "observations": 6,
  "inter_action_ms": [
   0,
   0,
   0,
   0,
   1174,
   12275
  ]
 }
]

## Not verified
- Gemini Live `screen_status` / `look_at_screen` / `remember` in the signed app (needs the Keychain-held Gemini key in the installed app).
- Visible Pointer, Island glow, concurrent agents with spoken results in this build.
- First-action latency is still dominated by one Codex CLI call (~6–10 s). No persistent CLI session was found that is supported for `codex exec`.

## R2 — local dialog continuation (2026-12-12)
- `Observation.dialog` (AX sheet / AXDialog with `AXDefaultButton`). The engine answers a confirmation raised by its own `menu`/`press` step with the default button locally, without a planner call. Never for panels with text input, never for pre-existing dialogs, never without a default button. Replace/overwrite/delete/discard/send/pay wording routes to approval. 3 unit tests (`DialogContinuationTests`); 131 total pass.
- Planner prompt: batch through confirmations instead of stopping.
- Live parity, 3 runs (12 objectives), all verified, independent read-back OK:
  - Calculator / follow-up / TextEdit type: 1 planner call each, 10.5–12.7 s, first action 7.2–9.3 s.
  - Save-as-.txt: planner calls 1 / 3 / 2 (was 3–6); totals ~20.8 s where captured (was 31–51 s).
- Not established: whether the auto-continuation fired in these runs (traces show no dialog press; TextEdit's conversion sheet may not have appeared), Tier-2 fast planner, first-action latency (still ~6–8 s Codex planner time), any signed-app checks.
