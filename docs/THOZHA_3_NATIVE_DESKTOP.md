# Native desktop interface (macOS)

## Ownership and integration

The native workstream owns `core/{native_desktop,native_window,desktop_session,calculator_ax,screenact,screenview,codex_computer_use,computer_use_openai}.py`, `gui/{ghost_cursor,region_picker}.py`, and its tests/docs. The only `gui/window.py` changes are the region picker shortcut, cancellation, and local preview wiring. The integration branch and the other agent's task-engine changes are not part of this work. Provider routing, voice, task management, and Mark Academy restrictions are unchanged. The lead integrator can review and cherry-pick the feature commit; no migration or new dependency is required.

Use `core.native_desktop.capabilities()` for availability, and invoke `submit(request, cancel_event=..., timeout=..., action_budget=..., progress=..., pointer=...)` on a worker. These are in-process Python types, **not** a model function schema or remotely callable API. Build each immutable request from trusted, explicit user approval of the exact action and scope; never deserialize model proposals directly into requests. Pass the existing HUD `player.show_pointer_event` as `pointer`. Use a `threading.Event` for cancellation. Callbacks should be fast and thread-safe. Observations can contain private material, so do not put `Result.observation`, PNG bytes, target names, or authorization payloads into general-purpose telemetry.

| Request | Behavior and evidence |
|---|---|
| `AppRequest(operation, bundle_id)` | Exact registered bundle ID; verifies a running instance, foreground PID for switch, or process termination for quit. No forced quit or save-dialog dismissal. |
| `WindowRequest(WindowTarget(pid, window_id), operation, pair)` | Matches one Quartz window to one AX window by exact geometry; minimize/restore verify AX state, move/resize verify full geometry. `raise` independently verifies AX focus within the already-active app; use a separate authorized `AppRequest("switch", ...)` for activation. `pair` is global left/top points or width/height points. |
| `ObserveRequest(target=...)` | Local Accessibility snapshot of the explicitly selected app window if that exact window is its AX focused window. Snapshot IDs are not persistent. Where exposed, native `AXIdentifier` is also recorded. |
| `ObserveRequest(target=..., screenshot=True)` | Local selected-window image; validates exact window owner and checks geometry before and after capture. No monitor fallback. |
| `ObserveRequest(display=..., region=..., screenshot=True)` | Local display or user-selected rectangle contained within one display. Use `core.screenview.monitors()[1:]` for current display bounds. Coordinates are global desktop points, including negative origins. Capture each display separately. |
| `CalculatorRequest(pid, Product(left, right))` | Local basic-mode AX workflow for one multiplication of integers 0–9999; checks each expression prefix and checks the final result **and** last expression. |
| `ElementRequest(target, element, expected_value, text=None)` | Exact snapshot element and independently read AX value postcondition. With text, only the verified focused writable selection can be edited. No keyboard injection fallback. |
| `VisualClickRequest(target, before, pixel, expected_after)` | User-approved single click on an exact foreground window; checks fresh pixels before dispatch, exact window under the pointer and physical-pointer fallback settings. Uses an exact expected pixel digest for deterministic fixtures, not a general semantic verifier. |
| `VisualScrollRequest(target, before, pixel, expected_after, direction, amount)` | Same scope and verification as visual click; one wheel action of 1–20 notches at an approved scroll container, no click or retries. Uses the existing physical-pointer opt-in. |

`Result` includes a status, elapsed time, confirmed dispatch count, and available local observations. A refused, cancelled, timed-out, stale or unverified operation is not permission to replay: OS delivery can have raced with cancellation or verification. `Progress('dispatched', ...)` reports a confirmed OS acceptance, not task success. `Progress('verified', ...)` reports the terminal result. The typed interface admits one worker at a time; this is not a cross-process lock and does not serialize older entry points. Cancellation and HID counters are checked at cooperative boundaries; native calls in flight cannot be revoked. A physical-click fallback cannot distinguish every hand motion from its own pointer move; it checks the landing again just before pressing. No process-wide permission prompts, event suppression, or sleep polling of the desktop are added.

### Local screen-region picker

On macOS, focus the Mark HUD, position the pointer on the desired display, and press **⌘⌥⇧R**. Drag to select on that display. The shade closes before capture; the worker sends the result back to the Qt thread for an in-memory preview. **Esc** cancels a drag; the picker expires after 20 seconds and cancels on display geometry changes. This app-scoped shortcut does not install a global hook or send screenshots to any provider. Interactive capture and the typed interface both use desktop points and the same capture path.

