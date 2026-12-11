import unittest
from unittest.mock import patch
from memory import config_manager


class FullAccessInputTests(unittest.TestCase):
    def test_full_access_enables_pointer_and_keyboard_fallback(self):
        with patch("core.authorization.full_access_enabled", return_value=True), \
                patch.object(config_manager, "load_api_keys", return_value={}):
            self.assertTrue(config_manager.get_screen_pointer_fallback_enabled())
            self.assertTrue(config_manager.get_keyboard_fallback_enabled())

    def test_other_modes_keep_saved_choice(self):
        with patch("core.authorization.full_access_enabled", return_value=False), \
                patch.object(config_manager, "load_api_keys", return_value={}):
            self.assertFalse(config_manager.get_screen_pointer_fallback_enabled())


if __name__ == "__main__":
    unittest.main()
