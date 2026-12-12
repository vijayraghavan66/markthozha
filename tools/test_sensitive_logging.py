"""Tool and memory logs never include the contents of user data."""
from __future__ import annotations

import unittest
import contextlib
import io
from types import SimpleNamespace
from unittest.mock import patch

from main import ThozhaLive, _tool_log_summary, _tool_result_log_summary
from actions import computer_control, open_app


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
        live = ThozhaLive.__new__(ThozhaLive)
        logs = []
        speech = []
        live.ui = SimpleNamespace(write_log=logs.append)
        live.speak = speech.append
        live.speak_error("fetch_page", RuntimeError(secret))
        self.assertEqual(len(logs), 1)
        self.assertNotIn(secret, logs[0])
        self.assertNotIn(secret, speech[0])
        self.assertIn("details redacted", logs[0])

    def test_computer_control_action_error_details_are_redacted(self):
        secret = "PRIVATE_COMPUTER_EXCEPTION_SENTINEL"
        output = io.StringIO()
        with patch.object(computer_control, "_screenshot", side_effect=RuntimeError(secret)), \
                contextlib.redirect_stdout(output):
            result = computer_control._computer_control_dispatch({"action": "screenshot"})
        self.assertNotIn(secret, output.getvalue())
        self.assertNotIn(secret, result)
        self.assertIn("error details redacted", result)

    def test_open_app_exception_details_are_redacted(self):
        secret = "PRIVATE_LAUNCH_EXCEPTION_SENTINEL"
        output = io.StringIO()
        spoken = []
        player = SimpleNamespace(request_say=spoken.append, write_log=lambda *_: None)

        def fail_launch(_name):
            raise RuntimeError(secret)

        with patch.object(open_app, "_SYSTEM", "test"), \
                patch.object(open_app, "_LAUNCHERS", {"test": fail_launch}), \
                contextlib.redirect_stdout(output):
            open_app._launch_and_verify(player, "secret app label", "secret app label", set())
        self.assertNotIn(secret, output.getvalue())
        self.assertNotIn(secret, " ".join(spoken))


if __name__ == "__main__":
    unittest.main()
