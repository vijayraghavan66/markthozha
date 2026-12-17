# macOS VM acceptance environment (instructions only)

**Status: not set up.** The development Mac is DEP/MDM-enrolled and no policy authorizing virtualization software has been verified.
Nothing was downloaded, installed or configured. Use a personally owned or explicitly authorized Apple Silicon Mac.

## Pre-flight (on the authorized Mac)
1. Confirm ownership/authorization and that no organization policy forbids virtualization tools.
2. `sysctl kern.hv_support` must print `1`. Apple Silicon guests need macOS 12+ host (macOS 13+ recommended).
3. Do not disable SIP/Gatekeeper, and do not use a managed Apple ID or MDM enrollment inside the guest.

## Tool comparison
| Tool | Fit | Notes |
|---|---|---|
| Tart | Best for repeatable runs | CLI, OCI-style images, `tart clone` = instant snapshot, scriptable (`tart run --no-graphics`, `tart exec` via guest agent). |
| VirtualBuddy | Good for manual testing | GUI over Virtualization.framework, easy macOS install, snapshots by copying the VM bundle. |
| UTM | General purpose | Works (Apple Virtualization backend) but macOS-guest automation is weakest. |

All three use Apple's Virtualization.framework for macOS guests. Recommendation: **Tart** for automated acceptance, VirtualBuddy for manual inspection.

## Target configuration
4 CPU cores, 6 GB RAM (raise to 8 GB if WebKit tests swap), ~80 GB sparse disk, clean macOS install restored from Apple's IPSW.

## Workflow (Tart)
```
tart create --from-ipsw latest thozha-base --disk-size 80
tart set thozha-base --cpu 4 --memory 6144
tart run thozha-base              # finish Setup Assistant by hand; create a local test user; do not sign into iCloud
tart clone thozha-base thozha-clean   # reusable clean snapshot
tart clone thozha-clean run-$(date +%s)
```
Per run: copy `Thozha-Beta3.dmg` in (shared directory), verify `shasum -a 256`, install by dragging the app, and run the acceptance list:
onboarding, browser-wide consent, Gemini Live voice, AI cursor, dialogs, upload/download, tab switching, cross-window, computer-control permissions (guest TCC prompts are answered by a human).
Measure with `FramePacingMonitor` output and Activity Monitor; record CPU, RAM and frame pacing in `docs/evidence/`.

## Limits
Guest GPU is paravirtualized, so frame-rate and 120 Hz numbers from a VM are **not** representative; take them on real hardware.
Microphone and camera passthrough to guests is limited; voice tests may need a real device.

## Runtime acceptance checklist (macOS Tahoe VM, authorized host only)

Status of every item is **NOT RUN** until a human records it in `docs/evidence/vm-<date>/`. Source-level tests do not count.
Setup per run: fresh clone, copy DMG, `shasum -a 256` equals the delivery hash, drag-install, launch.

1. Onboarding: one-time browser consent appears once; "Not now" persists across relaunch.
2. Browser access: open 3 sites, no per-site prompts; toggle off in Settings → assistant refused immediately; exclude one site via shield → purged.
3. Private tab: never shared with Gemini Live/Supervisor; context empty.
4. Cursor: ask "click that button" → cursor glides, pulses only after the click happened; failed click → no pulse; Settings toggle hides it; Reduce Motion on → no animation; two background agents → two colours.
5. Interaction: dropdown, checkbox, slider, contenteditable, drag-drop, keyboard shortcut on a test page.
6. Dialogs: alert/confirm/prompt sheet; answer by voice; destructive confirm asks.
7. Upload: file chooser, approval names the file; `.ssh`/`.env` refused. Download: status/cancel/retry.
8. Popups/windows: `window.open` → window; `windows`, `focus_window`, `close_window`; main window not closable.
9. Scroll/zoom/wait_for: scroll a little, `to=bottom` at edge reports `moved=false`; zoom in/out/reset; wait_for text.
10. Gemini Live: interrupt mid-browse → fresh context; "stop" → everything cancelled and cursors cleared.
11. Emergency stop: running background research stops, checkpoint removed, no consequential action repeated on restart.
12. Restart recovery: kill app mid-task → resume offers continue; completed purchase/send not repeated.
13. Privacy: password/OTP/card fields never appear in context; prompt-injection page cannot change policy.
14. Performance: record CPU, RAM and FramePacingMonitor output while scrolling a heavy page with observation on. Record numbers; do not claim 120 FPS without them.
15. Computer control: grant Accessibility/Screen Recording by hand in the guest; run one app-launch + one AX click task; confirm emergency stop halts it.

## Added acceptance items (all NOT RUN)
16. Cancel a paused agent from the UI; confirm it does not resume and no cursor remains.
17. `windows`/`focus_window`/`close_window` with two browser windows; main window cannot be closed.
18. Toggle the AI cursor in Settings, relaunch, confirm persistence.
