"""An explicitly named app can be observed and AX-pressed without focus theft."""
from __future__ import annotations

import sys
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from PIL import Image

from core import screenact, screenview
from core.computer_use_openai import _capture_frame
from core.screenview import Element


class MacBackgroundComputerUseTests(unittest.TestCase):
    def test_named_app_view_scans_only_the_requested_process(self):
        window = Element(0, "window", "Calculator", "", 300, 351, 230, 408)
        button = Element(1, "button", "7", "", 310, 538, 48, 48, True)
        ax = SimpleNamespace(AXIsProcessTrusted=lambda: True)
        with patch.object(screenview, "_OS", "mac"), \
                patch.dict(sys.modules, {"ApplicationServices": ax}), \
                patch.object(screenview, "_scan_mac", return_value=([window, button], "Calculator")) as scan, \
                patch.object(screenview, "_mac_window_for_pid", return_value=(29265, (300, 351, 230, 408))), \
                patch.object(screenview, "_logical_screen", return_value=(0, 0, 1800, 1169)):
            view = screenview.look_application(73181, "Calculator")
        self.assertEqual(view.pid, 73181)
        self.assertEqual(view.app, "Calculator")
        self.assertEqual(view.window_id, 29265)
        self.assertEqual(view.source, "ax")
        self.assertFalse(view.degraded)
        scan.assert_called_once()
        self.assertEqual(scan.call_args.args[0], 73181)

    def test_background_axpress_revalidates_exact_control_without_foreground_pid(self):
        target = Element(0, "button", "7", "", 310, 538, 48, 48, True)
        node = object()
        ax = SimpleNamespace(
            AXIsProcessTrusted=lambda: True,
            AXUIElementCreateApplication=lambda _pid: node,
            AXUIElementCopyActionNames=lambda _node, _out: (0, ["AXPress"]),
            AXUIElementPerformAction=lambda _node, _action: 0,
        )
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "foreground_pid", return_value=99999), \
                patch.dict(sys.modules, {"ApplicationServices": ax}), \
                patch.object(screenview, "_ax_children", return_value=[]), \
                patch.object(screenview, "_element_from_ax", return_value=(target, "")), \
                patch.object(ax, "AXUIElementPerformAction", return_value=0) as perform:
            ok, detail = screenview.perform_mac_accessibility_action(
                73181, target, allow_background=True)
        self.assertTrue(ok)
        self.assertIn("without moving the system pointer", detail)
        perform.assert_called_once_with(node, "AXPress")

    def test_target_window_capture_never_uses_full_screen_capture(self):
        bounds = {"left": 300, "top": 351, "width": 230, "height": 408,
                  "window_id": 29265, "pid": 73181, "target_window": True}
        with patch.object(screenview, "_OS", "mac"), \
                patch.object(screenview, "capture_mac_window",
                             return_value=(Image.new("RGB", (230, 408)), bounds, 1.0)) as capture, \
                patch.object(screenview, "capture", side_effect=AssertionError("full display captured")):
            frame = _capture_frame(bounds)
        capture.assert_called_once_with(73181, 29265)
        self.assertEqual((frame.width, frame.height), (230, 408))
        self.assertTrue(frame.monitor["target_window"])


if __name__ == "__main__":
    unittest.main()
