"""Native pointer placement waits briefly for asynchronous OS cursor updates."""
from __future__ import annotations

import unittest
from unittest.mock import patch

from core import screenact


class PointerLandingTests(unittest.TestCase):
    def test_transient_old_position_is_retried_before_reporting_off_target(self):
        positions = iter([(10, 10), (338, 553), (333, 555)])
        moved = []
        events = []
        with patch.object(screenact, "_off_the_stop", side_effect=lambda x, y: (x, y)), \
                patch("core.screenview.ensure_per_monitor_dpi"), \
                patch.object(screenact.pyautogui, "position", side_effect=lambda: next(positions)), \
                patch.object(screenact.pyautogui, "moveTo", side_effect=lambda *args, **kwargs: moved.append(args)), \
                patch.object(screenact.time, "sleep"):
            screenact._place(333, 555, duration=0, observer=events.append, action="click")
        self.assertEqual(moved, [(333, 555)])
        self.assertEqual([event["phase"] for event in events], ["move"])
        self.assertEqual(events[0]["x"], 333)
        self.assertEqual(events[0]["y"], 555)


if __name__ == "__main__":
    unittest.main()
