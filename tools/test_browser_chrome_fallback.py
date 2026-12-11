"""Browser-chrome controls (infobars, toolbar) are outside the page DOM.

smart_click must fall back to the window's Accessibility tree when the page
lookup fails (or JS is disabled), and must never report success it did not get.
"""
import unittest
from unittest import mock

from actions import browser_control as bc
from core import outcome


class FakeRB:
    def __init__(self, result):
        self.result = result
    def click(self, desc, name):
        return self.result
    def app_name(self, name):
        return "Google Chrome"


class ChromeFallback(unittest.TestCase):
    def test_page_miss_falls_back_to_accessibility(self):
        rb = FakeRB(outcome.failed("browser_control", "nothing on the page matches"))
        ok = outcome.done("desktop_agent", activated="Cancel")
        with mock.patch.object(bc, "_accessibility_click_in_browser", return_value=ok) as fb:
            r = bc._real_browser_action(rb, "smart_click", {"description": "Cancel"}, "chrome", None)
        fb.assert_called_once()
        self.assertEqual(r, ok)

    def test_js_disabled_falls_back(self):
        rb = FakeRB(outcome.failed("browser_control", "enable JS", needs_user_setting=True))
        ok = outcome.done("desktop_agent", activated="Cancel")
        with mock.patch.object(bc, "_accessibility_click_in_browser", return_value=ok):
            self.assertEqual(bc._real_browser_action(rb, "click", {"text": "Cancel"}, "chrome", None), ok)

    def test_both_fail_reports_original_failure(self):
        orig = outcome.failed("browser_control", "nothing on the page matches")
        rb = FakeRB(orig)
        with mock.patch.object(bc, "_accessibility_click_in_browser",
                               return_value=outcome.failed("desktop_agent", "no match")):
            r = bc._real_browser_action(rb, "smart_click", {"description": "Cancel"}, "chrome", None)
        self.assertTrue(outcome.is_problem(r))

    def test_page_success_skips_fallback(self):
        ok = outcome.done("browser_control", clicked="Sign in")
        with mock.patch.object(bc, "_accessibility_click_in_browser") as fb:
            self.assertEqual(bc._real_browser_action(FakeRB(ok), "smart_click",
                                                     {"description": "Sign in"}, "chrome", None), ok)
        fb.assert_not_called()


if __name__ == "__main__":
    unittest.main()
