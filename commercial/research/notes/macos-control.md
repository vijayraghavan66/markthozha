# macOS control: techniques from credible computer-use code

Read-only source inspection. Claims are **verified by reading the file at the stated revision** unless
marked *(unverified)* — a comment/claim in that project, or behaviour not executed on this MDM host.
Nothing was built, installed or driven.

Thozha baseline: `ThozhaAX/AXEnvironment.swift` (walk 294–344, type 64–93, click 249–263, liveCenter
226–245), `ThozhaAX/DesktopClick.swift` (match 20–36, State/effect 39–57, signature 61–69),
`ThozhaPreview/AppModel+Click.swift` (ladder 90–211, effect 320–335), `ThozhaCore/Objective.swift`
(facts 57–109, planner 1144–1200).

## Matrix

| Repo / revision / license | Files | Capability | Advantage | Integration | Security | Recommendation |
|---|---|---|---|---|---|---|
| **AXSwift** `e18a184` MIT | `Sources/UIElement.swift:208–261, 287–360, 560–576`; `Observer.swift:27–163` | Typed AX wrapper: batched multi-attribute read, windowed array reads, per-element timeout, AXObserver | Thozha does 8–12 IPC reads per node; this does one | Low (patterns; 2021-era Swift) | Public API only | Adopt patterns |
| **cua driver** `d0266c3` MIT | `platform-macos/src/{windows.rs, ax/*.rs, input/*.rs, tools/bring_to_front.rs}`; `cua-driver-core/src/walk_budget.rs` | CGWindowList enumeration + Space/z, window-scoped AX, budgeted walks, identity recheck, Chromium enablement, primer clicks, focus guard | Window identity, budgets, tri-state verification | Medium–high: Rust + **private SPI** (`SLEventPostToPid`, `_AXUIElementGetWindow`) | SPI unfit for notarized/App Store | Mine logic, not code |
| **Agent-S** `0e6270a` Apache-2.0 | `gui_agents/s1/aci/MacOSACI.py:50–108, 125–205`; `s3/agents/grounding.py:337–345` | Numbered AX tree, off-screen filter, OCR merged only where IoU<0.1, coord rescale | Indexed ids for the model; OCR fills unlabeled areas | Low (pyautogui executor) | No post-action verification; model-authored code | Adopt OCR-merge/index idea |
| **UI-TARS desktop** `3ac2cb8` Apache-2.0 | `packages/ui-tars/operators/nut-js/src/index.ts:52–93` | Screenshot with `pixelDensity.scaleX/Y`; 0–1000 coords rescaled to points | Confirms Thozha's 1000-box mapping + Retina path | N/A (Electron/nut.js) | Screenshot-only | Cross-check only |
| **Microsoft UFO** `eae3c0a` MIT (Windows) | `ufo/automator/ui_control/control_filter.py:150–272`; `inspector.py:1–60` | Control inspector + **top-k relevance filter** before the LLM | Thozha truncates a role-first 160 prefix; UFO ranks by plan similarity | Low: lexical variant ~40 lines Swift | None | Adopt lexical top-k |
| **Hammerspoon** `f392895` MIT | `Hammerspoon/HSuicore.m:229–231, 658–660, 880–890`; `extensions/window/libwindow.m:541–566` | `kAXRaiseAction` raise, `AXMain` becomeMain, separate activate, private AX→CGWindowID | The minimal raise/becomeMain split Thozha lacks | Low | One private symbol, guardable | Adopt raise/becomeMain |

## Findings

### 1. Apps, windows, focus
Thozha's app lookup is sound (`app(named:)` 18–30 filters terminated pids via `kill(pid,0)`) but it can
only target the *focused* window (185) and "raises" by `activate()` alone (133–144, 250), so "the
second Safari window" is unaddressable. cua enumerates `CGWindowListCopyWindowInfo` into
`WindowInfo{window_id,pid,title,bounds,layer,z_index,is_on_screen,current_space_id}`
(`windows.rs:31–59`) and drops helper-shaped windows (off-screen, untitled, no Space) **only** when
`AXWindows` is readable and lacks them; an unreadable AX list removes nothing
(`retain_ax_reachable_with` 805–833). `tools/bring_to_front.rs:180–246` separates *request accepted*
from *activated*: success needs frontmost pid == target, `focused_window_id == window_id`, and the
window being that process's front window on its display; global top-of-stack is reported, not required.
Sandbox panels are owned by `com.apple.appkit.xpc.openAndSavePanelService` (`resolve_window_owner`
903–931) — Thozha's "sheet not in the app tree" problem.

