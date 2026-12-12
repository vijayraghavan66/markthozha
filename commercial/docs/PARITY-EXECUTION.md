# Preview parity execution plan

Accepted functional reference: Personal `v5.5.1`. Preview starting checkpoint: `a539ed5`. This document orders the work; [PARITY.md](PARITY.md) tracks the capability comparison. Do not replace Personal without explicit user acceptance or offer Preview for sale before legal clearance. Do not copy restricted implementations or use Personal credentials.

| Gate | Scope | Evidence required |
| --- | --- | --- |
| A. Assistant | Native Gemini Live audio, selected reasoning engine, real background execution, island and Mini navigation | Installed Preview and human microphone tests, selected voice and barge-in, multilingual prompts, true parallel conversation/agent execution, independently checked output |
| B. Computer | Desktop, Pointer, browser, follow-ups and latency | Disposable fixtures, held-out objectives, fresh validation, native postconditions, paired Personal/Preview timing with planner/AX/screenshot counts |
| C. Advanced | Teach Mode, reviewed skills, checkpoints, routines | Real demo and replay, safe cancellation and recovery, no duplicate side effects |
| D. Product | Native UI, lifecycle, security, standalone distribution and sandbox business flows | Installed UI evidence, sustained resource and failure tests, clean-machine install, security and provenance review; no live payments |
| E. Acceptance | Consolidated user session and release candidate | User acceptance distinct from automated and provider evidence; commercial release remains independently gated |

## A1: voice transport and capture hardening

Static audit found a hard playback-era mic cutoff, optimistic delivery counters, unsynchronized socket state, discarded session resumption handles on reconnect, and delayed preference changes that were not scoped to a session. The installed bundle reported `35f76f9` before this checkpoint despite the branch being at `a539ed5`. The microphone mono extraction is retained. Gemini's native PCM output is the only conversational playback path. The optional `--selftest mic` now asks for human input and records only counters in its report; like normal voice, transcripts are saved to the test conversation. The separate synthetic probe is not human acceptance.

Diagnostics distinguish capture, successful local WebSocket writes (not server acknowledgements), provider-produced audio bytes and player playback completions. First-audio time is from first input transcription, not acoustic end-of-speech latency. AEC and Gemini's detector remain primary; local attenuation has not been tuned against real speech. Device changes, interruption quality, recovery under live failures, sustained performance and human acceptance remain open.

Consolidated session: use Preview only; if macOS requests Keychain access, decide in the system dialog. With Diagnostics open, ask a normal English question, interrupt the native reply, speak quietly, then try Tamil and Tanglish. Ask for another voice; verify playback changes in the same chat. Switch chats and return. Start a disposable development task and keep talking; verify real child activity in Mini and check the artifact in the originating chat. Try a safe TextEdit objective. Share only counters and pass/fail, not keys or private transcripts.

Technical progress is not commercial clearance. No independent clean-room or legal review is inferred from the provenance scanner.
