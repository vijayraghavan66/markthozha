"""Native macOS observation and actions through public Accessibility / Quartz APIs.

Observation returns a compact, numbered list of actionable elements so a planner
can refer to them by stable `ref`. Refs are rebound by (role, label, path) when
the tree changes, never by raw coordinates alone.
"""
from __future__ import annotations

import subprocess
import time
from dataclasses import dataclass, field

import ApplicationServices as AS
import Quartz
from AppKit import NSRunningApplication, NSWorkspace

ACTIONABLE = {
    "AXButton", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
    "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox", "AXLink",
    "AXMenuItem", "AXTab", "AXSlider", "AXCell", "AXRow", "AXStaticText",
}
SECURE_ROLES = {"AXSecureTextField"}


class ObservationError(Exception):
    """Carries a precise reason: permission, not_found, launch_failed, no_window, timeout."""

    def __init__(self, kind: str, message: str):
        super().__init__(message)
        self.kind = kind


def trusted() -> bool:
    return bool(AS.AXIsProcessTrusted())


def screen_capture_allowed() -> bool:
    return bool(Quartz.CGPreflightScreenCaptureAccess())


def _attr(el, name):
    err, val = AS.AXUIElementCopyAttributeValue(el, name, None)
    return val if err == 0 else None


def _frame(el):
    pos, size = _attr(el, "AXPosition"), _attr(el, "AXSize")
    if pos is None or size is None:
        return None
    _, p = AS.AXValueGetValue(pos, AS.kAXValueCGPointType, None)
    _, s = AS.AXValueGetValue(size, AS.kAXValueCGSizeType, None)
    return [float(p.x), float(p.y), float(s.width), float(s.height)]


@dataclass
class Element:
    ref: int
    role: str
    label: str
    value: str
    frame: list | None
    path: str
    handle: object = field(repr=False, default=None)

    def public(self) -> dict:
        d = {"ref": self.ref, "role": self.role, "label": self.label}
        if self.value:
            d["value"] = self.value[:200]
        return d


@dataclass
class Observation:
    app: str
    bundle_id: str
    pid: int
    window: str
    elements: list[Element]
    focused_ref: int | None
    taken_at: float
    duration_ms: float

    def compact(self, limit: int = 160) -> dict:
        return {
            "app": self.app, "window": self.window,
            "focused": self.focused_ref,
            "elements": [e.public() for e in self.elements[:limit]],
        }

    def by_ref(self, ref: int) -> Element | None:
        return next((e for e in self.elements if e.ref == ref), None)


def running_app(name_or_bundle: str):
    key = name_or_bundle.strip().lower()
    if "." in key and " " not in key:  # fresh query; NSWorkspace's list only refreshes on the main run loop
        apps = NSRunningApplication.runningApplicationsWithBundleIdentifier_(name_or_bundle.strip())
        if apps:
            return apps[0]
    for app in NSWorkspace.sharedWorkspace().runningApplications():
        if (app.bundleIdentifier() or "").lower() == key or (app.localizedName() or "").lower() == key:
            return app
    return None


def resolve_app_path(name: str) -> str | None:
    """Find an installed application by display name or bundle id (Launch Services, not a fixed list)."""
    ws = NSWorkspace.sharedWorkspace()
    if "." in name and " " not in name:
        url = ws.URLForApplicationWithBundleIdentifier_(name)
        if url:
            return url.path()
    path = ws.fullPathForApplication_(name)
    if path:
        return path
    out = subprocess.run(["mdfind", f'kMDItemContentType == "com.apple.application-bundle" && kMDItemDisplayName == "{name}*"cd'],
                         capture_output=True, text=True, timeout=3).stdout.split("\n")
    return next((p for p in out if p.endswith(".app")), None)


