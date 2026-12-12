"""External screen transfer is impossible until a human confirms on the HUD."""
from __future__ import annotations

import unittest
from unittest.mock import AsyncMock
from types import SimpleNamespace
from unittest.mock import patch

import main


class ScreenTransferConsentTests(unittest.TestCase):
    def test_screen_process_returns_hud_confirmation_before_capture(self):
        live = main.ThozhaLive.__new__(main.ThozhaLive)
        live._vision_busy = False
        live._vision_last_time = 0.0
        live._loop = SimpleNamespace(is_closed=lambda: False)
        live.session = object()
        live.ui = SimpleNamespace(muted=False, set_state=lambda *_: None,
                                  write_log=lambda *_: None)
        live._action_registry = SimpleNamespace(scheduling=lambda _name: None)
        live._plugin_registry = SimpleNamespace(scheduling=lambda _name: None)
        live._live_nonblocking_tools = set()
        pending = {}

        def request(**kwargs):
            pending.update(kwargs)
            return "status=ask action=screen_process reason=human_confirmation_required"

        with patch.object(main.confirm_gate, "pending_title", return_value=""), \
             patch.object(main.confirm_gate, "request", side_effect=request), \
             patch("main._capture_screen", side_effect=AssertionError("captured before consent")), \
             patch("main._capture_camera", side_effect=AssertionError("captured before consent")):
            response = __import__("asyncio").run(live._execute_tool(SimpleNamespace(
                id="screen-call-1", name="screen_process",
                args={"angle": "screen", "text": "Read the current page"})))

        self.assertEqual(response.response["result"],
                         "status=ask action=screen_process reason=human_confirmation_required")
        self.assertIn("send it to Google Gemini", pending["detail"])
        self.assertIn("Read the current page", pending["detail"])
        self.assertFalse(live._vision_busy)

    def test_gemini_session_grant_passes_its_exact_scope_to_capture(self):
        import asyncio

        live = main.ThozhaLive.__new__(main.ThozhaLive)
        live._vision_busy = False
        live._vision_last_time = 0.0
        live.session = object()
        live.ui = SimpleNamespace(muted=False, set_state=lambda *_: None,
                                  write_log=lambda *_: None)
        live._action_registry = SimpleNamespace(scheduling=lambda _name: None)
        live._plugin_registry = SimpleNamespace(scheduling=lambda _name: None)
        live._live_nonblocking_tools = set()
        scope = {"provider": "gemini_live", "purpose": "screen_process", "app": "screen"}
        capture = AsyncMock(return_value="status=done action=screen_process")
        live._capture_and_send_approved_vision = capture

        with patch("core.authorization.has_session_grant", return_value=True), \
             patch("core.authorization.screen_share_scope", return_value=scope), \
             patch("core.authorization.record_decision"):
            response = asyncio.run(live._execute_tool(SimpleNamespace(
                id="screen-call-session", name="screen_process",
                args={"angle": "screen", "text": "Read this page"})))

        self.assertEqual(response.response["result"],
                         "status=done action=screen_process")
        capture.assert_awaited_once_with(
            {"angle": "screen", "text": "Read this page"}, live.session,
            authorization_scope=scope)

    def test_no_bound_confirmation_interface_fails_closed(self):
        live = main.ThozhaLive.__new__(main.ThozhaLive)
        live._loop = SimpleNamespace(is_closed=lambda: False)
        live.session = object()
        live.ui = SimpleNamespace(write_log=lambda *_args: None)
        with patch.object(main.confirm_gate, "pending_title", return_value=""), \
             patch.object(main.confirm_gate, "_show_cb", None):
            result = live._request_screen_transfer_confirmation({"text": "Inspect screen"})
        self.assertIn("not available", result)
        self.assertIn("not done", result)

    def test_missing_live_session_does_not_create_a_confirmation(self):
        live = main.ThozhaLive.__new__(main.ThozhaLive)
        live._loop = None
        live.session = None
        with patch.object(main.confirm_gate, "pending_title", return_value=""), \
             patch.object(main.confirm_gate, "request") as request, \
             patch("main._capture_screen", side_effect=AssertionError("captured without a session")):
            result = live._request_screen_transfer_confirmation({"text": "Inspect screen"})
        self.assertIn("session is unavailable", result)
        request.assert_not_called()

    def test_camera_approval_names_the_camera_as_the_source(self):
        live = main.ThozhaLive.__new__(main.ThozhaLive)
        live._loop = SimpleNamespace(is_closed=lambda: False)
        live.session = object()
        pending = {}
        with patch.object(main.confirm_gate, "pending_title", return_value=""), \
             patch.object(main.confirm_gate, "request",
                          side_effect=lambda **kwargs: pending.update(kwargs) or "ask"):
            result = live._request_screen_transfer_confirmation(
                {"angle": "camera", "text": "Describe the view"})
        self.assertEqual(result, "ask")
        self.assertEqual(pending["title"], "Share one camera frame with Gemini")
        self.assertIn("camera frame", pending["detail"])



def setUpModule():
    from tools import hermetic
    hermetic.isolate()


def tearDownModule():
    from tools import hermetic
    hermetic.restore()


if __name__ == "__main__":
    unittest.main()
