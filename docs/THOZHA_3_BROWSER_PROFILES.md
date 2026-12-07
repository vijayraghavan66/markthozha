# Visible isolated browser mode

`browser_control` keeps its existing behavior by default: a direct navigation
uses the user's selected browser profile. When a task should display public
results without touching saved tabs or employer sessions, pass
`isolated_profile=true`.

In isolated mode, Thozha launches a visible Playwright-controlled browser
window using a separate persistent profile under
`~/.jarvis_profiles/isolated/<browser>`. It does not query, restore, or attach to
the user's existing browser tabs, cookies, or profile. Navigation returns the
actual page URL and title read back after loading. Later click, read, and
navigation calls reuse that isolated session even if the model omits the flag.
The browser can be closed through `browser_control`'s own session close action.

The isolated profile starts signed out. It is intended for public research,
local previews, and product comparison. The browser tool does not place orders
or submit payment actions.

This mode is separate from screenshot-driven native computer use. It does not
move the system cursor. Native app interaction uses Mark's Accessibility
actions when available; visual-only native input has separate limits.

## Automated checks

The focused tests verify that isolated navigation avoids the native real-profile
launcher, starts a visible persistent context in the isolated profile directory,
returns the page URL/title, reuses the isolated session for follow-up actions,
and leaves default user-profile navigation unchanged.
