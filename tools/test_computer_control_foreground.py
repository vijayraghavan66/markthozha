"""Explicit app activation is confirmed before planning screen actions."""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

from actions.computer_control import _wait_for_explicit_target_foreground


class ExplicitTargetForegroundTests(unittest.TestCase):
    def test_waits_for_target_pid_to_become_frontmost(self):
        with patch("core.screenview._OS", "windows"), \
                patch("core.screenview.look", side_effect=[
                    SimpleNamespace(pid=111), SimpleNamespace(pid=222)]), \
                patch("core.screenview.foreground_pid", return_value=0), \
                patch("actions.computer_control.appidentity.running",
                      return_value=[SimpleNamespace(pid=222)]), \
                patch("actions.computer_control.time.sleep") as sleep:
            self.assertEqual(_wait_for_explicit_target_foreground("Calculator"), 222)
        sleep.assert_called_once_with(0.05)

    def test_refuses_to_claim_foreground_for_another_app(self):
        with patch("core.screenview._OS", "windows"), \
                patch("core.screenview.look", return_value=SimpleNamespace(pid=333)), \
                patch("core.screenview.foreground_pid", return_value=333), \
                patch("actions.computer_control.appidentity.running",
                      return_value=[SimpleNamespace(pid=222)]):
            self.assertEqual(_wait_for_explicit_target_foreground("Calculator", timeout=0), 0)

    def test_macos_resolves_named_background_app_by_its_own_ax_tree(self):
        target = SimpleNamespace(pid=222, source="ax", degraded=False)
        with patch("core.screenview._OS", "mac"), \
                patch("core.screenview.look_application", return_value=target) as inspect_target, \
                patch("core.screenview.look", side_effect=AssertionError("foreground inspected")), \
                patch("actions.computer_control.appidentity.running",
                      return_value=[SimpleNamespace(pid=222)]):
            self.assertEqual(_wait_for_explicit_target_foreground("Calculator"), 222)
        inspect_target.assert_called_once_with(222, "Calculator", budget_s=0.5)


if __name__ == "__main__":
    unittest.main()
