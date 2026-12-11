"""Assistant self-exclusion + island visual invariants."""
import unittest
from unittest import mock
from core import screenact


class SelfYield(unittest.TestCase):
    def tearDown(self):
        screenact._YIELD_HOOK = None

    def test_free_point_needs_no_yield(self):
        with mock.patch.object(screenact, "_lands_on_self", return_value=False):
            self.assertTrue(screenact._yield_if_covered(5, 5))

    def test_covered_without_hook_refuses(self):
        with mock.patch.object(screenact, "_lands_on_self", return_value=True):
            self.assertFalse(screenact._yield_if_covered(5, 5))

    def test_covered_hook_clears_then_restore_called(self):
        calls = []
        screenact.set_self_yield(lambda: calls.append("hide"), lambda: calls.append("show"))
        seq = iter([True, False])
        with mock.patch.object(screenact, "_lands_on_self", side_effect=lambda *a: next(seq)):
            self.assertTrue(screenact._yield_if_covered(5, 5))
        screenact._restore_self()
        self.assertEqual(calls, ["hide", "show"])

    def test_still_covered_after_hide_restores_and_refuses(self):
        calls = []
        screenact.set_self_yield(lambda: calls.append("hide"), lambda: calls.append("show"))
        with mock.patch.object(screenact, "_lands_on_self", return_value=True):
            self.assertFalse(screenact._yield_if_covered(5, 5))
        self.assertEqual(calls, ["hide", "show"])


if __name__ == "__main__":
    unittest.main()
