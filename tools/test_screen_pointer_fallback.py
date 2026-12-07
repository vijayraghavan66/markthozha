"""Screenshot-only physical pointer input is an explicit opt-in."""
from __future__ import annotations

import unittest
from unittest.mock import patch

from memory import config_manager


class ScreenPointerFallbackTests(unittest.TestCase):
    def test_fresh_config_defaults_to_pointer_fallback_off(self):
        with patch.object(config_manager, "load_api_keys", return_value={}):
            self.assertFalse(config_manager.get_screen_pointer_fallback_enabled())

    def test_saved_choice_is_a_boolean_top_level_setting(self):
        with patch.object(config_manager, "_patch_config") as update:
            config_manager.save_screen_pointer_fallback_enabled(True)
        update.assert_called_once_with(screen_pointer_fallback_enabled=True)

    def test_controls_drawer_exposes_the_explicit_setting(self):
        from pathlib import Path
        source = Path("gui/window.py").read_text(encoding="utf-8")
        self.assertIn("SCREENSHOT POINTER FALLBACK", source)
        self.assertIn("_toggle_screen_pointer_fallback", source)


if __name__ == "__main__":
    unittest.main()
