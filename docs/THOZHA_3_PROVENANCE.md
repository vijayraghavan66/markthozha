# Thozha 3.0 provenance and license ledger

This ledger tracks code and behavior adopted into the personal, non-commercial
Thozha 3.0 branch. A listed repository is a reviewed source, not automatically
an adopted dependency. Record every actual reuse before copying or vendoring it.

## Project boundary

- Purpose: personal assistant for the user's own devices.
- Commercial use: excluded for Mark-derived material under its current
  upstream license. Keep this branch out of Thozha Revenue Mode.
- Existing Thozha checkout: preserve it; do not edit it from this branch.
- Development branch: `thozha-3.0`. Its canonical destination is the new
  `vijayraghavan66/markthozha` repository. An initial checkpoint was also
  pushed to the existing Thozha repository as an isolated branch. Neither
  branch is merged into `main` or Revenue Mode.

## Reviewed sources

| Component | Source and baseline | License / status | Adopted code |
|---|---|---|---|
| Mark LVIII | `https://github.com/FatihMakes/Mark-LVIII`, upstream `main` at `87ae1c6c50acbbee19020fe646b0f04512a70635` on 2026-12-06 | CC BY-NC 4.0; copyright FatihMakes, 2026. Preserve its LICENSE and attribution. No commercial use. | Mark is the application base. The branch carries local Mac, Codex CLI, YouTube, research-report and UI fixes from the user's verified Mark working tree; these remain distinct from upstream changes in the change record. |
| Thozha monorepo | `https://github.com/vijayraghavan66/Thozha`; `main` at `12282858c9fb5930dffccff855cec16dad1e49e6` on 2026-12-06 | Root repository has no top-level LICENSE. `openjarvis/` declares Apache-2.0; Android and Jarvis Link ownership/licensing still needs verification before redistribution. | No source copied yet. Candidate supervisor, worker, native desktop and Android code are under review. |
| Thozha Windows checkpoint | `codex/windows-revenue-integration` at `317afdefaf084b3828cd62c9073754b43d0ff458`, inspected from the remote | `openjarvis/` is Apache-2.0. The branch vendors OpenComputer at MIT commit `1008f179b54fd6d7ba13937d91f401624ebf9079`; the repo's ownership document and local overlay modifications require source-level review before reuse. | Contains an actual macOS ghost-cursor/activity overlay integrated with Supervisor-controlled native actions; one earlier disposable-fixture action is documented, while broad platform acceptance remains outstanding. |
| Atticus macOS | `https://github.com/SaarthurR/atticus-mac` | MIT; preserve notices for any adopted code and inspect nested dependencies. Useful platform patterns only. | None yet. |
| Atticus Windows | `https://github.com/FindlayHi/atticus-windows` | Fork of Atticus macOS; README identifies MIT. Audit source and notices before reuse. | None yet. |
| PyObjC screen bridge | `pyobjc-framework-Quartz` and `pyobjc-framework-ApplicationServices` 13.1 | MIT; Darwin-only requirements. `ApplicationServices` is needed for the existing screenview Accessibility bridge; CoreText 13.1 is installed transitively. | Declared as macOS-only dependencies. |

## Dependency and asset rule

Before adding or vendoring a component, record its source URL, exact commit or
version, license, notices to retain, modifications, runtime role, and whether
it is used only by this personal branch. Review transitive dependencies and
model assets separately. Do not copy credentials, signing material, or private
CLI authentication files.

## Change record

