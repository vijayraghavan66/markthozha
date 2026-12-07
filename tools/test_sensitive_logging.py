"""Tool and memory logs never include the contents of user data."""
from __future__ import annotations

import unittest

from main import _tool_log_summary, _tool_result_log_summary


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


if __name__ == "__main__":
    unittest.main()
