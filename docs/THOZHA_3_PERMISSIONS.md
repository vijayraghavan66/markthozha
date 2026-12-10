# Thozha 3.0 permissions

The Permissions panel is available from Setup. It controls Thozha's own
low-risk authorization policy. It does not change macOS TCC, disable the
desktop owner/HID safety lease, broaden Codex's sandbox, or grant external
services access to screenshots by default.

## Modes

- **Ask every time** asks before each classified action. Existing specialized
  confirmations remain responsible for sensitive operations.
- **Trusted assistant** is the default. Application launches, window switching,
  public web/repository research, bounded background tasks, and other listed
  low-risk operations do not get a repetitive approval prompt. Accessibility
  and scrolling are automatically allowed only in the approved application
  list (fresh installs include Calculator and TextEdit). Project edits and
  builds are scoped to approved personal workspaces (`~/Desktop/JarvisProjects`
  by default). The local Calculator path requires the actual OS Accessibility
  permission to press controls.
- **Custom permissions** allows the owner to choose capabilities, applications,
  and workspace folders. A missing grant returns to a one-action confirmation.

High-impact messages and irreversible/system changes keep explicit
confirmations. Public research never receives personal memory by default.

## Temporary screen sharing

The Permissions panel can grant a session-scoped, provider/purpose/app-specific
screen-sharing permission. It expires after the selected time and can be
revoked immediately. Ask Every Time mode ignores temporary grants. Camera
sharing remains per-use. Without a session grant, the existing HUD confirmation
precedes capture and external transfer. A Calculator request handled by the
local AX fast path needs no screenshot transfer.

## Physical input and OS privacy

Physical Pointer Fallback and Keyboard Fallback are separate settings; neither
is required for the passive HeyClicky ghost cursor. macOS Accessibility,
Screen Recording, and Microphone statuses are displayed read-only. Thozha never
resets, grants, or tricks TCC. Opening an app uses Launch Services and does not
need Accessibility; controlling its buttons does.

Codex CLI still runs under its existing signed-in identity and host-built
workspace-only/network-disabled configuration. Authorization modes do not
change that sandbox or enable shell/browser tools inside screenshot planning.

`tools/test_authorization.py` covers mode behavior, app/workspace scope,
session expiry/revocation, and action gating. `tools/test_confirm_gate.py`
verifies that a second pending approval cannot replace or queue behind the
first.
