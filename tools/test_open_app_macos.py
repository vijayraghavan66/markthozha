"""macOS app launch/focus uses Launch Services without Accessibility input."""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

from actions import open_app


class OpenAppMacOSTests(unittest.TestCase):
    def _setup(self, frontmost_pid):
        candidate = SimpleNamespace(pid=42, label="Calculator", name="Calculator")
        patches = [
            patch.object(open_app, "_SYSTEM", "Darwin"),
            patch.object(open_app, "_startable", return_value=True),
            patch.object(open_app.appidentity, "launcher_name", return_value="Calculator"),
            patch.object(open_app.installed_apps, "find", return_value=None),
            patch.object(open_app.appidentity, "running", return_value=[candidate]),
            patch.object(open_app, "_launch_macos", return_value=True),
            patch.object(open_app.appidentity, "frontmost_pid", return_value=frontmost_pid),
            patch("core.native_desktop.owner_lease",
                  side_effect=AssertionError("opening an app must not require desktop input")),
            patch.object(open_app.appidentity, "focus",
                         side_effect=AssertionError("must not use System Events or AX to open an app")),
        ]
        return patches

    def test_running_app_is_activated_without_accessibility_or_input_lease(self):
        patches = self._setup(42)
        with patches[0], patches[1], patches[2], patches[3], patches[4], \
                patches[5] as launch, patches[6], patches[7], patches[8]:
            result = open_app.open_app({"app_name": "Calculator"})
        self.assertIn("status=done", result)
        launch.assert_called_once_with("Calculator")

    def test_accepted_launch_request_without_frontmost_verification_is_not_claimed_done(self):
        patches = self._setup(99)
        with patches[0], patches[1], patches[2], patches[3], patches[4], \
                patches[5], patches[6], patches[7], patches[8], \
                patch.object(open_app.time, "monotonic", side_effect=[10.0, 12.0]), \
                patch.object(open_app.time, "sleep", return_value=None):
            result = open_app.open_app({"app_name": "Calculator"})
        self.assertIn("status=unverified", result)
        self.assertIn("foreground process could not be verified", result)
        self.assertNotIn("Accessibility permission", result)


if __name__ == "__main__":
    unittest.main()
