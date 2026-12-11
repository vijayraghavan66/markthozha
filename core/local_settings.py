"""Local Accessibility lookups for well-known System Settings controls."""
from __future__ import annotations

import time
from collections.abc import Callable

from core import outcome
from core.screenview import Element, View


def _valid(view: View, pid: int) -> bool:
    return (view.source == "ax" and not view.degraded and int(view.pid or 0) == int(pid))


def _label(element: Element) -> str:
    return " ".join(str(element.label or "").split()).casefold()


def locate_brightness(
    *, pid: int,
    observe: Callable[[], View],
    click: Callable[[Element], object],
    check: Callable[[], None],
    pause: Callable[[float], None] = time.sleep,
    timeout: float = 4.0,
) -> str:
    """Open System Settings → Displays and locate its real Brightness slider.

    This uses only the target application's Accessibility tree. It never takes
    or transfers a screenshot, and it never changes the slider value.
    """
    deadline = time.monotonic() + max(0.5, min(8.0, float(timeout)))
    view = observe()
    if not _valid(view, pid):
        return outcome.failed("locate_setting", "System Settings Accessibility is unavailable",
                              app="System Settings", setting="Brightness")

    opened_displays = False
    while True:
        check()
        slider = [element for element in view.elements
                  if element.role == "slider" and "brightness" in _label(element)
                  and element.enabled and not element.protected]
        if len(slider) == 1:
            return outcome.done("locate_setting", app="System Settings",
                                path="System Settings > Displays",
                                setting="Brightness", control=slider[0].label,
                                verified=True)
        if len(slider) > 1:
            return outcome.failed("locate_setting",
                                  "multiple brightness sliders were exposed; nothing was selected",
                                  app="System Settings")

        if not opened_displays:
            displays = [element for element in view.elements
                        if element.role in {"button", "row", "tab", "link"}
                        and _label(element) == "displays"
                        and element.enabled and not element.protected
                        and element.width >= 2 and element.height >= 2]
            if len(displays) == 1:
                action = click(displays[0])
                if not getattr(action, "ok", False):
                    return outcome.failed("locate_setting",
                                          "System Settings did not open Displays through Accessibility",
                                          app="System Settings")
                opened_displays = True
            elif len(displays) > 1:
                return outcome.failed("locate_setting",
                                      "the Displays navigation target was ambiguous",
                                      app="System Settings")

        if time.monotonic() >= deadline:
            reason = ("Displays opened, but its Brightness slider was not exposed by Accessibility"
                      if opened_displays else
                      "System Settings did not expose the Displays navigation target")
            return outcome.failed("locate_setting", reason, app="System Settings")
        pause(0.08)
        view = observe()
        if not _valid(view, pid):
            return outcome.failed("locate_setting", "System Settings changed during the local lookup",
                                  app="System Settings")
