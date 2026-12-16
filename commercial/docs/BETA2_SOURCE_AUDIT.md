# Beta 2 source audit — 16 December 2026

## Scope and evidence

Audited the `beta2/universal-intelligence` source at `98bcdbd` and the current follow-up changes across the macOS host, shared Rust core, browser companion and Windows source. The managed Mac was used only for source builds and isolated tests. No app, browser, microphone or desktop UI was launched. Android is deferred.

The previous Beta 2 DMG was inspected directly. Its arm64 main executable had a load command for a Rust `libthozha_core.dylib` in the developer checkout. The crash report confirms dyld rejected the dylib because its signing Team ID differed from the app. Beta 1's main executable has no such dependency.

After the user opened the prior fixed DMG, a read-only process/path check found Thozha Preview running from `/Volumes/Thozha Preview 98bcdbd-dirty/Thozha Preview.app`, bundle version `98bcdbd-dirty`. The mounted bundle audit has zero failures, and strict signature verification passes. This is startup evidence for that exact user-opened candidate; it was not installed and no task was run. `spctl --assess` still rejects the local signature. Later source-audit changes require a fresh build and are not covered by that launch observation.

## Findings fixed in this audit

| Finding | Evidence and impact | Change |
|---|---|---|
| Rust core linked dynamically from the build tree | The prior DMG requested `.../release/deps/libthozha_core.dylib`; dyld terminated before app startup on a Team ID mismatch. | macOS build removes only its target dylib before Swift linking, retains `cdylib` for Windows, remaps source paths, pins native Rust compilation to macOS 14, and bundle audit rejects the Rust dylib load command. |
| Offline Ollama host check accepted names containing `localhost` | Rust used substring checks, so `localhost.evil.example` could pass the local-runtime check and receive Offline prompts/screenshots. | Rust now parses the URL and accepts only exact `localhost` or an IP whose parsed address is loopback. Regression test covers IPv4, IPv6, deceptive hostname and remote IP. |
| Configured MCP servers were labeled on-device | A configured server can make network requests; the core therefore could route MCP work in Offline mode. | MCP is classified as a cloud destination. Offline routing denies it; Offline startup skips tool discovery and mode changes cancel universal tasks and stop MCP clients. |
| Consequential-action approval could not resume a planned action | The Rust gate kept the action at Plan origin after an explicit approval, causing the same approval to be requested again. | A restored one-shot approval uses User origin for that dispatch, then is consumed. Rust regression test covers wait → approval → dispatch. |
| Unknown core commands silently became accessibility/click actions | The macOS host defaulted unknown engine values to Accessibility and unknown intent values to locate-and-activate. | Strict Rust-command mappings return `nil` for unknown values; the host blocks malformed commands. Swift tests cover known and unknown values. |
| Pause could be lost while a provider call temporarily removed the session from the Rust map | `enginePause` updated task storage while the session was absent; the loop checked only the in-memory pause flag. | Each state-machine boundary reconciles pause/resume state from the durable task record. Rust regression test covers the control race. |
| Duplicate task scheduling and stale cancellation IDs | Concurrent resume calls could create duplicate workers for the same task; the cancelled-ID set was never reaped. | Supervisor schedule is atomic per task ID, cancellation only records live/waiting tasks, and terminal cleanup removes the cancellation marker. Swift regression test covers duplicate resume. |
| Beta 2 task sessions could retain credentials after host early returns | Rust sessions hold provider keys in memory but exclude them from checkpoints; early returns such as `ask` previously did not discard the in-memory session. | macOS CoreLoopDriver now discards the shared-core session on every exit. Rust test confirms strategy hints checkpoint while provider credentials do not. |
| Strategy-memory UI was disconnected from the active Rust loop | The captured `strategiesSnapshot` was unused; active Beta 2 tasks neither consumed its hints nor wrote outcome entries to the UI store. | Reviewed hints are passed to the Rust task as fenced untrusted context; verified completions and failures update the persistent strategy store. |
| Run-command work could route to Codex | Codex's macOS delegate starts a coding task rather than executing arbitrary commands. A generic run-command intent could select the wrong executor. | Codex is now code-change-only; Rust dispatch constrains shell/MCP/code intents to compatible engines. Regression tests cover route and dispatch behavior. |
| Shell runner lacked an OS-enforced sandbox | The classifier restricts command syntax but does not constrain a child process's file/network access; output collection also retains the full stream before truncating it. | Shell routing now defaults unavailable on both desktop hosts until an OS-enforced sandbox exists. The runner remains unapproved and its output-memory behavior is a blocker before re-enabling it. |
| Windows task maps were accessed across UI and worker threads | `Services.Running` and `pending` were ordinary dictionaries mutated from submit, cancel and task-completion paths. Callback exceptions could skip cleanup. | Both maps use `ConcurrentDictionary`; task completion cleanup runs in `finally`, and completed cancellation sources are disposed. Windows compilation/runtime verification is still pending. |
| Windows typing could bypass the secure-field check | The direct UI Automation setter rejected passwords, but the fallback keyboard path typed after `SetText` returned false without checking the field. | Windows typing now requires an explicit inspectable target, refuses secure controls, focuses the verified control and verifies the resulting focused element is not password-protected before keyboard input. Windows compilation/runtime verification is still pending. |

## Remaining source-level limitations

- The macOS MCP reader uses blocking `FileHandle.availableData`; its wall-clock check cannot interrupt a read that receives no bytes. A hung configured server can stall a worker, and the comment that servers stop when idle does not match the current lifecycle. Keep MCP tasks marked **runtime pending**; timeout and child-process teardown need a dedicated fix and fixture test.
- The Rust planner can return `ask`, but macOS maps that command to a blocked task rather than presenting an interactive clarification. This is incomplete behavior, not task success.
- Shell execution remains unavailable until a real OS sandbox and bounded-output/child cleanup path are implemented and tested.
- Windows WPF source has not been compiled on this machine. The installed Rust target is present, but cross-compilation failed in the `ring` C build because this Mac lacks Windows/MSVC headers (`assert.h`). No toolchain was installed. `.NET` was not available for a WPF build. Windows UI, process, permission and installer acceptance remain pending on the personal Windows laptop.
- This local build is signed with `Thozha 3.0 Local Code Signing`, has no Team ID and is not notarized. `spctl --assess` rejects it. Gatekeeper acceptance, installation, visual/voice/browser interaction and the remaining live desktop checks remain **pending**. Do not bypass Gatekeeper or MDM.

## Headless regression evidence

Latest run after the audit changes: Swift **531/531**, Rust **24/24**, browser extension Node **38/38** plus fixture Python **4/4**, native-messaging Python **13/13** against the locally built host, and release-tool Python **12/12**. Manifest validation passes. The native-host protocol tests now use a unique temporary data root so they cannot connect to an open Preview instance.

During the initial protocol-test run, before that isolation fix, the host's `status` request reached the already-running Preview's local bridge. Its observe request returned `not_paired`; the action fixture without document identity was rejected as invalid. No page content or browser action was returned. No further protocol tests ran against the shared app path after this was found; the corrected suite passed in the isolated temp roots above.

The Windows cross-build attempt failed at the missing MSVC C headers and is not a Windows test.

The detailed personal-Mac procedure is in [BETA2_MANUAL_ACCEPTANCE.md](BETA2_MANUAL_ACCEPTANCE.md). Aside from the one observed startup from the mounted prior candidate, every live interaction row there remains pending.
