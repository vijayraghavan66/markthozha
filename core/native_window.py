"""Exact-window macOS Accessibility operations, without AppleScript."""
from __future__ import annotations

from core import screenview


def execute(request, check, sent, pause, verify) -> str:
    import ApplicationServices as ax
    import Quartz

    target = request.target
    if target.pid <= 0 or target.window_id <= 0 or screenview.is_own_pid(target.pid):
        raise ValueError("Select an exact non-assistant window.")
    if not ax.AXIsProcessTrusted():
        raise PermissionError("macOS Accessibility permission is not granted.")
    app = ax.AXUIElementCreateApplication(target.pid)
    ax.AXUIElementSetMessagingTimeout(app, min(0.5, check()))

    def attr(node, name):
        return screenview._ax_attr(ax, node, name)

    def geometry(node):
        position = attr(node, "AXPosition")
        size = attr(node, "AXSize")
        if position is None or size is None:
            return None
        ok_p, point = ax.AXValueGetValue(position, ax.kAXValueCGPointType, None)
        ok_s, extent = ax.AXValueGetValue(size, ax.kAXValueCGSizeType, None)
        if ok_p and ok_s:
            return int(point.x), int(point.y), int(extent.width), int(extent.height)
        return None

    def selected():
        rows = Quartz.CGWindowListCopyWindowInfo(Quartz.kCGWindowListOptionIncludingWindow, target.window_id) or []
        rows = [row for row in rows if row.get("kCGWindowNumber") == target.window_id
                and row.get("kCGWindowOwnerPID") == target.pid and row.get("kCGWindowLayer") == 0]
        if len(rows) != 1:
            raise ValueError("The selected window is no longer available.")
        bounds = rows[0]["kCGWindowBounds"]
        rect = tuple(int(bounds[k]) for k in ("X", "Y", "Width", "Height"))
        windows = attr(app, "AXWindows") or ()
        if len(windows) > 40:
            raise ValueError("Too many windows for an unambiguous bounded lookup.")
        matches = []
        for node in windows:
            check()
            if geometry(node) == rect:
                matches.append(node)
        if len(matches) != 1:
            raise ValueError("The selected Quartz window does not match one exact AX window.")
        return matches[0], rect

    node, rect = selected()
    op = request.operation
    if op == "raise":
        if request.pair is not None:
            raise ValueError("Raise does not take geometry.")
        if screenview.foreground_pid() != target.pid or attr(node, "AXMinimized"):
            raise ValueError("Switch to the selected application and restore the window before raising it.")
        def focused():
            return screenview.foreground_pid() == target.pid and attr(app, "AXFocusedWindow") == node
        if focused():
            return "The selected window is already focused."
        current, current_rect = selected()
        check()
        if current != node or current_rect != rect or screenview.foreground_pid() != target.pid:
            raise ValueError("The selected window changed before dispatch.")
        if ax.AXUIElementPerformAction(node, "AXRaise") != 0:
            raise RuntimeError("macOS did not confirm the window raise.")
        sent(op)
        verify(focused, check, pause)
        return "Selected window focus verified."
    if op in ("minimize", "restore"):
        if request.pair is not None:
            raise ValueError("Minimize/restore do not take geometry.")
        attribute, value = "AXMinimized", op == "minimize"
        matches = lambda: attr(node, attribute) == value
    elif op in ("move", "resize"):
        pair = request.pair
        if pair is None or len(pair) != 2 or any(type(n) is not int or abs(n) > 16384 for n in pair):
            raise ValueError("Supply two integer coordinates or dimensions.")
        if op == "move":
            x, y = pair
            if not any(m["left"] <= x < m["left"] + m["width"]
                       and m["top"] <= y < m["top"] + m["height"] for m in screenview.monitors()[1:]):
                raise ValueError("The requested window origin is not on a display.")
            attribute = "AXPosition"
            value = ax.AXValueCreate(ax.kAXValueCGPointType, Quartz.CGPointMake(*pair))
            expected = (*pair, *rect[2:])
        else:
            if min(pair) < 80:
                raise ValueError("Window dimensions must be at least 80 points.")
            attribute = "AXSize"
            value = ax.AXValueCreate(ax.kAXValueCGSizeType, Quartz.CGSizeMake(*pair))
            expected = (*rect[:2], *pair)
        matches = lambda: geometry(node) == expected
    else:
        raise ValueError("Unsupported window operation.")
    check()
    if matches():
        return "The selected window already has the requested state."
    current, current_rect = selected()
    if current != node or rect != current_rect:
        raise ValueError("The selected window changed before dispatch.")
    check()
    if ax.AXUIElementSetAttributeValue(node, attribute, value) != 0:
        raise RuntimeError("macOS did not confirm the window action.")
    sent(op)
    verify(matches, check, pause)
    return f"Window {op} verified."
