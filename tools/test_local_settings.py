import unittest
from types import SimpleNamespace
from unittest.mock import Mock

from core import local_settings
from core.computer_intent import is_local_brightness_lookup
from core.screenview import Element, View


class LocalBrightnessLookupTests(unittest.TestCase):
    def test_brightness_location_request_is_recognized(self):
        self.assertTrue(is_local_brightness_lookup(
            "Locate the brightness setting within the System Settings application"))
        self.assertTrue(is_local_brightness_lookup(
            "Can you open System Settings and show me the brightness menu?"))
        self.assertFalse(is_local_brightness_lookup("Increase brightness by 10"))
        self.assertFalse(is_local_brightness_lookup("What is on my screen?"))

    def test_local_ax_lookup_opens_displays_and_finds_slider_without_screenshot(self):
        navigation = Element(1, "button", "Displays", "", 20, 20, 40, 20)
        slider = Element(2, "slider", "Brightness", "", 50, 50, 100, 20)
        before = View(pid=42, source="ax", degraded=False, elements=[navigation])
        after = View(pid=42, source="ax", degraded=False, elements=[slider])
        observe = Mock(side_effect=[before, after])
        click = Mock(return_value=SimpleNamespace(ok=True))
        result = local_settings.locate_brightness(
            pid=42, observe=observe, click=click, check=lambda: None, pause=lambda _d: None)
        self.assertTrue(result.startswith("status=done action=locate_setting"), result)
        self.assertIn("setting=Brightness", result)
        click.assert_called_once_with(navigation)
        self.assertEqual(observe.call_count, 2)

    def test_local_ax_lookup_fails_closed_if_control_is_not_exposed(self):
        view = View(pid=42, source="ax", degraded=False, elements=[])
        result = local_settings.locate_brightness(
            pid=42, observe=lambda: view,
            click=Mock(), check=lambda: None, pause=lambda _d: None,
            timeout=0.5,
        )
        self.assertTrue(result.startswith("status=failed action=locate_setting"), result)


if __name__ == "__main__":
    unittest.main()