### 2. Traversal, limits, identity
Thozha: depth 40 / 700 elements, **no time bound**, ~10 sequential reads per kept node, so a hung app
stalls observation. cua budgets walks — depth 25, 2000 nodes (`ax/tree.rs:27–48`) plus `WalkBudget`
with stop reasons `timeout | node_budget | app_lookup_timeout | app_unresponsive`
(`walk_budget.rs:12–140`) — and returns the partial tree with a truncated flag. Identity is rechecked
at act time by re-reading role/title/description/identifier and comparing, deliberately excluding value
and frame (`ax/snapshot.rs:14–77`). Thozha matches by label+frame and discards `AXIdentifier` except as
a history filter (307–308). Secure fields are already excluded (330, 405–417;
`DesktopAwareness` 236–244); cua additionally hashes the masked string to prove change without reading
it and detects secure→plain toggle (`ax/web_effect.rs:348–351`). Defect: `webEnabled` is keyed by pid
only (95–103), so a recycled pid or relaunched Electron app skips enablement forever; cua keys by
`(pid, kernel start time)` (`ax/enablement.rs:16–24`).

### 3. Input
Thozha's Unicode chunking with explicit flags and ASCII keycode forcing (64–93) is above average.
Missing, all public API: mouseMoved primer before mouseDown (background AppKit drops the down), 28 ms
down→up gap (NSButton tracking loop), `kCGMouseEventClickState` 1→2 for double-click, ~100 ms
multi-click gap, and drag (down → interpolated dragged → up) — `input/mouse.rs:520–585, 628–700`.
`perform` has no drag or double-click at all. Chords should post modifier key-down/up around the base
key; flags-on-one-event can latch (`input/keyboard.rs:396–430`). Per-PID keys into Chromium ≥ macOS 14
need an authentication envelope added by `SLEventPostToPid` *(unverified)* — private SPI; expect
Thozha's per-PID web typing to be silently dropped and read back / fall back to HID while frontmost.
Coordinates: AX is global points; `liveCenter` clipping to the window and checking
`CGGetDisplaysWithPoint` beats Agent-S's `x>=0 && y>=0` filter (`MacOSACI.py:83–86`), which would
discard a left/upper secondary display.

### 4. Post-action verification
Thozha's model is the best of the set: result-bearing `State.diff`, focus ignored (`effect` 53–57),
toggle-self-selection, 8×180 ms polling, no repeat after an effect. Two upgrades: (a) node-scoped digest
(role, subrole, value, enabled, selected, child count, frame bits) over a 500 ms settle window polling
at 40 ms, tri-state Changed/Unchanged/**Unknown** where an incomplete read is never "unchanged"
(`ax/web_effect.rs:1–110`) — Thozha's 700-node cap can hide a change and turn a real effect into
`unverified`; (b) therefore treat a truncated observation as unknown in `effect` (320–335). Duplicate
suppression is already explicit (`Objective.swift:105–109, 1153–1200`).

### 5. Permissions / privacy
Thozha is stricter than every repo: `ObservationPolicy` per-app control vs share grants, always-blocked
password managers, secret heuristics (`DesktopAwareness.swift:118–205`), visual grounding authorized by
the user's utterance (`AppModel+Click` 220–228). Keep it. cua's contribution is UX only: a TCC gate for
Accessibility + Screen Recording that resumes after macOS's quit-and-reopen
(`platform-macos/src/permissions/`). Licenses are compatible (MIT / Apache-2.0); no repo is a drop-in
Swift dependency.

## Prioritized recommendations (Swift)
1. **Batch AX reads** in `walk` — one multi-attribute call per node (role, title, description, help,
   identifier, subrole, position, size, enabled, selected, value, children). Largest single latency win
   on Electron/web trees (AXSwift `UIElement.swift:208–261`).
2. **Time-budget the walk**: ~1200 ms deadline + node cap; return `{elements, complete: Bool}`; map
   `AXError.cannotComplete`/timeout to `appUnresponsive` and back off that pid.
3. **Make truncation visible**: when `complete == false`, `effect()` returns "unknown", never "no
   change".
4. **Identity recheck before acting**: compare role/title/description/AXIdentifier at press time with
   the observation; never rebind by label alone (`snapshot.rs:14–77`).
5. **Window list + targeted raise**: add a CGWindowList snapshot (id, pid, title, bounds, layer, z,
   on-screen) and `raiseWindow` = `AXRaise` + `AXMain` + activate, verified by focused-window id *and*
   frontmost pid; report partial activation honestly (Hammerspoon `HSuicore.m:880–890`).
6. **Fix the pid-keyed enablement cache** to `(pid, process start time)`; re-enable after relaunch.
7. **Mouse fidelity**: mouseMoved primer, 28–40 ms down/up, `clickState` double-click, and new
   drag/double-click plan actions (`PlanStep` + `perform`).
8. **Chord modelling**: real modifier down/up around the base key for `key` actions, especially on HID.
9. **Planner ranking**: score controls lexically against the objective (stop-worded tokens, exact >
   substring), send top-k, keep editable fields/dialogs first — replaces the role-first 160 prefix that
   hid element 460/468.
10. *(Optional)* **Secure-field masked digest** for change proof, plus secure→plain swap detection.

Do **not** adopt: SkyLight `SLEventPostToPid`, `_AXUIElementGetWindow`, CGEvent field stamps, or
Agent-S's model-authored code execution — private API, fragile, or an unbounded action surface.
