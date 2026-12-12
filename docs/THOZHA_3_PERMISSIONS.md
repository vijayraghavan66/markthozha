# Thozha 4.0 permissions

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
  by default). A bare calculation follows the local Calculator AX path only
  when Calculator is the verified foreground app; another app cannot borrow
  that grant. Typing into a safe focused field uses macOS AXSelectedText before
  considering keyboard fallback, so ordinary TextEdit entry needs neither
  keyboard injection nor screenshot sharing. Both still require OS Accessibility.
- **Custom permissions** allows the owner to choose capabilities, applications,
  and workspace folders. A missing grant returns to a one-action confirmation.

High-impact messages and irreversible/system changes keep explicit
confirmations. Public research never receives personal memory by default.

Closing Thozha is also confirmation-gated. The Live model's `shutdown_jarvis`
call now displays a Close Thozha confirmation and leaves the session running
until the owner accepts it; a misclassified utterance cannot close the app.

## Ordinary command routing

In Trusted mode, `open_app`, named window switching, public repo research, and
starting bounded background work are allowed by their scoped capability. When
the owner has opened Calculator and it is the verified foreground app, a bare
follow-up such as “Calculate 27 times 13” is classified as local Calculator AX;
it does not ask to share a screenshot. A bare calculation while another app is
foreground does not borrow Calculator's grant. For TextEdit, `computer_control`
`type` uses AXSelectedText on a safe focused field on macOS, with no keyboard
fallback or image transfer. Screenshot-driven Codex/Gemini perception remains
a separate external-transfer decision because it sends screen content out.

## Temporary screen sharing

The Permissions panel can grant a session-scoped, provider/purpose/app-specific
screen-sharing permission. It expires after the selected time and can be
revoked immediately. Ask Every Time mode ignores temporary grants. Camera
sharing remains per-use. Without a session grant, the existing HUD confirmation
precedes capture and external transfer. Calculator requests handled by local AX
need no screenshot transfer. Direct local actions should be used for simple app
work; visual Codex planning is reserved for tasks that need screen perception or
multi-step visual reasoning.

## Physical input and OS privacy

Physical Pointer Fallback and Keyboard Fallback are separate settings; neither
is required for the passive Thozha Pointer ghost cursor. macOS Accessibility,
Screen Recording, and Microphone statuses are displayed read-only. Thozha never
resets, grants, or tricks TCC. Opening an app uses Launch Services and does not
need Accessibility; controlling its buttons does.

On 2026-12-11, the ad-hoc launcher signature produced a CDHash-based designated
requirement. System Settings showed the old Thozha grant as enabled, while the
newly signed process returned false for Accessibility and Screen Recording.
The fix created one CA:FALSE signing leaf in the login Keychain, trusted only
for code signing there, then rebuilt the app with a stable designated
requirement (`identifier com.vijay.thozha3` plus the dedicated certificate).
Only Thozha's stale Accessibility and ScreenCapture approvals were reset and
re-added. The latest live startup health now reports Gemini Live connected,
Accessibility available, microphone available and screen capture available.
The app's Python child remains `org.python.python`; the native launcher is
`com.vijay.thozha3` and both are verified separately at runtime.

An enabled macOS Screen Recording grant allows local capture, but it is not a
blanket approval to upload screenshots to Gemini or Codex. Known settings
lookups such as “locate brightness in System Settings” now use the local AX
tree and open Displays directly, so they do not need an external screenshot or
share prompt. Actual visual questions still ask before sending screen content.

Codex CLI still runs under its existing signed-in identity and host-built
workspace-only/network-disabled configuration. Authorization modes do not
change that sandbox or enable shell/browser tools inside screenshot planning.

`tools/test_authorization.py` covers mode behavior, app/workspace scope,
session expiry/revocation, and action gating. `tools/test_confirm_gate.py`
verifies that a second pending approval cannot replace or queue behind the
first.
