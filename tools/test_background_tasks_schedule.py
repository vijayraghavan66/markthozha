"""Immediate task requests should not be rejected as malformed schedules."""
from __future__ import annotations

import unittest

from actions.background_tasks import _when


class BackgroundTaskScheduleTests(unittest.TestCase):
    def test_immediate_phrasings_are_due_now(self):
        for value in ("now", "NOW", "immediately", "asap", "right away"):
            with self.subTest(value=value):
                self.assertEqual(_when(value), 0.0)

    def test_empty_schedule_remains_immediate(self):
        self.assertEqual(_when(""), 0.0)

    def test_invalid_schedule_is_still_rejected(self):
        with self.assertRaisesRegex(ValueError, "YYYY-MM-DD HH:MM"):
            _when("tomorrow morning")


if __name__ == "__main__":
    unittest.main()
