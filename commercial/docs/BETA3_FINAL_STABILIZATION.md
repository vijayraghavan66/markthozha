# Beta 3 — Final stabilization round

Base `ef9198a`. Source-level and unit-tested only; no install, launch, microphone, provider call or live browser on the managed host.

## Fixed

| # | Sev | Defect | Location | Fix |
|---|---|---|---|---|
| S1 | High | Barge-in cancellation missed tool calls that had not yet polled `isCancelled`: their "first seen" stamp was taken lazily after the cutoff. | `AppModel.swift` `LiveCancelRegistry` | Calls are registered on arrival; unknown ids are treated as pre-cutoff. |
| S2 | Medium | Results of withdrawn (`toolCallCancellation`) calls for browser/observe/look/click tools were still sent to Gemini as current. | `AppModel.onLive` | All voice tool responses now check the withdrawn set (6 sites). |
| S3 | Medium | Unbounded growth of `settledLiveToolIDs`, `cancelledLiveToolIDs` and the registry's cancelled set in long sessions; registry pruning dropped live entries. | `AppModel.swift` | Bounded; pruning only removes already-cancelled entries. |
| S4 | High (security) | A dangling symlink inside an allowed root passed `FileToolPolicy.authorize(forWriting:)` because `fileExists` follows links; a write could escape the root. | `FileTools.swift` | Uses non-following `attributesOfItem`. Test added. |
| S5 | Low | Ducked playback volume and barge-in state survived `VoiceEngine.stop()` into the next session. | `VoiceEngine.swift` | Reset on stop. |
| S6 | Telemetry | No local speech-end timestamp. | `ThozhaCore/SpeechEndDetector.swift`, `VoiceEngine.capture` | Energy detector (150 ms onset, 500 ms hangover, ignored during assistant playback) marks `LatencyTrace.speechEnd`. Telemetry only; never gates audio or turns. |

## Reviewed, no change needed
- Voice reconnection: generation token + `voiceRetry`, cancelled on stop; bounded at 3 attempts; quota/auth stop instead of reconnecting.
- Background tasks in `AppModel.swift`: voice tool tasks are generation-guarded; durable tasks run under `DesktopInputLock` with task-state persistence. They are not individually cancellable `Task` handles — cancellation is cooperative via registries/ledgers.
- File policy: roots, hidden/denied components and extensions, symlink refusal.

## Not done / unverified
- Prediction reuse/rejection accuracy is counted in logs (round 2) but **not measured** on real speech.
- Full end-to-end tests with controlled providers (input → feedback) were not added; existing tests remain component/simulation level.
- No broad audit of `Beta2Companion`, `BrowserEngine` timers or Ollama unload under memory pressure.
- Speech-end thresholds unvalidated against real microphones.
- All live acceptance (voice, browser, providers) remains NOT TESTED.

## Evidence
`swift test`: 916 tests, 0 failures (3 new in `FinalStabilizationTests`).
