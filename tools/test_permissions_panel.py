"""Offscreen permission settings UI and safe defaults."""
from __future__ import annotations

import os
import unittest
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PyQt6.QtWidgets import QApplication  # noqa: E402

from gui.permissions_panel import PermissionsPanel  # noqa: E402


class PermissionsPanelTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])
        if cls.app.platformName() != "offscreen":
            raise unittest.SkipTest("run with QT_QPA_PLATFORM=offscreen")

    def test_trusted_default_explains_os_state_without_changing_it(self):
        with patch("memory.config_manager.load_api_keys", return_value={}), patch(
                "core.platform_support.macos_permissions", return_value={
                    "accessibility": False, "screen_recording": True, "microphone": None
                }):
            panel = PermissionsPanel()
            self.app.processEvents()
            try:
                self.assertEqual(panel._mode.currentData(), "trusted")
                self.assertIn("Accessibility: Not granted", panel._os_permissions.text())
                self.assertIn("Screen Recording: Granted", panel._os_permissions.text())
                self.assertFalse(panel._pointer.isChecked())
                self.assertFalse(panel._keyboard.isChecked())
                self.assertEqual(panel._active_grants.count(), 1)
                self.assertIn("No temporary permissions", panel._active_grants.item(0).text())
            finally:
                panel.close()


if __name__ == "__main__":
    unittest.main()
