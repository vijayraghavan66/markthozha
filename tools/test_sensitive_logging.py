"""Tool and memory logs never include the contents of user data."""
from __future__ import annotations

import unittest
from types import SimpleNamespace

from main import JarvisLive, _tool_log_summary, _tool_result_log_summary


class SensitiveLoggingTests(unittest.TestCase):
    def test_argument_summary_keeps_tool_shape_but_redacts_values(self):
        secret = "not-a-real-password-should-never-appear"
        summary = _tool_log_summary("computer_control", {
            "action": "smart_type", "text": secret, "password": secret,
        })
        self.assertIn("computer_control", summary)
        self.assertIn("text", summary)
        self.assertIn("values redacted", summary)
        self.assertNotIn(secret, summary)

    def test_result_summary_keeps_status_and_size_without_typed_content(self):
        secret = "not-a-real-password-should-never-appear"
        summary = _tool_result_log_summary("computer_control", f"Typed: {secret}")
        self.assertIn("computer_control", summary)
        self.assertIn("status=returned", summary)
        self.assertIn("content redacted", summary)
        self.assertNotIn(secret, summary)

    def test_structured_tool_outcome_logs_only_status(self):
        summary = _tool_result_log_summary(
            "background_tasks", 'status=done action=background_tasks result="private task text"')
        self.assertIn("status=done", summary)
        self.assertNotIn("private task text", summary)

    def test_error_log_and_reply_do_not_repeat_exception_content(self):
        secret = "private-token-like-error-detail"
        live = JarvisLive.__new__(JarvisLive)
        logs = []
        speech = []
        live.ui = SimpleNamespace(write_log=logs.append)
        live.speak = speech.append
        live.speak_error("fetch_page", RuntimeError(secret))
        self.assertEqual(len(logs), 1)
        self.assertNotIn(secret, logs[0])
        self.assertNotIn(secret, speech[0])
        self.assertIn("details redacted", logs[0])


if __name__ == "__main__":
    unittest.main()
