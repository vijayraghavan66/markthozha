"""Confirmation requests must not overwrite another waiting owner decision."""
from __future__ import annotations

import unittest
from unittest.mock import Mock, patch

from core import confirm


class ConfirmationGateTests(unittest.TestCase):
    def setUp(self):
        # Confirmation outcomes in unit tests must not pollute the owner's
        # persistent Permissions-panel audit history.
        self._decision_patcher = patch.object(confirm, "_record_decision")
        self._decision_patcher.start()
        # Gate behaviour is tested in a gated mode, independent of the owner's
        # live config (which may be full_access).
        self._mode_patcher = patch("core.authorization.full_access_enabled", return_value=False)
        self._mode_patcher.start()
        with confirm._lock:
            confirm._pending = None
        confirm.bind(lambda *_: None, lambda: None, lambda *_: None)

    def tearDown(self):
        with confirm._lock:
            confirm._pending = None
        confirm.bind(None, None, None)
        self._mode_patcher.stop()
        self._decision_patcher.stop()

    def test_full_access_runs_without_showing_a_banner(self):
        show = Mock()
        confirm.bind(show, lambda: None)
        reported = []
        import threading
        done = threading.Event()
        with patch("core.authorization.full_access_enabled", return_value=True):
            text = confirm.request("k", "Restart", "d", lambda: "ran",
                                   report=lambda r: (reported.append(r), done.set()))
        self.assertTrue(done.wait(2))
        self.assertIn("FULL_ACCESS", text)
        self.assertEqual(reported, ["ran"])
        show.assert_not_called()
        self.assertEqual(confirm.pending_title(), "")

    def test_second_request_does_not_replace_or_queue_behind_first(self):
        first_cancel = Mock()
        second_cancel = Mock()
        first = confirm.request("first", "Stop the current service", "test scope",
                                lambda: "stopped", on_cancel=first_cancel)
        second = confirm.request("second", "Share a screenshot", "test scope",
                                 lambda: "sent", on_cancel=second_cancel)
        self.assertIn("CONFIRMATION_PENDING", first)
        self.assertIn("pending confirmation for 'Stop the current service'", second)
        self.assertEqual(confirm.pending_title(), "Stop the current service")
        second_cancel.assert_called_once()
        first_cancel.assert_not_called()
        confirm.resolve(False)
        first_cancel.assert_called_once()
        self.assertEqual(confirm.pending_title(), "")

    def test_expired_pending_confirmation_is_cancelled_before_replacement(self):
        canceled = Mock()
        show = Mock()
        hide = Mock()
        confirm.bind(show, hide)
        old_timeout = confirm.TIMEOUT_SECONDS
        try:
            confirm.TIMEOUT_SECONDS = 0
            confirm.request("old", "Old decision", "scope", lambda: "done",
                            on_cancel=canceled)
            result = confirm.request("new", "New decision", "scope", lambda: "done")
        finally:
            confirm.TIMEOUT_SECONDS = old_timeout
        canceled.assert_called_once()
        self.assertIn("CONFIRMATION_PENDING", result)
        self.assertEqual(confirm.pending_title(), "New decision")
        self.assertEqual(hide.call_count, 1)
        confirm.resolve(False)


if __name__ == "__main__":
    unittest.main()
