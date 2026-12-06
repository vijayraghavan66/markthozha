# Thozha 3.0 Computer Use

## Codex CLI path (no API key)

The `computer_control` action `computer_use` uses the existing signed-in Codex
CLI. It attaches one screenshot with `codex exec --image`, asks for one strict
JSON action, and dispatches that action through Mark's existing `core.screenact`
path. The Codex CLI is configured with its shell, browser, app, image-view, and
built-in computer tools disabled for this request; Mark is the only process
that dispatches mouse and keyboard actions. The loop is bounded by action,
step, timeout, and cancellation limits, and the passive cursor overlay receives
the actual dispatched pointer events.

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
- Do not place API keys in the prompt. Codex CLI sign-in and the OpenAI API key
  are separate credentials.
- On this Mac, the current branch interpreter passed both permission
  preflights, captured the 1800×1169 desktop, and dispatched a four-pixel
  pointer move through `screenact` before restoring the cursor. The packaged
  Thozha 3.0 app still needs its own restart and acceptance because macOS
  permissions are attached to the running app identity. The running original
  Mark checkout was not changed or restarted by this branch.
