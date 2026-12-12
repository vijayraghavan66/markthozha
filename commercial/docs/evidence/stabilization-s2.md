# Stabilization S2 — evidence (build bde8d00)

## CPU (measured, `ps -M` deltas + `sample`)
| Condition | CPU | Notes |
|---|---|---|
| Installed 600b173, voice on, silent | ~21% | 100% on one CoreAudio realtime thread (BNNS / VoiceProcessor DSP); main thread idle in run loop |
| Standalone AVAudioEngine + voice processing (no Thozha code) | 12–20% | same cost reproduces without any app code |
| Same, `isVoiceProcessingBypassed = true` | 0% | |
| Same, voice processing off | 0% | |
| Installed bde8d00, voice not yet started (Keychain prompt pending) | 0.0–0.1% | |

Conclusion: the remaining listening CPU is Apple's echo-cancellation DSP, not SwiftUI or Thozha code.
Not yet changed: disabling it would let Thozha hear itself on speakers. Option for a later round: a
"headphones / no echo cancellation" setting. Voice-on CPU of the new build not yet measured (needs Keychain approval).

## Pointer root cause
- Helper is bundled, signed and renders (120 Hz, p50 8.3 ms; screenshot `pointer-overlay-render-s2.png`).
- Preview only moved the pointer *after* a step, and only when the step target exactly matched a cached
  label frame. Calculator/TextEdit runs use `key`, `type` and `menu` steps → zero pointer events.
- Fix: `ObjectiveEngine.onBeforeStep` (same observation the engine acts on) → pointer moves to the
  element / focused text field / value display before dispatch; ripple on press/menu; caption panel.
- Pointer IPC write is now the throwing API (a dead helper previously could raise an ObjC exception).
- "Show pointer during tasks" toggle added in Settings › Pointer.
- NOT yet verified: pointer visible in the installed app during a real objective (screen recording pending).

## Planner speed (Codex CLI, real)
| Invocation | Latency |
|---|---|
| default user config (plugins, MCP servers, hooks, effort high) | ~12.5 s |
| `--ignore-user-config --ephemeral -m <user model> effort=low` | 5.6–6.5 s |
Planner/router calls (effort low/medium) now use the fast path; agent work keeps the full user config.

## Real-app acceptance (ThozhaAcceptance, same ObjectiveEngine + AXEnvironment, Codex CLI)
| Objective | Status | Independent probe | ms | planner calls |
|---|---|---|---|---|
| TextEdit: type a sentence | verified | AppleScript text contains it | 10 831 | 1 |
| TextEdit: make the typed text bold (follow-up) | verified | AppleScript font bold | 14 983 | 1 |
| Finder: open Desktop/ThozhaAcceptance | verified | AppleScript target path | 23 296 | 1 |
| Calculator: "do that again" 24 × 17 | verified | AX display 408 | 13 679 | 1 |
| Calculator: clear, 125 ÷ 5 | verified | AX display 25 | 37 093 | 2 |
| Calculator: 24 × 17 | verified | AX display 408 | 12 763 | 1 |
| Calculator: clear, 19 + 23 | verified | AX display 42 | 18 430 | 1 |
Median ≈ 15 s (Personal reference median 14.0 s). One earlier run of "do that again" was correctly
reported *unverified* because 408 was already displayed (stale-proof guard working, not a false pass).

## False-verification audit
- Typed text: now `value:` facts match editable-content, never secure fields.
- `done` now re-observes before checking proof (previously checked the pre-batch observation).
- All proofs go through `newlyHas(since: objective-start observation)`.
- Target rebinding: exact label → unique role → unique prefix; ambiguous → no action.

## Not done this round
Save-document, browser objectives in-app, Show/Guide/Explain modes in installed app, voice-on CPU of new
build, Gemini Live with the user's voice, extended stability soak.
