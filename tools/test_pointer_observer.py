"""Pure pointer observer and passive-overlay checks; never moves the OS cursor.

Run with the Mark virtualenv on macOS/Linux:
    QT_QPA_PLATFORM=offscreen python tools/test_pointer_observer.py
"""
from __future__ import annotations

import os
import sys
from contextlib import contextmanager
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))
os.chdir(ROOT)

from PyQt6.QtWidgets import QApplication  # noqa: E402

from core import screenact  # noqa: E402
from core.screenact import Point, _pointer_event  # noqa: E402
from gui.ghost_cursor import GhostCursorOverlay, map_mouse_to_qt_local  # noqa: E402


def check(name: str, condition: bool) -> None:
    print(f"{'PASS' if condition else 'FAIL'}  {name}")
    if not condition:
        raise SystemExit(1)


events: list[dict] = []
_pointer_event(events.append, "approach", "click", 300, 180,
               target="Save", origin="element", start=(120, 90))
check("planned approach is not presented as a dispatched action", not events)
_pointer_event(events.append, "landed", "click", 300, 180,
               target="Save", origin="element", start=(120, 90))
check("verified movement emits a delivered move with start coordinates",
      events[-1] == {"phase": "move", "delivered": True, "x": 300, "y": 180,
                     "label": "Save", "origin": "element", "button": "",
                     "from_x": 120, "from_y": 90})
_pointer_event(events.append, "dispatched", "double_click", 300, 180,
               target="Save", origin="element")
check("click telemetry is emitted only after dispatch",
      events[-1]["phase"] == "double_click" and events[-1]["delivered"] is True)
count = len(events)
_pointer_event(events.append, "failed", "click", 300, 180,
               target="Save", origin="element")
check("failed input is not marked as delivered", len(events) == count)

position = [10, 10]


@contextmanager
def fake_owner_lease(**_kwargs):
    """Keep this fully mocked click out of the real desktop lease."""
    yield lambda: None

def fake_move(x, y, duration=0):
    position[:] = [int(x), int(y)]

with patch.object(screenact, "available", return_value=(True, "")), \
     patch.object(screenact, "_resolve", return_value=(Point(300, 180, "element", "Save"), None)), \
     patch.object(screenact, "_aim_warnings", return_value=[]), \
     patch.object(screenact, "_lands_on_self", return_value=False), \
     patch.object(screenact, "_hold_keys", return_value=[]), \
     patch.object(screenact, "_release_keys", return_value=None), \
     patch.object(screenact, "HOVER_S", 0), \
     patch.object(screenact, "AFTER_CLICK_S", 0), \
     patch("core.screenview.ensure_per_monitor_dpi", return_value=None), \
     patch.object(screenact, "pyautogui", SimpleNamespace(
         moveTo=fake_move, click=lambda **_kw: None)), \
     patch.object(screenact, "_mouse_position", side_effect=lambda: tuple(position)), \
     patch("core.native_desktop.owner_lease", side_effect=fake_owner_lease):
    dispatched = []
    act = screenact.click(Point(300, 180, "element", "Save"), observer=dispatched.append)
check("screenact emits only the actual movement and click dispatch",
      act.ok and [e["phase"] for e in dispatched] == ["move", "click"]
      and all(e["delivered"] for e in dispatched))

check("macOS point coordinates map 1:1",
      map_mouse_to_qt_local(500, 300,
          {"left": 0, "top": 0, "width": 1000, "height": 600},
          (0, 0, 1000, 600), platform_name="mac", device_pixel_ratio=2) == (500, 300))
check("Windows 150% physical pixels map to Qt DIPs",
      map_mouse_to_qt_local(750, 450,
          {"left": 0, "top": 0, "width": 1500, "height": 900},
          (0, 0, 1000, 600), platform_name="windows", device_pixel_ratio=1.5) == (500, 300))
check("points outside a display are refused",
      map_mouse_to_qt_local(1600, 450,
          {"left": 0, "top": 0, "width": 1500, "height": 900},
          (0, 0, 1000, 600), platform_name="windows", device_pixel_ratio=1.5) is None)

app = QApplication.instance() or QApplication([])
overlay = GhostCursorOverlay()
overlay.observe_dispatched({"phase": "click", "x": 20, "y": 20, "delivered": False})
app.processEvents()
check("passive overlay ignores undelivered actions", not overlay.isVisible())
with patch.object(overlay, "_display_mapping", return_value=(app.primaryScreen(), (20, 20))):
    overlay.observe_dispatched({"phase": "type", "x": 20, "y": 20, "delivered": True,
                                "label": "never paint inserted text"})
    app.processEvents()
    check("typing visual appears without echoing its contents",
          overlay.isVisible() and overlay._label == "Typing" and overlay._frame_timer.isActive())
    overlay.observe_dispatched({"phase": "clear"})
    app.processEvents()
    check("cancellation hides the overlay and stops its timer",
          not overlay.isVisible() and not overlay._frame_timer.isActive() and overlay._position is None)
overlay.close()
print("Pointer observer checks complete; no native input was sent.")
