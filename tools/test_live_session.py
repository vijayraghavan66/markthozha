"""Tests for Live API connection-rotation timing values."""
from __future__ import annotations

import math
import unittest
from datetime import timedelta
from types import SimpleNamespace

from core.live_session import goaway_wait_seconds


class GoAwayWaitTests(unittest.TestCase):
    def test_accepts_sdk_duration_and_numeric_forms(self):
        self.assertEqual(goaway_wait_seconds(SimpleNamespace(time_left=timedelta(seconds=42))), 42)
        self.assertEqual(goaway_wait_seconds({"time_left": 12.5}), 12.5)
        self.assertEqual(goaway_wait_seconds(SimpleNamespace(
            time_left=SimpleNamespace(seconds=4, nanos=500_000_000))), 4.5)

    def test_bounds_bad_and_extreme_values(self):
        self.assertEqual(goaway_wait_seconds(SimpleNamespace(time_left=None)), 20)
        self.assertEqual(goaway_wait_seconds({"time_left": -3}), 0)
        self.assertEqual(goaway_wait_seconds({"time_left": math.inf}), 20)
        self.assertEqual(goaway_wait_seconds({"time_left": 9_000}), 600)


if __name__ == "__main__":
    unittest.main()
