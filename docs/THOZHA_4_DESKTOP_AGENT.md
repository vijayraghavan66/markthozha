# Thozha 4.0 — Accessibility-first desktop agent

## Audit findings (verified at fd801b3)
- `core/computer_intent.is_local_brightness_lookup` + `core/local_settings.locate_brightness` were a one-example handler (Displays → Brightness), wired as a special case into `screen_process` in `main.py`.
- Every other in-app request was routed by the tool description and `prompt.txt` to `computer_control action=computer_use`. That route always attaches a screenshot to Codex, so it always needed screenshot-sharing approval. This happened even though the live AX tree already had the controls: System Settings exposes all 28 sidebar entries with labels and `com.apple.settings.*` identifiers.
- The ghost cursor only accepted `delivered=True` input events, so pointing without clicking could not be shown. The animation was 0.14 s, the cursor was held for 2.5 s, and the overlay window stayed at normal level.
- Authorization had no capability for harmless navigation. Unknown tools fell through to per-call screenshot consent.

## Changes
- `core/ui_observation.py`: builds a structured observation of one window from the AX tree (roles, labels, identifiers, hierarchy, label-to-control association by row, safe state, supported actions). It matches a described control generically, with no app or control tables. `planner_payload` is the only output that can leave the machine. It is bounded to 140 elements and never includes field values or secure fields.
- `core/desktop_agent.py`: runs observe → resolve locally → text-only planner (signed-in Codex CLI, **no image**, no shell/network) → host validation → native `screenact` AX dispatch under the single owner lease → re-observe and verify → replan, with bounded steps.
  - Each intent is handled separately. find/point/highlight/explain never activate the target or any value control.
  - Labels that look consequential are refused.
  - Ambiguous matches → `ask`. No AX → `failed` + `visual_fallback`.
- `actions/desktop_agent.py`: a new typed tool (goal, intent, app, target, text).
- Ghost cursor: adds guidance events (`point`/`highlight`, `observed=True`, never `delivered`). They draw a pulsing outline around the target with no click ripple. Also: 0.55 s movement, 7 s hold for guidance, status-level window on all Spaces, still click-through.
- Authorization: new `semantic_navigation` capability (trusted by default) for find/point/explain. Operating intents use the existing app-scoped `native_accessibility`. Screen sharing still needs its own consent.
- Removed the brightness-specific handler and its test. The prompt and tool descriptions now route in-app requests to `desktop_agent`. The screenshot planner is kept only as the consented fallback.

## Verified (live, on this Mac, from source, not the app's conversation)
| Request | Result |
|---|---|
| point to Sound | Sidebar Sound outlined (screenshot), clicked=false, 2–3 s |
| show where to change refresh rate | Planner opened Displays, pointed at the Refresh-rate popup, 13.7 s |
| where is alert volume | Navigated to Sound, pointed at the Alert volume slider |
| find Bluetooth | pointed, 2.6 s |
| Activity Monitor: point to memory | Memory tab pointed |
| explain Activity Monitor window | Local semantic summary |
| TextEdit: highlight font control | highlighted, not clicked |
| Calculator scientific mode (click) | **Failed honestly**: the mode switch is a menu, which AX row navigation does not cover |

Tests: `tools/test_desktop_agent_generalization.py` has 15 tests on invented apps and labels. The full `tools/` suite is unchanged against baseline. The same 3 tests fail before and after: `test_codex_tool_budget`, `test_native_safety`'s Calculator tests (which need a live Calculator), and `test_pointer_observer`, a script with no unittest cases.

## Remaining limitations
- Menu-bar menus, scrolling to off-screen rows, and slider value changes are not implemented in the agent yet. It reports them as failures.
- Spoken/typed end-to-end acceptance through Gemini Live (scenarios A–J) still needs the owner. It was not performed by the development agent.
- No separate subagents were used. All work was done by one integrator, and the acceptance requests were chosen by that same agent.
