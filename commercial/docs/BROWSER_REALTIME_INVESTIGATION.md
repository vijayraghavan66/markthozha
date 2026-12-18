# Real-time browser investigation — session 18 Dec 2026 (17:02–17:12 UTC)

Evidence: local `conversations.json`, `tasks.json` (browser_live records), `execution-traces.json`.
Not available in logs: raw audio, Gemini wire events, per-call tool arguments, VAD timings.

## What happened (evidence)
| Symptom | Evidence | Category |
|---|---|---|
| "Search iPhone on Amazon" failed repeatedly | `type failed` ×17 across 3 sessions, every time | **Tool execution bug** |
| Flipkart reopen blocked | `refused | repeat of uncertain step: open` | **Recovery-policy bug** |
| Unrelated words acted on | user turns "restaurant", "holiday", "akka", "Hello", song lyrics; user said music was playing | **Speech input (VAD picked up background audio)** |
| "மறுபடியும் சாரி / குழப்பம்" | Model's response after each failed `type`; ~10 times | **Model reaction to tool failure** |
| Withdrawn-call system messages in chat | 4 `toolCallCancellation` notices | UI noise |

Root cause of the `type` failures: `browser_control action=type` only accepted an `index` from
`inspect`, while the guidance tells the model to use stable `#e12` ids from the live context. Every
element-id `type` call returned "text and index required", so no site search ever worked. The model
then apologised and retried, which produced the confusion loop and most of the slowness.

## Fixes (commit after 9cc868c)
- `type` with `element=` now goes through the verified interaction engine (`fill`), with optional `submit=true` (Enter).
- Idempotent navigation (`open`, `search`, `select_tab`) is never refused as an "uncertain repeat".
- Gemini Live VAD: `startOfSpeechSensitivity = START_SENSITIVITY_LOW` to reduce background-audio turns.
- Guidance: one call for simple commands, no repeated apologies, ignore noise fragments, never re-ask.
- back/forward/reload: returns when navigation commits (50 ms polling, ≤600 ms) instead of fixed 600 ms.
- Every browser step now records monotonic dispatch→result latency and failure cause in the task event log, so the next live session yields real p50/p95.
- Withdrawn-call notices removed from the chat transcript (calls are still skipped).

## Measurements
No before/after latency numbers: previous logs only stored second-resolution event times, and this
managed Mac cannot run the app. Instrumentation added above enables measurement in the next session.

## Competitor architecture (not researched in this pass)
Network research of Skydive/Freefall/Browser Use/Stagehand was not performed in this session; licenses
for freefall and open-skydive variants already exist under `commercial/licenses/`. Still open.

## Remaining limitations
- Echo leakage: voice processing is enabled, but music from other apps is not echo and still reaches the mic; low VAD sensitivity reduces, not eliminates, this.
- No local fast-path bypassing Gemini for simple commands yet; latency is still dominated by the Live round trip.
- No visual streaming to Gemini Live.
- WKWebView JS events are untrusted (`isTrusted=false`); sites that check this need the native-input fallback, which exists for click but not yet verified live.
- Live acceptance not performed (managed device).
