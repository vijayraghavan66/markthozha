# Personal 5.5.1 ↔ Preview feature-parity matrix

Benchmark: user-accepted Personal 5.5.1 (`v5.5.1`) and its evidence in `docs/verification/`.
Preview evidence lives in `commercial/docs/evidence/`. Personal code was used only as a
behavioural reference; no Personal implementation was copied (provenance gate passes).

Status key: **Parity** = verified equal or better · **Partial** = implemented, not verified to Personal's level ·
**Regression** = worse than Personal · **Missing** = not implemented · **User** = needs owner participation.

| Area | Personal 5.5.1 (accepted) | Preview now | Status | Evidence / gap |
|---|---|---|---|---|
| Mic capture → Gemini Live | Works, owner-accepted | **Was sending pure silence** on the built-in mic (fixed in this checkpoint, see below) | Regression → fixed, **User** to confirm | `/tmp` probe: old path RMS 0.0, fixed 0.0019 with spoken phrase |
| Ambient noise | Adaptive floor, quiet-speech tuned | Adaptive attenuation with no hard cutoff; floor freezes during playback | Partial | Synthetic attenuation tests; real quiet speech pending |
| Echo / barge-in | AEC + playback gate | Apple voice-processing AEC; removed hard playback cutoff; stale playback completions ignored | Partial | Real interruption and echo tests pending |
| Tamil / Tanglish / English | Language hints, owner voice untested | Same instruction approach | Partial · **User** | Earlier synthetic turns returned empty transcripts; cause not yet found (that path bypasses the mic) |
| Voice selection / NL change | Works | `set_voice` tool + text commands, reconnect in same chat | Partial | Not live-verified |
| Session recovery | Reconnect keeps chat | Resumption handle on first compatible retry; bounded setup watchdog and fallback with chat context; old session events dropped | Partial | Earlier synthetic probe reconnected in 3.7 s; new production path awaits live recovery test |
| Identity | Thozha / Vijay, rename | Same | Parity | c3 routing evidence |
| Routing without prefixes | Gemini delegates | Intent router 10/10 | Parity | c3 evidence |
| Streaming text | n/a (voice-first) | Implemented; Gemini first token ~11 s (thinking) | Partial | selftest-stream |
| Dynamic Island idle/glow/activity | Accepted | Rebuilt; not hovered/navigated live | Partial | c23 |
| Mini Thozha navigation | Accepted | Implemented; not live-verified | Partial | — |
| Desktop execution | 14/14 independent checks, ~0.2 s batched steps | 4/4 independent checks | Partial | Fewer objectives tested; latency not benchmarked side by side |
| Pointer | Ghost cursor in execution | Native overlay; Show Me demo works; Guide/Explain not live | Partial | onboarding evidence |
| Browser | Real browser tool | Tab control failed (Automation consent) | Regression · **User** | c4 |
| Conversations / no noise chats | Accepted | Implemented with tests | Parity (tests) | — |
| Universal memory / instructions | Accepted | Implemented with tests | Parity (tests) | — |
| Background agents + ownership | Real runs | Real Codex run, children owned | Parity | selftest agents |
| Voice during agents | Not formally accepted | Synthetic overlap verified | Partial · **User** | selftest |
| Keychain prompts | n/a | One prompt per build (no Team ID) | Partial | RELEASE-BLOCKERS |

## Root cause of "Preview doesn't hear me" (this checkpoint)

Apple's voice-processing I/O (enabled for echo cancellation) delivers the built-in mic as
**9 identical deinterleaved channels at 48 kHz**. Preview handed that buffer straight to
`AVAudioConverter(9 ch → 1 ch 16 kHz)`, whose default channel map is `[-1]` — i.e. no
source channel — so every converted chunk was digital silence. The meter looked alive
(it read channel 0 before conversion) while Gemini received nothing. Fix: explicit mono
downmix from channel 0 before resampling, plus live pipeline counters in Diagnostics.
