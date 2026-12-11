"""Menu-bar commands as a generic, native capability of every macOS app.

The window-scoped Accessibility scan used by the desktop agent never sees the
menu bar, yet the menu bar is the one command surface every Mac application
shares (New, Save, Duplicate, Bold, Show Sidebar, ...). This module reads it
as data — titles, enabled state, keyboard shortcut and path — and presses an
item by *path*, re-resolving it fresh at execution time. Closed menu items
expose no geometry, so nothing here ever uses coordinates.

No application or command names are hardcoded. Consequential items (delete,
quit, send, ...) are flagged through the same generic label rule as window
controls and are never pressed by the agent without authorization.
"""
from __future__ import annotations

import time
from dataclasses import dataclass
from typing import Optional

MAX_ITEMS = 220
MAX_DEPTH = 3          # top menu > item > submenu item
SCAN_BUDGET_S = 1.2
SKIP_TOP = {"apple"}    # the system Apple menu is not the app's command set


@dataclass(frozen=True)
class MenuCommand:
    path: tuple[str, ...]
    enabled: bool
    shortcut: str = ""
    checked: bool = False

    @property
    def title(self) -> str:
        return self.path[-1] if self.path else ""

    @property
    def label(self) -> str:
        return " > ".join(self.path)


def _attr(AS, node, name):
    try:
        err, value = AS.AXUIElementCopyAttributeValue(node, name, None)
        return value if err == 0 else None
    except Exception:
        return None


def _kids(AS, node) -> list:
    try:
        return list(_attr(AS, node, "AXChildren") or [])
    except Exception:
        return []


def _shortcut(AS, node) -> str:
    char = str(_attr(AS, node, "AXMenuItemCmdChar") or "")
    if not char.strip():
        return ""
    mods = _attr(AS, node, "AXMenuItemCmdModifiers")
    mods = int(mods) if isinstance(mods, int) else 0
    # kAXMenuItemModifier: 1 shift, 2 option, 4 control, 8 = no command key.
    out = ("⌃" if mods & 4 else "") + ("⌥" if mods & 2 else "") + ("⇧" if mods & 1 else "")
    out += "" if mods & 8 else "⌘"
    return out + char.upper()


def _walk(AS, pid: int, budget_s: float = SCAN_BUDGET_S):
    """Yield (path, node) for every titled menu item, bounded in time/size."""
    app = AS.AXUIElementCreateApplication(int(pid))
    bar = _attr(AS, app, "AXMenuBar")
    if bar is None:
        return
    deadline = time.monotonic() + budget_s
    count = 0
    for top in _kids(AS, bar):
        top_title = str(_attr(AS, top, "AXTitle") or "").strip()
        if not top_title or top_title.lower() in SKIP_TOP:
            continue
        stack = [((top_title,), menu) for menu in _kids(AS, top)]
        while stack:
            if time.monotonic() > deadline or count >= MAX_ITEMS:
                return
            prefix, menu = stack.pop(0)
            for item in _kids(AS, menu):
                title = str(_attr(AS, item, "AXTitle") or "").strip()
                if not title:
                    continue      # separators
                path = prefix + (title,)
                count += 1
                yield path, item
                if len(path) < MAX_DEPTH:
                    stack.extend((path, sub) for sub in _kids(AS, item))


def commands(pid: int, *, budget_s: float = SCAN_BUDGET_S) -> list[MenuCommand]:
    """Fresh menu command list for one exact process. [] when unavailable."""
    try:
        import ApplicationServices as AS
        if not AS.AXIsProcessTrusted():
            return []
        out = []
        for path, node in _walk(AS, pid, budget_s):
            mark = _attr(AS, node, "AXMenuItemMarkChar")
            out.append(MenuCommand(path=path, enabled=bool(_attr(AS, node, "AXEnabled")),
                                   shortcut=_shortcut(AS, node), checked=bool(mark)))
        return out
    except Exception:
        return []


def is_consequential(cmd: MenuCommand) -> bool:
    from core.ui_observation import _CONSEQUENTIAL
    return bool(_CONSEQUENTIAL.search(cmd.title))


def payload(cmds: list[MenuCommand], *, limit: int = 120) -> list[dict]:
    """Redacted planner view: enabled, non-consequential commands only.

    Menu titles can embed document names ("Close “report.txt”"); quoted names
    are elided so file names do not leave the machine.
    """
    import re
    out = []
    for i, c in enumerate(cmds):
        if not c.enabled or is_consequential(c):
            continue
        path = [re.sub(r"[“\"][^”\"]*[”\"]", "“…”", p)[:48] for p in c.path]
        item = {"menu_id": i, "path": " > ".join(path)}
        if c.shortcut:
            item["key"] = c.shortcut
        if c.checked:
            item["checked"] = True
        out.append(item)
        if len(out) >= limit:
            break
    return out


def press(pid: int, path: tuple[str, ...] | list[str], *, budget_s: float = SCAN_BUDGET_S
          ) -> tuple[bool, str]:
    """Press the menu item at ``path`` after re-resolving it fresh.

    Fails closed when the item is missing, ambiguous, disabled or
    consequential. Returns (dispatched, detail); dispatch is NOT verification.
    """
    path = tuple(str(p) for p in path)
    try:
        import ApplicationServices as AS
        if not AS.AXIsProcessTrusted():
            return False, "macOS Accessibility permission is not granted"
        hits = [node for p, node in _walk(AS, pid, budget_s) if p == path]
        if len(hits) != 1:
            return False, ("that menu command is no longer present" if not hits
                           else "that menu command is ambiguous")
        node = hits[0]
        if not bool(_attr(AS, node, "AXEnabled")):
            return False, "that menu command is disabled right now"
        if is_consequential(MenuCommand(path=path, enabled=True)):
            return False, "that menu command could be consequential; ask the user first"
        err = AS.AXUIElementPerformAction(node, "AXPress")
        if err:
            return False, f"macOS refused the menu command (error {int(err)})"
        return True, "menu command dispatched through Accessibility"
    except Exception as exc:
        return False, f"menu command failed ({type(exc).__name__})"


def find(cmds: list[MenuCommand], menu_id: Optional[int]) -> Optional[MenuCommand]:
    if isinstance(menu_id, int) and 0 <= menu_id < len(cmds):
        return cmds[menu_id]
    return None
