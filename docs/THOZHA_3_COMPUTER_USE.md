# Thozha 3.0 Computer Use

The [native desktop interface](THOZHA_3_NATIVE_DESKTOP.md) provides local typed
operations. Explicit Calculator multiplication uses that local AX path first;
it does not run Codex or send screenshots. This includes natural requests such
as “Open Calculator and calculate 27 * 13”: when Calculator is named and the
whole request is a bounded multiplication, the dispatcher infers that exact
target if `target_app` was omitted, opens Calculator, and uses its verified AX
workflow. It must not ask for screen sharing or Physical Pointer Fallback for
this supported calculation.

## Codex CLI path (no API key)

The `computer_control` action `computer_use` uses the existing signed-in Codex
CLI. It attaches one screenshot with `codex exec --image`, asks for one strict
JSON action, and dispatches that action through Mark's existing `core.screenact`
path. The Codex CLI is configured with its shell, browser, app, image-view, and
built-in computer tools disabled for this request; Mark is the only process
that dispatches mouse and keyboard actions. The loop is bounded by action,
step, timeout, and cancellation limits, and the passive cursor overlay receives
the actual dispatched pointer events.

When the foreground app exposes a usable Accessibility tree, the planner also
receives its interactable controls and should return an exact element ID, name,
and role. Mark re-reads the tree after inference, checks that the same app and
window still owns focus, resolves the exact target again, and on macOS invokes
`AXUIElementPerformAction(AXPress)` without moving the system pointer. Only
after the native action succeeds does the passive ghost cursor highlight that
target. Focused macOS text controls use `AXSelectedText` insertion only when
that focused control exposes the writable attribute; otherwise typing fails
closed. Keypress injection is off by default; it can be explicitly enabled with
**Keyboard Fallback** in Controls. Screenshot-coordinate mouse fallback is also
off by default and can be explicitly enabled with **Physical Pointer Fallback**
in Controls. Coordinates are relative to the attached screenshot's upper-left
corner; Mark maps them through that capture's monitor origin and measured
image-pixel scale. The capture is selected from the foreground window's monitor
rather than assuming the primary display.

If an Accessibility snapshot exposes no controls and pointer fallback is off,
the planner is instructed to stop and report that no action was dispatched. It
must not misdiagnose the empty snapshot as a macOS permission failure or tell
the owner to change Controls settings. A supported native route, such as the
Calculator fast path above, should run before screenshot planning.

Before dispatching a screenshot-coordinate action, Mark rechecks the foreground
window, its accessibility digest when available, and a coarse fingerprint of
the selected monitor screenshot. If the screen changed while Codex was
planning, the action is refused and the task must be replanned. Repeated clicks
and unchanged post-action screenshots also stop the loop instead of being
treated as progress. Every action now carries an observable precondition and an
expected postcondition in the strict schema. The next model call must compare a
fresh screenshot/accessibility read with that postcondition and give evidence.
After one unexpected result, it may propose one corrective action from the
observed screen; if that correction repeats the target, remains ambiguous, or
also fails verification, the loop stops without claiming success.

This path does not read or store an OpenAI API key. It does send screenshots and
the user task to the Codex service using the account already authenticated by
the local Codex CLI; `--ephemeral` avoids saving a local conversation. A model
must support image input. A synthetic screenshot smoke with the configured
Codex CLI model returned the expected button label and coordinates; a second
synthetic loop planned one click and verified the next screenshot. The click
executor was mocked, so no desktop input was sent during these checks.

## Responses API option

`openai_computer_use` is a separate explicit action using the OpenAI Responses
API. It requires the OpenAI API key and a model with computer-use support in
ENGINE & PROVIDERS. OpenAI's [Computer use guide](https://developers.openai.com/api/docs/guides/tools-computer-use)
defines this as a tool loop where the application supplies the driver and
executes the returned actions. This option is not selected automatically.

## Runtime requirements and limits

- The Thozha 3.0 process needs the macOS Screen Recording permission to capture
  the display and Accessibility permission for native input. Startup diagnostics
  use Apple's read-only `CGPreflightScreenCaptureAccess` and
  `AXIsProcessTrusted` checks. A denied permission blocks the corresponding
  capture or input action with a direct System Settings path; permission checks
  never request access or display a prompt. If a preflight API is unavailable,
  the permission is reported as unknown and normal platform behavior is kept.
- Both paths use Mark's existing `screenact` dispatcher and report the result
  as a requested action; the application must still verify the visible result.
- Mark's ghost cursor is output-only: it is sent the actual move/click dispatch
  events from `screenact` and cannot synthesize or animate desktop input itself.
- Do not place API keys in the prompt. Codex CLI sign-in and the OpenAI API key
  are separate credentials.
- On this Mac, the current branch interpreter passed both permission
  preflights and a read-only coordinate probe found a 1512×982 primary capture
  at scale 1.0 plus a second monitor with a negative vertical origin. The
  packaged Thozha 3.0 app still needs its own restart and acceptance because macOS
  permissions are attached to the running app identity. The running original
  Mark checkout was not changed or restarted by this branch.