def launch(name: str, timeout: float = 8.0, need_window: bool = True):
    app = running_app(name)
    if app is None:
        path = resolve_app_path(name)
        if not path:
            raise ObservationError("not_found", f"No installed application named “{name}”.")
        r = subprocess.run(["open", "-a", path], capture_output=True, text=True)
        if r.returncode != 0:
            raise ObservationError("launch_failed", r.stderr.strip() or f"Could not launch {name}.")
        from Foundation import NSBundle
        bid = NSBundle.bundleWithPath_(path).bundleIdentifier() if NSBundle.bundleWithPath_(path) else None
        deadline = time.monotonic() + timeout
        while app is None and time.monotonic() < deadline:
            time.sleep(0.05)
            app = running_app(bid) if bid else running_app(name)
        if app is None:
            raise ObservationError("timeout", f"{name} did not start within {timeout:.0f}s.")
    app.activateWithOptions_(Quartz.NSApplicationActivateIgnoringOtherApps if hasattr(Quartz, "NSApplicationActivateIgnoringOtherApps") else 2)
    if need_window:
        ax = AS.AXUIElementCreateApplication(app.processIdentifier())
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            wins = _attr(ax, "AXWindows")
            if wins:
                return app
            time.sleep(0.05)
        raise ObservationError("no_window", f"{app.localizedName()} has no window yet.")
    return app


def frontmost():
    return NSWorkspace.sharedWorkspace().frontmostApplication()


def observe(app=None, max_nodes: int = 900, include_menus: bool = False) -> Observation:
    if not trusted():
        raise ObservationError("permission", "Accessibility permission is not granted to the Thozha engine host.")
    t0 = time.perf_counter()
    app = app or frontmost()
    pid = app.processIdentifier()
    ax = AS.AXUIElementCreateApplication(pid)
    win = _attr(ax, "AXFocusedWindow") or ((_attr(ax, "AXWindows") or [None])[0])
    sheets = [c for c in (_attr(win, "AXChildren") or []) if _attr(c, "AXRole") == "AXSheet"] if win is not None else []
    if sheets:  # a modal sheet owns input; observe it first so its controls get low refs
        win_children_first = sheets[0]
    else:
        win_children_first = None
    roots = [r for r in (win_children_first or win, _attr(ax, "AXMenuBar") if include_menus else None) if r is not None]
    if not roots:
        raise ObservationError("no_window", f"{app.localizedName()} has no accessible window.")
    focused = _attr(ax, "AXFocusedUIElement")
    elements: list[Element] = []
    focused_ref = None
    stack = [(r, "w" if i == 0 else "m") for i, r in enumerate(roots)][::-1]
    seen = 0
    while stack and seen < max_nodes:
        el, path = stack.pop()
        seen += 1
        role = _attr(el, "AXRole") or ""
        if role in SECURE_ROLES:
            continue  # never read or expose secure input
        subrole = _attr(el, "AXSubrole") or ""
        if subrole == "AXSecureTextField":
            continue
        label = str(_attr(el, "AXTitle") or _attr(el, "AXDescription") or _attr(el, "AXLabel") or "")
        if not label and role == "AXButton":
            label = str(_attr(el, "AXIdentifier") or "")
        value = _attr(el, "AXValue")
        value = value if isinstance(value, str) else ("" if value is None else str(value))
        if role in ACTIONABLE and (label or value or role in {"AXTextArea", "AXTextField"}):
            if role == "AXStaticText" and not value and not label:
                pass
            else:
                e = Element(len(elements) + 1, role, label, value, _frame(el), f"{path}/{role}:{label}", el)
                elements.append(e)
                if focused is not None and el == focused:
                    focused_ref = e.ref
        for i, c in enumerate(reversed(_attr(el, "AXChildren") or [])):
            stack.append((c, f"{path}.{i}"))
    return Observation(app.localizedName() or "", app.bundleIdentifier() or "", pid,
                       str(_attr(win, "AXTitle") or "") if win else "", elements, focused_ref,
                       time.time(), (time.perf_counter() - t0) * 1000)


def rebind(old: Element, obs: Observation) -> Element | None:
    """Find the same semantic control in a fresh observation; refuse when ambiguous."""
    exact = [e for e in obs.elements if e.path == old.path]
    if len(exact) == 1:
        return exact[0]
    same = [e for e in obs.elements if e.role == old.role and e.label == old.label and old.label]
    return same[0] if len(same) == 1 else None


