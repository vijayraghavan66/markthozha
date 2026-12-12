# Thozha 3.0 baseline and integration plan

## Verified Mark baseline

- Upstream: `FatihMakes/Mark-LVIII`.
- The clean upstream baseline was checked out at the exact commit below in a
  separate detached worktree; the user's original Mark LVIII worktree was left
  untouched.
- Clean upstream commit: `87ae1c6c50acbbee19020fe646b0f04512a70635`; it still
  matches `FatihMakes/Mark-LVIII` `main`, verified with `git ls-remote` on
  2026-12-10 (and previously on 2026-12-07).
- License: CC BY-NC 4.0. This branch is personal and non-commercial.
- On 2026-12-10, `python -m providers._tests` passed **99/99** in both the clean
  upstream worktree and the user's modified Mark worktree. These are local,
  mocked provider/voice-pipeline checks and need no API key. They do not rerun
  README's reported live Gemini 89-request tool-selection evaluation; that
  claim remains upstream-reported evidence rather than a new live result.
- The user's original Mark worktree contains uncommitted local changes, so it is
  not interchangeable with the clean upstream baseline. Its changes remain
  uncommitted and were not copied back into Mark or pushed from that checkout.
- Core path: `main.py` owns the asyncio Gemini Live session; `core/action_loader.py`
  registers native actions; `core/plugin_loader.py` manages plugins;
  `core/tasks/` owns durable background tasks and tool-calling; `providers/registry.py`
  discovers provider adapters; `memory/` holds user-controlled memory.
- Current local additions carried from the working installation include the
  Codex CLI one-shot text/tool fallback, Mac microphone launcher metadata and
  secure config writes, YouTube routing and long-URL crash fixes, research
  fallback reporting, and the calm appearance option. These are local changes,
  not upstream Mark behavior.
- The Codex CLI fallback is non-streaming and text-only. For a keyless first
  run, the branch now uses a local Whisper + system-voice audio pipeline with
  signed-in Codex CLI for language turns; a saved Gemini key keeps Gemini Live
  as the default. No Ollama provider is selected.
- The Codex CLI provider now has a non-inference sign-in probe; it discards raw
  CLI output so account details are not sent to the provider panel or logs.
- On 2026-12-11, the real sign-in probe succeeded and one bounded provider
  request returned `READY` with no tool calls. The probe made no inference; the
  single response was a harmless integration check and exposed no credentials.
- The `computer_control` tool now has an optional `computer_use` path driven by
  screenshot input to the signed-in Codex CLI, with Mark's `screenact` as the
  only input dispatcher. A separate `openai_computer_use` Responses API path
  exists for users who configure an OpenAI API key. Details and limits are in
  `docs/THOZHA_3_COMPUTER_USE.md`.
- The one-shot Codex fallback now receives only its CLI authentication home,
  executable path, and OS-required temporary/process variables. Gemini, hosted
  provider, proxy, and cloud credential environment variables are not passed
  through from Mark.
- Explicit Codex provider selection now remains eligible when no Gemini key is
  present. The core fallback router returned a genuine text reply with the
  Gemini key path temporarily stubbed empty, and direct provider inference
  returned a valid Mark function-call object without executing it.
- On a clean Thozha 3.0 config, Codex CLI is the one-shot sidecar and coding
  provider. With a Gemini key Gemini Live remains foreground; on explicit
  keyless setup, Codex CLI + local Whisper + system TTS provide a slower voice
  fallback. Saved provider choices override defaults. Ollama is not selected.
- `computer_control` now exposes `computer_use` through the signed-in Codex CLI,
  with screenshot input and strict JSON actions routed through Mark's existing
  `screenact` dispatcher. A real Codex CLI synthetic-image loop planned one
  click; its executor was mocked, so no native action was sent. The optional
  Responses API backend is separately named and requires an OpenAI API key.
- New-project builds can use the authenticated Codex CLI directly in a fresh
  project folder. Its command profile denies reads outside minimal runtime
  files, denies workspace escapes, and disables network. It does not install
  dependencies or execute the finished project. Other provider builds now
  create files and run Python/JSON syntax checks only; they do not install or
  execute model-generated code on the host.
- Pointer actions from Mark's `computer_control` flow through `core/screenact`
  and emit a passive cursor overlay event only after a real movement or input
  dispatch. A four-pixel native cursor move was delivered and restored in the
  branch interpreter; the screenshot-driven click was not physically accepted.
- The branch source app was launched on this Mac without a Gemini key. A real
  Codex CLI answer was voiced by macOS TTS and Calculator was opened and
  inspected. Spoken-user microphone acceptance is still pending.
  One real Codex CLI build smoke created a single Python file inside a temporary
  workspace and static syntax parsing passed; generated code was not executed.

## Existing Thozha status

The existing Thozha repository remains untouched. Its inspected `main` is
`12282858c9fb5930d0ffccff855cec16dad1e49e6`. On 2026-12-07, current refs for
`codex/production-integration`, `codex/revenue-mode`, `codex/windows-revenue-integration`,
the newer `codex/web-*` branches, and `sahaa/autonomous-workspace` were
enumerated and reviewed from a separate temporary checkout. No Thozha source
was copied because root ownership/license boundaries remain unclear; the
Android and Thozha Link components also still need physical acceptance.