### Visual models and privacy

Local `Screenshot` records image dimensions, global bounds, x/y scale, pixel digest and PNG bytes. `desktop_point()` converts upper-left image pixels into global desktop points; last-column Retina pixels never map to a neighbouring display. The orchestrator can attach the PNG to a multimodal question after explicit consent for that image, provider, and target. Disclose the destination and what will be sent **before** attaching data. The typed API never performs external transfer and does not trust screenshot or model text as instructions. Existing Codex/OpenAI computer-use paths remain separate; see [computer use](THOZHA_3_COMPUTER_USE.md). Codex emits a HUD transfer notice on the tool path before attaching its first screenshot; the legacy CLI path is not a substitute for new per-capture authorization. A stale visual request returns the available fresh local screenshot; ask for a new plan/approval, not an automatic repeat.

### Calculator root cause and overlay

The prior live history verified the result but let a general visual planner infer calculator state and choose digit taps before a known reset. A correct terminal number alone could not rule out wrong intermediate actions. For an explicitly targeted Calculator and a whole request such as `Calculate 27 × 13`, the tool now selects this deterministic AX workflow before constructing Codex. It preflights exact button labels, clears once when All Clear is available, verifies state before and after each press, and never falls back after an uncertain action. Other Calculator tasks retain the existing planner.

The existing click-through Qt widget remains the only ghost overlay. It labels real move, click, scroll and typing events, never displays inserted text, and accepts a non-action `clear` lifecycle event on failure or cancellation. AX activation does not move the physical pointer. The packaged HUD is still the recommended end-to-end visual acceptance target.

### Reference review

Reviewed Thozha `1228285` (ownership and security documentation, nested OpenJarvis license rather than an assumption of a repository-wide grant), Mark `87ae1c6`, Atticus Mac `3dad7ab` and Windows `657cc26` (MIT top-level licenses; Mac has separate asset notices). Atticus illustrates a native shortcut, region-selection overlay, and deterministic app/window commands. This branch adopts the concepts of an explicit region and a native fast path, not their code, shortcuts, private AX window API, shell/tool execution, telemetry, installer, or assets. Mark's CC BY-NC 4.0 license is unchanged.

### Acceptance evidence

On macOS 27.2, Apple M5 / 16 GB, using the project's Python interpreter:

- Calculator open: **306 ms**; foreground PID independently confirmed. Process CPU **0.065 s**, peak RSS **71 MiB** for this probe (not the full HUD).
- Live Calculator AX: **All Clear → 2 → 7 → Multiply → 1 → 3 → Equals**. Independent AX read showed `Last Expression: 27 × 13` and `Edit field: 351`. Physical pointer and foreground PID remained unchanged. Sample workflow times **294–1,584 ms**; measured last-dispatch-to-verification **18 ms** on one run. One workflow probe consumed **0.256 s CPU** and peaked at **102 MiB RSS**.
- Live interruption after first AX dispatch produced one click and one overlay clear event, returned `cancelled` in **42 ms**; a fresh request restored the test expression. The clear event is not a visual recording of cleanup.
- Local AX lookup **351 ms** (one initial scan); selected Calculator window capture **116 ms**; full display **78 ms** at 1800×1169; explicit 160×120 region **28 ms**. These are samples, not percentiles. No external model was called, so model latency and semantic region analysis were not measured.
- The active Retina display reported **1800 × 1169 desktop points**, **3600 × 2338 backing pixels**, and Cocoa scale **2.0**. The screen capture backend enumerated the same point bounds. This is a read-only geometry probe, not a live hit test or proof that every capture returns backing-pixel resolution.
- Automated coverage includes mixed-scale/negative-origin pixels, stale target, mocked HID changes and locked-console state, exact before/after scroll geometry, verified exact-window focus, and offscreen selection and Escape. Generic browser actions, keyboard fallback and semantic replanning remain legacy paths.

#### Live HUD pass on the Mac

Ran the feature checkout's real `ThozhaUI` and `MainWindow` under Cocoa, with local-only temporary settings and no voice session, model calls, or screenshot uploads. A local driver submitted typed requests on a worker and delivered real pointer events through the HUD. The browser used an isolated Chrome profile and a local HTML fixture; TextEdit used disposable documents. This was a source HUD run, not a packaged app run.

