# Voice / realtime research — Gemini Live transport, interruption, tools

Research only; no production files changed. Sources inspected at the revisions below.

| Repo | Revision | License |
|---|---|---|
| google-gemini/gemini-live-api-examples | `349692e` | **No LICENSE file; GitHub API reports none.** Reference/read-only — do not copy code. |
| pipecat (Daily) | `16c2a9a` | BSD 2-Clause |
| LiveKit Agents | not cloned | not inspected |

## Matrix

| Concern | Best evidence | Thozha today | Delta |
|---|---|---|---|
| Audio send path | `command-line/python/main.py:25-45` (mic queue `maxsize=5` = backpressure); `mediaUtils.js:24-93` (16 kHz worklet, explicit deviceId) | `LiveSession.swift:156-242` coalesces to 100 ms frames, 3 s cap, drop-oldest counted — stronger than both | keep; expose `transportStats` (exists) in diagnostics |
| Playback barge-in | `playback.worklet.js:13-22` (interrupt clears queue); `mediaUtils.js:523-527`; `main.py:83-86` (drain output queue on interruption) | `VoiceEngine.swift:222-227` generation bump + `player.stop()`; `AppModel.swift:1770` | matches best practice; add generation to *announcement* tasks too |
| Turn detection / interruption config | `geminilive.js:189-197,392-402` (`silenceDurationMs`, prefix padding, sensitivities, `activityHandling`) | `LiveSession.swift:127-128` `START_OF_ACTIVITY_INTERRUPTS`, AAD disabled:false, no tuning knobs | expose prefix padding / silence duration; Pipecat `user_turn_controller.py:65-74` shows start/stop strategies must be independently tunable |
| Reconnect budget | Pipecat `gemini_live/llm.py:1815-1860` (`MAX_CONSECUTIVE_FAILURES=3`, reset after 10 s stable), `2017-2095` re-seed | `AppModel.swift:1903-1918` linear 1/2/3 s, reset on `turnComplete`, resume **only on first** attempt | reset on `.ready`; resume every attempt; jittered backoff |
| Resumption | `LiveSession.swift:344-345` stores handle; Pipecat `llm.py:2585-2590` | handle accepted but unused after first retry; `goAway` = immediate close (`:366`) | proactive reconnect on `goAway`, keep queued audio |
| Function calls | `script.js:319-373` fan-out + `scheduling`; `geminilive.js:124-149,345-362` `behavior`; Pipecat `llm.py:585-632,2158-2181` | `LiveSession.swift:258-261` one response, no `behavior`, no `scheduling`; no dedupe by call id | see P3/P4 |
| Tool cancellation | Pipecat per-tool `cancel_on_interruption` (`llm_service.py:1284-1288`); GLE reports cancellation only | `LiveSession.swift:362-365` emits ids; `AppModel.swift:1784-1786` logs a note, work keeps running | registry of cancelled ids |
| Continuity | Pipecat `llm.py:2017-2095` seeds history only when no handle | `AppModel.swift:1719-1721` seeds only on fresh session | seed on fallback + goAway |

## Prioritized recommendations

**P1 — Fix the reconnect budget (highest value).** In `AppModel.swift:1903-1918`, `resume` is taken only when `reconnects == 0`, so the *second* drop loses context by construction. Reset `reconnects` on `.ready` (`:1762`) rather than only on `.turnComplete` (`:1772`), pass `live?.resumptionHandle` on every attempt, and replace `delay = reconnects` with `ProviderHealth.retryDelay(attempt:)` (`Reliability.swift:52-61`, already jittered/capped). Keep the 3-attempt ceiling.

**P2 — Handle `goAway` before the socket dies.** `LiveSession.parse` (`:366`) converts `goAway` to `.closed`, discarding any `timeLeft`. Emit `.goAway(timeLeft)` and have AppModel start P1's reconnect with the current handle while audio is still flowing, instead of waiting for a read error. Preserve `pcmQueue` across the swap (currently wiped in `disconnect()` `:148-151`).

**P3 — Declare tool behavior and schedule results.** Add `"behavior": "NON_BLOCKING"` to `delegate`, `coding_agent`, `agents`, `task_control` and `"BLOCKING"` to `set_voice`, `screen_status`, `remember` (`LiveSession.swift:378-490`), and attach `scheduling` to each `functionResponse`: `WHEN_IDLE` when the model should speak the outcome, `SILENT` when it is context only (`AppModel.swift:1818,1853,1858,1876`). Pipecat gates this by model version (`llm.py:563-632`); do the same, since older 3.x Live rejects the fields. Mirror Pipecat's belt-and-braces (`llm.py:2175-2181`): providers have documented `scheduling` both inside `response` and as a sibling — send both.