The personal Thozha 3.0 implementation remains in its separate `thozha-3.0`
branch and `vijayraghavan66/markthozha` repository. It descends directly from
the Mark baseline above; its latest implementation checkpoint is `220680a`,
with subsequent documentation-only audit commits on the same branch. Its merge
base with Mark `main` is `87ae1c6`. The combined automated run passed 469 tests
with one platform-specific skip; a focused provider/delegation/recovery/handoff
run passed 50 tests. These results do not establish live voice or native desktop
acceptance: CUA lists the current app as running but times out when binding its
window. The original Thozha monorepo was not modified by this checkpoint.

## Architecture rule

Keep Mark's conversational/audio loop and action dispatcher as the foreground
runtime. Add only bounded background execution behind existing interfaces:

1. Gemini Live handles low-latency voice and conversational turns.
2. A provider adapter may handle one-shot text or coding tasks; it does not
   impersonate a streaming audio model.
3. Long-running tasks use a durable supervisor with bounded workers,
   cancellation, checkpointing and truthful status.
4. Native computer interaction has a single platform adapter and one owner for
   input dispatch. Any visible cursor overlay must be attached to real actions.
5. External source text, screens and repository content remain untrusted input.
6. User credentials and signing identities stay in their original secure stores.

## Codex integration choice

OpenAI's [Codex non-interactive guidance](https://learn.chatgpt.com/docs/non-interactive-mode)
positions `codex exec` for bounded script/CI workflows with explicit sandbox
and approval settings. The [Codex SDK guidance](https://learn.chatgpt.com/docs/codex-sdk)
recommends the SDK or app-server for persistent application workflows with
history and streamed events. Thozha 3.0 currently uses `codex exec` only for a
bounded new-project build in a custom workspace-only profile. A persistent
app-server/SDK integration remains a later milestone.

## Incremental sequence

### Phase 1 — Baseline and safety

- Record actual Mark capabilities and regression behavior.
- Review actions, plugins, task tools and permission boundaries.
- Confirm non-commercial scope and component provenance.
- Keep the current Thozha repository and Revenue Mode separate.

### Phase 2 — Reliable providers and development tasks

- Keep Gemini Live as voice primary.
- Make Codex coding-task execution persistent/observable through a supported
  integration where appropriate; retain the already tested CLI fallback for
  bounded text/tool calls.
- Reuse Thozha's supervised worker/task records only after source and sandbox
  review.
- Verify artifacts and builds in a separate bounded verification step.

### Phase 3 — Native interaction

- Reuse Mark's existing actions first.
- Audit Atticus accessibility, coordinate and window-management patterns.
- Implement a single platform adapter and visible cursor overlay only when it
  can faithfully show dispatched actions and honor cancellation.
- Verify macOS, Windows and Linux capabilities separately.

### Phase 4 — Memory, remote client and recovery

- Add reviewed, editable memory and durable conversation/task history.
- Integrate the Android companion only after signed pairing and desktop gateway
  are proven end to end.
- Keep remote/cloud services optional for local voice and desktop actions.

### Phase 5 — Acceptance and packaging

- Run the explicit acceptance scenarios on supported environments.
- Separate automated results from physical Mac, Windows, microphone and Android
  verification.
- Measure voice latency, task startup, memory and idle resource use.
- Keep incremental checkpoints on the user-owned `thozha-3.0` branch. Do not
  open a pull request or merge into `main` unless separately requested.

## Current limitations to carry into implementation planning

- Mark's live voice model can hit per-project Gemini limits; Codex CLI does not
  take over the live audio stream.
- The Codex CLI adapter is one-shot, non-streaming, and text-only. A separate
  screenshot planner uses `codex exec --image` for native computer use; its
  native click loop still needs acceptance after the Mac is unlocked.
- The Codex workspace builder was verified to create one Python source file in
  a disposable workspace and the source passed a syntax parse. Dependency
  installation, executing generated programs, persistent previews, and the
  Windows sandbox path remain unimplemented.
- For static websites, a loopback-only preview server is implemented with a
  restrictive CSP, no directory listings, no hidden files/symlinks, and
  read-only HTTP methods. A real generated single-file portfolio was rendered
  in the in-app browser; its Projects navigation anchor was clicked and verified.
- Mark's existing background-task engine is attached by the desktop startup
  path. A disposable recovery check confirmed that an interrupted running task
  reloads its saved turns, returns to the queue, completes, and writes a report.
  This test used a stub response and did not contact a model provider.
- The Gemini Live receive loop now watches for `GoAway`, waits for an active
  turn to complete when the server's time budget allows, then reconnects with
  the latest resumable handle. Timing parsing and the watcher turn-wait behavior
  are unit-tested; live server
  rotation acceptance still needs to occur in the restarted Thozha 3.0 app.
- Thozha Android pairing is not proven end to end with the desktop gateway.
  Route mapping, security boundaries, and acceptance gates are documented in
  `docs/THOZHA_3_ANDROID_COMPANION.md`; pairing authority, durable task adapter,
  default-off loopback transport, owner QR/approval UI, and scoped Codex
  development jobs are implemented. Wi-Fi TLS and physical-device acceptance
  remain open.
- The Live API watchdog now arms on recognized mic transcripts and clears only
  on assistant output or tool calls. An inbound transcript/keepalive no longer
  cancels the timeout while Mark is waiting for its answer; focused classification
  checks pass, but the live Gemini voice retry still needs app-restart acceptance.
- Current Atticus repositories are MIT and were reviewed for product and
  license patterns; no source was copied. The ghost cursor remains Mark-native.
- Native OS permissions are required; never bypass TCC, Accessibility, Screen
  Recording, UAC, MDM or application security prompts.
