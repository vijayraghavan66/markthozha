"""Tests for Live API connection-rotation timing values."""
from __future__ import annotations

import math
import unittest
from datetime import timedelta
from types import SimpleNamespace

from core.live_session import contains_assistant_output, goaway_wait_seconds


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


class AssistantOutputClassificationTests(unittest.TestCase):
    def test_input_transcription_and_metadata_do_not_clear_reply_watchdog(self):
        input_only = SimpleNamespace(
            data=b"",
            server_content=SimpleNamespace(
                input_transcription=SimpleNamespace(text="hi"),
                output_transcription=None,
            ),
            tool_call=None,
        )
        self.assertFalse(contains_assistant_output(input_only))
        self.assertFalse(contains_assistant_output(SimpleNamespace(
            data=b"", server_content=None, tool_call=None)))

    def test_audio_transcript_or_tool_call_satisfies_reply_watchdog(self):
        self.assertTrue(contains_assistant_output(SimpleNamespace(
            data=b"audio", server_content=None, tool_call=None)))
        self.assertTrue(contains_assistant_output(SimpleNamespace(
            data=b"", server_content=SimpleNamespace(
                output_transcription=SimpleNamespace(text="hello")), tool_call=None)))
        self.assertTrue(contains_assistant_output(SimpleNamespace(
            data=b"", server_content=None,
            tool_call=SimpleNamespace(function_calls=[object()]))))


if __name__ == "__main__":
    unittest.main()
