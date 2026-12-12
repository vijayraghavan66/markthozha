# Parity A2 — voice forensic audit and first fix (build 516efe9)

## What was found (before the fix: installed build `b617a41`)
- The installed bundle was `b617a41`, signed with the local identity. The source HEAD was `e46fce0`, which only adds documentation, so the installed binary matched the source.
- The running process (PID 16161) used `~/Applications/Thozha Preview.app`. Setup was complete (Live model `gemini-3.1-flash-live-preview`, voice Puck, Codex CLI primary).
- **Voice is off at launch.** Nothing starts Gemini Live until the user presses the workspace mic button. Mini Thozha had no mic button, so the island stayed dark. This alone explains "hello → no response, no glow" unless voice had been started by hand.
- **First failing stage when voice *was* on (`selftest-mic.json`, real mic):** 312 buffers captured, 329 KB converted, but `heard: ""`, `turn_complete: false` and no reply audio. `LiveSession` threw away every mic chunk until `setupComplete` arrived (5.7 s in that run) and whenever 4 writes were still in flight. Chunks were about 33 ms each, so the cap was hit easily. Speech was silently dropped, which broke the provider's turn detection.
- Voice errors were hidden whenever `voiceOn == false`.
- The robotic voice came from `SelfTest` (`/usr/bin/say`). The normal output path has no system TTS.
- Converter check (standalone, sine input): 48 kHz→16 kHz mono output is within 0.6% of the expected frame count, so it is not a source of silence.

## Fix in `516efe9`
- Ordered, bounded transport: mic audio is combined into 100 ms frames, with one write in flight at a time. Audio captured before setup is held, up to 3 s, and sent once the session is ready. Only overflow drops audio, oldest first, and each drop is counted.
- Voice errors are kept in `voiceError` and stay visible in the workspace and Mini Thozha after voice stops.
- Mini Thozha now has a mic button and shows the live voice status.
- New opt-in "Listen on launch" switch (`autoListen`), off by default. It starts voice only when onboarding is done and a key is present.

## Status
| Item | State |
| --- | --- |
| Unit tests (54) | passed |
| Installed build = HEAD 516efe9, same designated requirement | verified |
| Real voice "hello" → audible Gemini reply, island glow | **pending user acceptance** |
