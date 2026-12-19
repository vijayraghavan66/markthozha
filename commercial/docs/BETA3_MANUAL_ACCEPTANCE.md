# Beta 3 Manual Acceptance Protocol

For the next authorized real-world session. This protocol complements the isolated production-component baseline in `BETA3_PERFORMANCE_BENCHMARK.md`.

## Preconditions

- Use a personally owned or explicitly Thozha-authorized unmanaged Mac and a disposable browser profile.
- Record Preview build, device/OS, browser version, language, visual-awareness setting and provider model.
- Do not use employer/client profiles. Do not purchase, submit real forms or enter credentials.
- Use an existing provider allowance only if the planned request is confirmed to have no added charge. Otherwise skip provider-dependent actions.
- Start the local collector before opening the voice session:

```sh
python3 commercial/tools/collect_voice_telemetry.py --output "$HOME/Library/Logs/Thozha/beta3-acceptance.jsonl"
```

Stop it with Ctrl-C after the session. Do not share raw logs outside the authorized test environment.

## Protocol

1. **Voice responsiveness:** Run 20 commands each in English, Tamil, Tanglish and Hindi. Include short local commands, mixed-language phrases, pauses mid-command, ambiguous wording, compound instructions and self-corrections. Record recognition, action, first visible result and response audio. Count false reflex execution separately from transcript errors. The current client has no VAD-end timestamp; report first-transcript-to-dispatch separately and leave speech-onset/EOS latency unreported.
2. **Browser intelligence:** Run 20 cases each for navigation/search, ordinal references, product/color/variant matching, playback, dynamic forms and custom controls. Use disposable pages and do not submit. Independently check URL, selected item, field value or media state; record wrong targets, clarification outcomes, duplicate actions and extra tabs.
3. **Task completion:** Run 10 disposable multi-step tasks with explicit independent postconditions. Count success only when the destination state is verified. Record false-success claims, partial completion and recovery attempts.
4. **Recovery and interruption:** Inject one recoverable page/observation failure in 5 tasks. Interrupt once during planning and once while a browser action is active. Verify whether the page action actually stopped or completed after the UI reported cancellation; “caller cancelled” alone is not worker-cancellation evidence.
5. **UI smoothness and resources:** Keep the browser visible for 10 minutes while alternating voice commands, scrolling, typing and tab changes. Note visible hitches, input delay and missed frames; sample CPU/RSS at idle and during the same workload. Repeat with visual awareness off/on if it is enabled.
6. **Report:** For each stage and scenario list N, p50, p95, p99, maximum and failure count/rate. Preserve failures with a privacy-safe scenario label. Separate local reflex, model-planned, browser execution, verification and audio response. Mark unavailable VAD/EOS, provider accounting or worker acknowledgements NOT TESTED.

## Acceptance gates

- No incomplete or corrected command executes from an obsolete prediction.
- No duplicate consequential action, wrong product/variant selection, unverified success claim or unnecessary tab.
- Cancellation records the final page outcome and distinguishes action stopped from action possibly completed.
- Ambiguous targets result in a clarification or explicit no-match.
- Any result dependent on a paid/unavailable provider, microphone permission or unauthorized environment stays NOT TESTED.
