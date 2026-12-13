"""Live acceptance for the native pointer against real TextEdit controls.

Reads real Accessibility frames (no guessed coordinates), drives the
overlay through guide and execute modes, checks that the overlay never
takes focus or intercepts the frontmost app, and records frame timing.
Writes commercial/docs/evidence/pointer-acceptance.json.
"""
import json
import subprocess
import sys
import time
from pathlib import Path

from ApplicationServices import (AXUIElementCreateApplication, AXUIElementCopyAttributeValue,
                                 AXValueGetValue, kAXValueCGPointType, kAXValueCGSizeType)
from AppKit import NSWorkspace

sys.path.insert(0, str(Path(__file__).parent))
from pointer_client import PointerClient  # noqa: E402


def ax(el, attr):
    err, v = AXUIElementCopyAttributeValue(el, attr, None)
    return v if err == 0 else None


def frame(el):
    p, s = ax(el, "AXPosition"), ax(el, "AXSize")
    _, pt = AXValueGetValue(p, kAXValueCGPointType, None)
    _, sz = AXValueGetValue(s, kAXValueCGSizeType, None)
    return pt.x, pt.y, sz.width, sz.height


def find(el, role, depth=0, out=None):
    out = [] if out is None else out
    if depth > 8:
        return out
    if ax(el, "AXRole") == role:
        out.append(el)
    for c in ax(el, "AXChildren") or []:
        find(c, role, depth + 1, out)
    return out


def front_bundle():
    return NSWorkspace.sharedApplication().frontmostApplication().bundleIdentifier() \
        if hasattr(NSWorkspace, "sharedApplication") else \
        NSWorkspace.sharedWorkspace().frontmostApplication().bundleIdentifier()


def main():
    subprocess.run(["open", "-a", "TextEdit"], check=True)
    time.sleep(1.5)
    subprocess.run(["osascript", "-e", 'tell application "TextEdit" to make new document'], check=True)
    time.sleep(1.0)
    pid = int(subprocess.check_output(["pgrep", "-n", "TextEdit"]).strip())
    app = AXUIElementCreateApplication(pid)
    win = ax(app, "AXFocusedWindow")
    targets = [e for e in find(win, "AXButton") + find(win, "AXPopUpButton") if ax(e, "AXPosition")][:6]
    targets.append(find(win, "AXTextArea")[0])
    before = NSWorkspace.sharedWorkspace().frontmostApplication().bundleIdentifier()

    ptr = PointerClient()
    ptr.configure(size=1.0, glow=0.7, trail=True, speed=1.0, panel=True)
    results = []
    modes = ["show", "guide", "explain", "execute"]
    for i, el in enumerate(targets):
        x, y, w, h = frame(el)
        mode = modes[i % len(modes)]
        t0 = time.perf_counter()
        ptr.move(x + w / 2, y + h / 2, mode="execute" if mode == "execute" else "guide")
        dispatch_ms = (time.perf_counter() - t0) * 1000
        ptr.highlight(x, y, w, h, radius=6)
        ptr.guide(f"{ax(el, 'AXRole')[2:]} {i + 1} of {len(targets)}", title=f"Step {i + 1}",
                  kind="do" if mode == "execute" else mode)
        arrived = ptr.wait_arrived(4)
        travel_ms = (time.perf_counter() - t0) * 1000
        if mode == "execute":
            ptr.click()
        ok = bool(arrived) and abs(arrived["x"] - (x + w / 2)) < 1 and abs(arrived["y"] - (y + h / 2)) < 1
        results.append({"role": ax(el, "AXRole"), "mode": mode, "hotspot_on_target": ok,
                        "dispatch_ms": round(dispatch_ms, 2), "travel_ms": round(travel_ms)})
        time.sleep(0.25)
    # Multi-display / interruption: retarget mid-flight.
    ptr.move(200, 200); time.sleep(0.05); ptr.move(600, 400)
    retarget = ptr.wait_arrived(4)
    ptr.configure(reduce_motion=True); ptr.move(300, 300)
    rm = ptr.wait_arrived(1)
    time.sleep(0.5)
    after = NSWorkspace.sharedWorkspace().frontmostApplication().bundleIdentifier()
    stats = ptr.close()
    subprocess.run(["osascript", "-e",
                    'tell application "TextEdit" to close front document saving no'])
    out = {
        "targets": results,
        "modes_exercised": sorted({r["mode"] for r in results}),
        "all_hotspots_exact": all(r["hotspot_on_target"] for r in results),
        "max_dispatch_ms": max(r["dispatch_ms"] for r in results),
        "interrupted_retarget_arrived": bool(retarget and abs(retarget["x"] - 600) < 1),
        "reduced_motion_arrived": bool(rm),
        "frontmost_before": before, "frontmost_after": after,
        "focus_preserved": before == after,
        "frame_stats": stats,
    }
    dest = Path(__file__).parents[1] / "docs" / "evidence" / "pointer-acceptance.json"
    dest.parent.mkdir(parents=True, exist_ok=True)
    dest.write_text(json.dumps(out, indent=2))
    print(json.dumps(out, indent=2))


if __name__ == "__main__":
    main()
