"""The launcher can open the secure provider field without typing a key."""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

import main


class SetupLauncherTests(unittest.TestCase):
    def test_setup_flag_schedules_provider_panel_on_qt_thread(self):
        opened = []
        window = SimpleNamespace(_ready=True, _open_providers=lambda: opened.append(True))
        ui = SimpleNamespace(_win=window)
        scheduled = []

        with patch.object(main.QTimer, "singleShot", side_effect=lambda delay, callback:
                          scheduled.append((delay, callback))):
            self.assertTrue(main._open_provider_setup_if_requested(ui, ["--setup"]))

        self.assertEqual(len(scheduled), 1)
        scheduled[0][1]()
        self.assertEqual(opened, [True])

    def test_setup_flag_leaves_first_run_initialization_overlay_in_control(self):
        window = SimpleNamespace(_ready=False, _open_providers=lambda: self.fail("must not open providers"))
        with patch.object(main.QTimer, "singleShot") as schedule:
            self.assertFalse(main._open_provider_setup_if_requested(
                SimpleNamespace(_win=window), ["--setup"]))
        schedule.assert_not_called()

    def test_normal_launch_does_not_open_provider_panel(self):
        window = SimpleNamespace(_ready=True, _open_providers=lambda: self.fail("unexpected panel"))
        with patch.object(main.QTimer, "singleShot") as schedule:
            self.assertFalse(main._open_provider_setup_if_requested(
                SimpleNamespace(_win=window), []))
        schedule.assert_not_called()


if __name__ == "__main__":
    unittest.main()
