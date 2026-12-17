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
