"""Native pointer placement waits briefly for asynchronous OS cursor updates."""
from __future__ import annotations

import unittest
from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import patch

from core import screenact
from core.screenview import Element


class PointerLandingTests(unittest.TestCase):
    @staticmethod
    @contextmanager
    def _owner_lease(**_kwargs):
        yield lambda: None

    @staticmethod
    def _fake_mouse(position_fn, move_fn=None):
        return SimpleNamespace(position=position_fn, moveTo=move_fn or (lambda *_a, **_k: None),
                               click=lambda **_kw: None)

    def test_transient_old_position_is_retried_before_reporting_off_target(self):
        positions = iter([(10, 10), (338, 553), (333, 555)])
        moved = []
        events = []
        with patch.object(screenact, "_off_the_stop", side_effect=lambda x, y: (x, y)), \
                patch("core.screenview.ensure_per_monitor_dpi"), \
                patch.object(screenact, "pyautogui", self._fake_mouse(
                    lambda: (10, 10), lambda *args, **kwargs: moved.append(args))), \
                patch.object(screenact, "_mouse_position", side_effect=lambda: next(positions)), \
                patch.object(screenact.time, "sleep"):
            screenact._place(333, 555, duration=0, observer=events.append, action="click")
        self.assertEqual(moved, [(333, 555)])
        self.assertEqual([event["phase"] for event in events], ["move"])
        self.assertEqual(events[0]["x"], 333)
        self.assertEqual(events[0]["y"], 555)

    def test_macos_cursor_readback_uses_quartz_global_points(self):
        from types import SimpleNamespace
        quartz = SimpleNamespace(
            CGEventCreate=lambda _source: object(),
            CGEventGetLocation=lambda _event: SimpleNamespace(x=388.4, y=663.6),
        )
        with patch.object(screenact, "_OS", "mac"), \
                patch.dict("sys.modules", {"Quartz": quartz}), \
                patch.object(screenact, "pyautogui", self._fake_mouse(
                    lambda: (_ for _ in ()).throw(AssertionError("wrong coordinate API")))):
            self.assertEqual(screenact._mouse_position(), (388, 664))

    def test_cursor_readback_falls_back_to_pyautogui_when_quartz_unavailable(self):
        from types import SimpleNamespace
        quartz = SimpleNamespace(CGEventCreate=lambda *_a: (_ for _ in ()).throw(RuntimeError()))
        with patch.object(screenact, "_OS", "mac"), \
                patch.dict("sys.modules", {"Quartz": quartz}), \
                patch.object(screenact, "pyautogui", self._fake_mouse(lambda: (30, 40))):
            self.assertEqual(screenact._mouse_position(), (30, 40))

    def test_ax_press_animates_overlay_from_pointer_without_moving_system_cursor(self):
        target = Element(4, "button", "2", "", 364, 640, 48, 48)
        events = []
        with patch.object(screenact, "_OS", "mac"), \
                patch("core.native_desktop.owner_lease", side_effect=self._owner_lease), \
                patch.object(screenact, "available", return_value=(True, "")), \
                patch.object(screenact, "_permitted", return_value=(True, "")), \
                patch("core.screenview.perform_mac_accessibility_action",
                      return_value=(True, "AXPress dispatched")) as native, \
                patch.object(screenact, "_mouse_position", return_value=(100, 200)), \
                patch.object(screenact, "pyautogui", SimpleNamespace(
                    moveTo=lambda *_a, **_k: (_ for _ in ()).throw(AssertionError("pointer move")),
                    click=lambda *_a, **_k: (_ for _ in ()).throw(AssertionError("pointer click")))):
            act = screenact.accessibility_click(target, pid=123, observer=events.append)
        self.assertTrue(act.ok, str(act))
        native.assert_called_once_with(123, target, "AXPress")
        self.assertEqual((act.point[0], act.point[1]), (388, 664))
        self.assertEqual([event["phase"] for event in events], ["click"])
        self.assertEqual((events[0]["x"], events[0]["y"]), (388, 664))
        self.assertEqual((events[0]["from_x"], events[0]["from_y"]), (100, 200))
        self.assertEqual(events[0]["label"], target.label)
        self.assertTrue(events[0]["delivered"])

    def test_failed_ax_press_emits_no_ghost_event(self):
        target = Element(4, "button", "2", "", 364, 640, 48, 48)
        events = []
        with patch.object(screenact, "_OS", "mac"), \
                patch("core.native_desktop.owner_lease", side_effect=self._owner_lease), \
                patch.object(screenact, "available", return_value=(True, "")), \
                patch("core.screenview.perform_mac_accessibility_action",
                      return_value=(False, "control changed")):
            act = screenact.accessibility_click(target, pid=123, observer=events.append)
        self.assertFalse(act.ok)
        self.assertEqual(events, [])

    def test_screenshot_coordinate_pointer_is_off_by_default_and_opt_in(self):
        from core.screenact import Point
        target = Point(400, 300, origin="vision", label="screenshot target")
        with patch("memory.config_manager.get_screen_pointer_fallback_enabled", return_value=False):
            point, refusal = screenact._resolve(target, "click")
        self.assertIsNone(point)
        self.assertIn("Physical Pointer Fallback", refusal.error)
        with patch("memory.config_manager.get_screen_pointer_fallback_enabled", return_value=True), \
                patch.object(screenact, "_on_screen", return_value=True):
            point, refusal = screenact._resolve(target, "click")
        self.assertIsNone(refusal)
        self.assertEqual(point, target)

    def test_screenshot_click_fails_closed_without_moving_the_physical_cursor(self):
        from core.screenact import Point
        mouse = SimpleNamespace(
            moveTo=lambda *_a, **_k: self.fail("physical pointer moved"),
            click=lambda *_a, **_k: self.fail("physical pointer clicked"),
            FAILSAFE_POINTS=[],
        )
        with patch.object(screenact, "available", return_value=(True, "")), \
                patch("core.native_desktop.owner_lease", side_effect=self._owner_lease), \
                patch.object(screenact, "pyautogui", mouse), \
                patch("memory.config_manager.get_screen_pointer_fallback_enabled", return_value=False):
            act = screenact.click(Point(400, 300, origin="vision", label="screenshot target"))
        self.assertFalse(act.ok)
        self.assertIn("Physical Pointer Fallback", act.error)


if __name__ == "__main__":
    unittest.main()