# ── actions ─────────────────────────────────────────────────────────────────

def press(el: Element) -> bool:
    if AS.AXUIElementPerformAction(el.handle, "AXPress") == 0:
        return True
    if el.frame:  # fall back to a real click at the element's own centre
        x, y = el.frame[0] + el.frame[2] / 2, el.frame[1] + el.frame[3] / 2
        for t in (Quartz.kCGEventLeftMouseDown, Quartz.kCGEventLeftMouseUp):
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, Quartz.CGEventCreateMouseEvent(None, t, (x, y), 0))
        return True
    return False


def set_text(el: Element, text: str) -> bool:
    return AS.AXUIElementSetAttributeValue(el.handle, "AXValue", text) == 0


KEYCODES = {
    "return": 36, "enter": 76, "tab": 48, "space": 49, "delete": 51, "escape": 53, "esc": 53,
    "left": 123, "right": 124, "down": 125, "up": 126, "home": 115, "end": 119,
    **{c: k for c, k in zip("asdfhgzxcvbqweryt123465=97-80]ou[ip", [0,1,2,3,4,5,6,7,8,9,11,12,13,14,15,16,17,18,19,20,21,22,23,24,25,26,27,28,29,30,31,32,33,34,35])},
    "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, ",": 43, ".": 47, "/": 44, ";": 41, "'": 39, "\\": 42, "`": 50,
}
MODS = {"cmd": Quartz.kCGEventFlagMaskCommand, "command": Quartz.kCGEventFlagMaskCommand,
        "shift": Quartz.kCGEventFlagMaskShift, "alt": Quartz.kCGEventFlagMaskAlternate,
        "option": Quartz.kCGEventFlagMaskAlternate, "ctrl": Quartz.kCGEventFlagMaskControl,
        "control": Quartz.kCGEventFlagMaskControl}


def key(combo: str, pid: int | None = None) -> bool:
    parts = [p.strip().lower() for p in combo.replace("-", "+").split("+") if p.strip()]
    if not parts or parts[-1] not in KEYCODES:
        return False
    flags = 0
    for m in parts[:-1]:
        if m not in MODS:
            return False
        flags |= MODS[m]
    code = KEYCODES[parts[-1]]
    for down in (True, False):
        ev = Quartz.CGEventCreateKeyboardEvent(None, code, down)
        Quartz.CGEventSetFlags(ev, flags)
        if pid:
            Quartz.CGEventPostToPid(pid, ev)
        else:
            Quartz.CGEventPost(Quartz.kCGHIDEventTap, ev)
    return True


def type_text(text: str, pid: int | None = None) -> None:
    """Unicode keyboard events in short chunks (no clipboard use, so nothing private is left behind)."""
    for i in range(0, len(text), 16):
        chunk = text[i:i + 16]
        for down in (True, False):
            ev = Quartz.CGEventCreateKeyboardEvent(None, 0, down)
            Quartz.CGEventKeyboardSetUnicodeString(ev, len(chunk.encode("utf-16-le")) // 2, chunk)
            if pid:
                Quartz.CGEventPostToPid(pid, ev)
            else:
                Quartz.CGEventPost(Quartz.kCGHIDEventTap, ev)
        time.sleep(0.004)


def menu(app, path: list[str]) -> bool:
    ax = AS.AXUIElementCreateApplication(app.processIdentifier())
    node = _attr(ax, "AXMenuBar")
    for i, title in enumerate(path):
        if node is None:
            return False
        kids = _attr(node, "AXChildren") or []
        if i > 0 and len(kids) == 1 and (_attr(kids[0], "AXRole") == "AXMenu"):
            kids = _attr(kids[0], "AXChildren") or []
        want = title.strip().lower().rstrip("…").rstrip(".")
        match = [k for k in kids if str(_attr(k, "AXTitle") or "").strip().lower().rstrip("…").rstrip(".") == want]
        if len(match) != 1:
            return False
        if i == len(path) - 1:
            return AS.AXUIElementPerformAction(match[0], "AXPress") == 0
        node = match[0]
    return False