| Date | Change | Provenance |
|---|---|---|
| 2026-12-06 | Created `thozha-3.0` from verified Mark upstream commit; carried forward the user's local working fixes and introduced a calmer optional appearance while preserving the original HUD toggle. | Mark LVIII upstream plus local changes in the user's Mark checkout. |
| 2026-12-06 | Pushed the isolated baseline checkpoint to `vijayraghavan66/Thozha:thozha-3.0`; no pull request or merge was created. | User-authorized HTTPS Git push. |
| 2026-12-06 | Selected the empty `vijayraghavan66/markthozha` repository as the new canonical destination. | User supplied the repository URL. |
| 2026-12-06 | Published the sanitized checkpoint `5bb1d89` to `vijayraghavan66/markthozha:thozha-3.0`; GitHub now uses this branch as the repository default. The pre-push scan found no credentials, private-key material, secret config files, or local home paths. | User-authorized HTTPS Git push. |
| 2026-12-06 | Added and locally verified a no-inference Codex CLI sign-in probe; it discards raw CLI output. | Existing signed-in Codex CLI; no model inference was made by the probe. |
| 2026-12-06 | Added a workspace-only Codex project builder and removed host dependency installation/project execution from the Gemini file-generation path. A real CLI smoke created one Python file in an ignored disposable workspace; syntax parsing passed and the generated program was not run. | Local Codex CLI, configured model preference, and restricted workspace permission profile. |
| 2026-12-06 | Added `screenact` pointer-event hooks and a passive, click-through Qt ghost cursor; mocked pointer/mapping checks pass. Installed the missing PyObjC Accessibility bridge in the existing local Mark venv. | No OpenComputer source copied yet; the Thozha checkpoint's MIT overlay remains under review. |
| 2026-12-06 | Added provider auth probe and Codex workspace runner checks; 7 unit/safety tests, mapping tests, py_compile and Info.plist validation pass. | Local-only verification; native pointer click and Windows physical acceptance remain pending. |
| 2026-12-06 | Added a loopback-only static preview server and lifecycle controls. A Codex-generated one-file portfolio rendered in the in-app browser; its Projects anchor navigated correctly. The preview server was stopped after acceptance. | Static files only; CSP blocks external fetches/forms/frames and the server binds to 127.0.0.1. |
| 2026-12-06 | Hardened the one-shot Codex fallback and sign-in probe to pass only the existing Codex authentication home and minimal OS process environment, not Mark's unrelated API credentials. Mocked redaction checks passed; the real sign-in probe and a minimal genuine fallback inference also succeeded. | Uses the user's existing authenticated Codex CLI; the live inference returned the requested one-word response with no tool calls. |
| 2026-12-06 | Fixed explicit Codex fallback routing so it is not discarded when no Gemini key is configured. Verified the core router with a genuine Codex text response and verified a harmless structured function call is returned by the provider without dispatch. | The Gemini key getter and provider settings were temporarily stubbed for the router smoke; no saved settings were changed. |
| 2026-12-06 | Made Codex CLI the default one-shot sidecar and coding provider on clean Thozha 3.0 configuration, while keeping Gemini Live as the primary voice engine. Explicit saved blanks/choices are preserved. | No Ollama is selected by default. Provider-default and no-Gemini routing are unit-tested. |
| 2026-12-06 | Added a disposable recovery check for Mark's existing durable task engine: checkpoint survives restart, interrupted work is requeued, and a completed job writes a report. | Temporary directories and a stubbed response; no model call or personal task data. |
| 2026-12-06 | Added a Gemini Live `GoAway` watcher that reconnects ahead of server connection closure and waits for an active response turn when time permits; updated turn-state tracking so newly spoken input is not interrupted by an idle completion flag. Duration parsing and the watcher’s turn-wait/reconnect behavior pass unit checks. | Based on Google's [Live API session management guide](https://ai.google.dev/gemini-api/docs/live-session). Live server rotation remains to be verified after restarting Thozha 3.0. |
| 2026-12-06 | Fixed the live voice reply watchdog to arm on recognized microphone transcripts and to clear only on assistant output/tool calls. Added a transcript-only receive-loop regression check. | Tests use a fake Live response; the running original Mark process was not modified or restarted. |
| 2026-12-06 | Audited the current Android companion contract and documented its Mark task-engine adapter boundary, pairing security requirements, and physical acceptance sequence. The existing Thozha `openapi/thozha-v1.yaml` was read without modifying its source checkout. | No Android or Jarvis Link source copied. Those sibling folders have no component-level license; the Apache-2.0 license applies only within `openjarvis/`. |
| 2026-12-06 | Implemented the companion-to-Mark task-engine adapter with per-device ownership, bounded requests, two non-desktop profiles, durable idempotency and a storage-path-free response projection. Five isolated tests pass, including concurrent retries and recovery after reconstructing the engine. | Original adapter code against Mark's existing `TaskEngine`; no OpenJarvis, Android, or Jarvis Link source copied. No HTTP listener or pairing credential is created by this module. |
| 2026-12-06 | Implemented an independent P-256 pairing authority matching the existing Android v1 signed-invitation exchange: OS-protected host signing key, one-use short-lived invitations, phone proof, explicit approval transition, signed claim, encrypted token replay, and revocation. Five isolated tests pass. | New code using Mark's `core.secretstore` interface and the declared `cryptography` dependency. No Android or Jarvis Link source copied; tests use temporary directories and a fake secret store. |
| 2026-12-06 | Reviewed `Pendia/Clicky-HeyClicky` as the requested HeyClicky candidate. Its public MIT-licensed predecessor uses per-screen transparent click-through overlays and model-produced point tags; the current official HeyClicky app is described as private and has no public API/SDK. | No code copied: this visual guidance path does not dispatch native input, while Mark's existing `screenact` observer already shows dispatched actions through the passive ghost cursor. Sources: [upstream README](https://github.com/Pendia/Clicky-HeyClicky) and [MIT license](https://github.com/Pendia/Clicky-HeyClicky/blob/main/LICENSE). |
| 2026-12-06 | Added the signed-in Codex CLI screenshot planner as the default `computer_use` action, with a bounded strict-JSON loop and `screenact` execution; kept Responses API Computer Use as explicit `openai_computer_use`. Verified a synthetic screenshot with a real CLI run and a full two-frame planner loop with a mocked dispatcher. | Codex CLI auth only; no `OPENAI_API_KEY`, real desktop screenshot, or native action used. Screenshots are transmitted to the Codex service. OpenAI API path follows the official [Computer use guide](https://developers.openai.com/api/docs/guides/tools-computer-use). |
| 2026-12-06 | Connected ghost-cursor coordinate-mapping failures to the visible activity log. | UI tests verify the signal wiring and user-facing status text; native multi-display acceptance remains outstanding. |
| 2026-12-06 | Added a default-off, IPv4-loopback companion HTTP transport and composition root. Pairing/status/task/cancel routes use device-scoped authentication, bounded bodies, a 5-second connection timeout, 32-hex external task IDs, and Android-compatible progress fields. | Original code against Mark's task adapter and pairing authority. Tests use ephemeral loopback ports and temporary secret stores; no normal startup listener, Wi-Fi gateway, or external source code. |
| 2026-12-06 | Fixed the voice reply watchdog so recognized microphone transcripts arm a deadline and only assistant output/tool calls clear it. | Live process is the separate original Mark checkout and was not restarted or modified by this branch; voice stall recovery awaits app restart acceptance. |
| 2026-12-06 | Added a no-API-key `computer_use` action using the authenticated Codex CLI `--image` path and Mark's existing `screenact` dispatcher; kept the Responses API implementation as an explicit separate action. | A real Codex CLI inference read only a synthetic screenshot and returned structured coordinates; a later synthetic screenshot loop planned a click with a mocked executor. No API key or native input was used. See `docs/THOZHA_3_COMPUTER_USE.md`. |
| 2026-12-06 | Added a Setup panel for explicitly enabling USB loopback pairing, displaying the signed QR, approving/rejecting phones, listing/revoking devices, and separately granting/revoking Codex Development scope. Also made overlay mapping failures visible in the activity log. | UI tests use a synthetic runtime/QR; no phone was paired and no native pointer action was sent. |
| 2026-12-06 | Added a durable companion Codex development queue and wired it through the paired HTTP route. Requests require the owner-granted development scope, target only a new empty JarvisProjects folder, use the signed-in Codex CLI workspace sandbox, and never execute generated code or install dependencies. Revoking scope cancels queued/running jobs. | Codex runner tests are mocked; no remote development request or generated project was run. |