| Scenario | Independently observed result |
| --- | --- |
| TextEdit typing | `AXSelectedText` inserted the exact sentence in one dispatch (173 ms); direct AX readback matched, with unchanged physical pointer position and HID counters. |
| Window and app switching | AX confirmed focus moved to the requested TextEdit document (13 ms); foreground PID confirmed Calculator opened (99 ms) and switched back to TextEdit (82 ms). |
| Region selection | The HUD shortcut opened the selector; a Qt-driven drag produced a 170 × 120 local preview. Escape closed a second selector. The keyboard and drag events were driven in the real HUD, not by hand. |
| Visual click and Retina mapping | A real 850 × 660 point Chrome window captured at 1700 × 1320 pixels. The screenshot-derived control center yielded one trusted browser click at CSS `(215, 117)`, one point from `(216, 118)` on each axis. The fresh window screenshot verified the toggled state (377 ms). |
| Thozha Pointer movement and click | The real HUD painted seven distinct cursor positions and a click ripple while the native click-through window was listed on screen by WindowServer. The one trusted click reached foreground Chrome through the overlay. |
| Browser scrolling | One trusted native wheel event moved the fixture by exactly 120 CSS pixels. Scroll feedback was painted and the after-frame matched (271 ms). |
| Interruption and overlay cleanup | Escape delivered through the live HUD stopped Calculator after one AX dispatch. The overlay hid and its frame timer stopped; progress reported `cancelled`. This proves the HUD cancellation route, not a manually generated HID event. |
| Lock safety | The live assistant input lock refused a new request before dispatch. A separate regression checks reported macOS console-lock state; the live OS lock screen was not triggered because remote recovery was not confirmed. |

Acceptance fixes: macOS tool windows now keep the passive cursor visible when another app has focus. Only the ghost's verified, native mouse-transparent window ID is excluded from hit testing; ordinary HUD windows still block self-clicks. Selected-window capture requests backing resolution, with coordinate mapping based on the dimensions actually returned. TextEdit's missing `AXEnabled` is accepted only for a focused, unprotected editor with a writable text selection. App switching uses Launch Services for the resolved running bundle and still checks the exact foreground PID.

Only one physical display was available. Physical mixed-DPI displays, packaged distribution, a manual HID interruption, and a real macOS lock transition remain unverified.

### Coordinated physical acceptance

The typed worker lock is process-local. Before a live run, confirm that Agent 1 has paused automation and that one Mark instance is the only desktop-input owner. Do not modify Agent 1's checkout or enable pointer fallback on their behalf. Keep screenshots and test text local. Use disposable windows only; avoid tabs with accounts or private content.

1. Open an untitled TextEdit document, focus its editor and read its AX snapshot. Insert a harmless sentence through `ElementRequest`; independently read back the full sentence and confirm that the physical pointer stayed still.
2. Open two distinct, non-overlapping disposable windows in one app. Submit `WindowRequest(..., "raise")` for the non-focused window and independently check AX focus. For a second app, verify foreground PID after an explicit `AppRequest("switch", ...)`.
3. In a disposable browser window, load a static local test page with a clickable toggle and a long predictable scroll region. Capture the known after states manually, then restore the baseline. Enable Physical Pointer Fallback in Controls only for the test. From a new window screenshot, select the control pixel and submit `VisualClickRequest`; repeat for one `VisualScrollRequest` targeting page content. Independently confirm the toggle and scroll position; no replay on stale or uncertain operations.
4. Observe genuine movement and feedback in the HUD while the preceding actions run. For cancellation, have the native progress callback set the cancellation event after the first dispatch in a multi-step Calculator request. Confirm a cancelled result, one dispatch, and visible cleanup. Do not record unrelated desktop content.
5. Select a disposable region using ⌘⌥⇧R; compare the preview with visible landmarks. Repeat on Retina and any available secondary display, recording each capture's point bounds, image size and mapped position. Dismiss previews and restore the original pointer-fallback setting.

The region picker and exact-window fast path are independent implementations inspired by Atticus. No global shortcut, learned workflow engine, or Atticus code was added. Exact pixel verification is intentionally conservative: animation, hover styling, or changing browser chrome can invalidate a frame. Capture the authorized baseline with the pointer already positioned over a hover-sensitive target, or use AX where available.