**P4 — Deduplicate tool calls across resume.** There is no completed/cancelled-id set (`grep` finds none). A re-sent `delegate`/`coding_agent` after resumption starts a duplicate task (real cost, real desktop input). Add `respondedToolIDs`/`cancelledToolIDs` in AppModel keyed by `id`; skip already-settled ids, and on `.toolCallCancellation` (`:1784`) record ids, suppress late `respondTool`, and set a cooperative cancel flag for the matching `Task` (Pipecat `llm.py:1328-1361`).

**P5 — Per-tool cancellation policy, not one rule.** Long jobs (`coding_agent`, `delegate agents/computer`) should answer immediately with `task_id` and never be cancelled by barge-in; one-shot actions (`mac_action`, `click_control`, `set_voice`) should. This is Pipecat's `cancel_on_interruption` split (`llm_service.py:1284-1288`, `llm_switcher.py:113-137`). Note a tool being cancelled must not be reported to the user as "stopped" unless the executor actually stopped — the existing test `VoiceReliabilityTests.swift:158` already encodes this.

**P6 — Deliver outcomes as tool results, not fresh user text.** `scheduleVoiceOutcome` (`AppModel.swift:1993-1994`) injects `realtimeInput.text`, which opens a new user-ish turn and ignores scheduling. Where a task corresponds to a still-open NON_BLOCKING call, send an intermediate (`will_continue: true`) then final response with `WHEN_IDLE`; otherwise append an uninterruptible context note and let the next turn speak it (Pipecat `connector.py:294-306,395-398`: results must survive interruption even when speech is cleared).

**P7 — Stop full reconnects for audio route changes.** Every `AVAudioEngineConfigurationChange` becomes `.closed` (`AppModel.swift:323-328`), burning a resume attempt and cutting speech for a Bluetooth switch. Rebuild `AVAudioEngine` in place (`VoiceEngine.start()`), keep the socket, and only escalate to `.closed` if `AudioDevices.id(forUID:)` no longer resolves. `AudioRecoveryGate` already prevents stale notifications; reuse its generation as the "same session" check.

**P8 — Echo-cancellation pitfall with split devices.** `VoiceEngine` enables voice-processing I/O (`:86-88`) but also sets independent input/output device IDs (`:75,85`). VPIO is normally an input/output *pair*; with a mismatched pair, AEC may silently degrade or `setDevice` may fail. Detect `inputDeviceUID != outputDeviceUID`, and either route both to the same device, fall back to system default, or warn and disable the ambient gate. **Unverified without hardware** — needs a real device test before changing behaviour.

**P9 — Language hints: keep both languages always.** `TranscriptionHints.forLanguage` (`LiveSession.swift:43-56`) gives `.english` → `en-IN,en-US,ta-IN` and `.tamil/.tanglish` → `ta-IN,en-IN`; `.auto` drops `en-US`. Since the model should answer in the user's language without routing, hint `["ta-IN","en-IN","en-US"]` for every mode and let the prompt decide. Keep `mode: VERBATIM` (`:61`) and add to `liveContract` (`:1614-1635`): *"Never translate, paraphrase or 'correct' the user's speech; quote their words as spoken. If the transcript is in another script than they used, ask once."* Custom vocabulary is app-name heavy already; add per-browser names only when enabled.

**P10 — Credential placement (security).** `LiveSession.connect` puts the raw API key in the WebSocket query string (`:111-112`). Query strings reach proxy logs, crash reports and `URLSession` diagnostics more readily than headers. Prefer `x-goog-api-key` on the `URLRequest`, or ephemeral tokens minted out-of-process (GLE `server.py:44-55`: `uses: 1`, 30 min expiry, 1 min new-session window). Note the demo's `0.0.0.0` token endpoint is not a model to copy.

## Security / permissions implications

- Tool `behavior`/`scheduling` change *who speaks when*; a NON_BLOCKING `delegate` plus `SILENT` must never be described as completed — the contract at `AppModel.swift:1899-1901` already forbids it, keep it after P3.
- Tool-id dedupe (P4) is also a permission control: duplicate `click_control`/`mac_action` would double-perform desktop input under the same user authorization.
- Ephemeral tokens should be scoped, single-use and short-lived; never log the URL (`:112` comment is correct — preserve it).
- Device-change handling (P7) must not silently switch microphones: an unresolved UID must error, not fall back (`VoiceEngine.swift:43-51`).
- `VERBATIM` transcription persists user speech as spoken — consistent with not translating it.

## Marked unverified

- `goAway.timeLeft` field name/shape: inferred from the Live API, not asserted by any inspected file.
- Gemini 3.1 Flash Live default `behavior` when omitted (BLOCKING vs NON_BLOCKING): pipecat's thresholds (`llm.py:563-583`) stop at 3.8; Thozha's model string is `gemini-3.1-flash-live-preview`. Verify against provider docs before shipping P3.
- VPIO behaviour with mismatched input/output devices (P8) — needs hardware.
- Whether a resumed session re-delivers in-flight `toolCall`s (P4 rationale) — plausible from pipecat's dedupe set, not directly observed.
