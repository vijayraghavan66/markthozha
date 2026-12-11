"""Mocked tests for the opt-in OpenAI Responses Computer Use backend."""
from __future__ import annotations

import threading
import unittest
from types import SimpleNamespace
from unittest.mock import patch

from core.computer_use_openai import (
    ComputerUseError,
    OpenAIComputerUse,
    ScreenFrame,
    _dispatch_action,
    _point,
    openai_provider_config,
)


class ComputerUseOpenAITests(unittest.TestCase):
    def test_computer_loop_returns_screenshot_between_action_calls(self):
        frame = ScreenFrame("data:image/png;base64,AA==", 800, 600,
                            {"left": 0, "top": 0, "width": 800, "height": 600}, 1.0)
        requests = []
        dispatched = []

        def request(key, payload, *, timeout):
            self.assertEqual(key, "openai-test-key")
            self.assertLessEqual(timeout, 90)
            requests.append(payload)
            if len(requests) == 1:
                return {"id": "resp_1", "status": "completed", "output": [{
                    "type": "computer_call", "call_id": "call_1", "status": "completed",
                    "actions": [{"type": "click", "x": 120, "y": 90, "button": "left"}],
                }]}
            return {"id": "resp_2", "status": "completed", "output": [], "output_text": "Done."}

        runner = OpenAIComputerUse(
            "openai-test-key", "configured-model", request_fn=request,
            capture_fn=lambda _monitor=None: frame,
            dispatch_fn=lambda action, current, **kw: dispatched.append(action) or "click input dispatched",
        )
        self.assertEqual(runner.run("Open the requested panel."), "Done.")
        self.assertEqual(len(dispatched), 1)
        self.assertEqual(requests[1]["previous_response_id"], "resp_1")
        self.assertEqual(requests[1]["input"][0]["call_id"], "call_1")
        self.assertEqual(requests[1]["input"][0]["output"]["type"], "computer_screenshot")
        self.assertNotIn("openai-test-key", repr(requests))

    def test_pending_safety_checks_refuse_without_dispatch(self):
        frame = ScreenFrame("data:image/png;base64,AA==", 800, 600,
                            {"left": 0, "top": 0, "width": 800, "height": 600}, 1.0)
        calls = []
        runner = OpenAIComputerUse(
            "openai-test-key", "configured-model",
            request_fn=lambda *_args, **_kw: {"id": "resp", "output": [{
                "type": "computer_call", "call_id": "call", "status": "completed",
                "pending_safety_checks": [{"id": "safety_1"}], "actions": [{"type": "click", "x": 1, "y": 1}],
            }]},
            capture_fn=lambda _monitor=None: frame,
            dispatch_fn=lambda *_a, **_kw: calls.append(True),
        )
        with self.assertRaisesRegex(ComputerUseError, "user approval"):
            runner.run("Do a consequential action.")
        self.assertEqual(calls, [])

    def test_cancellation_is_checked_before_network_or_action(self):
        called = []
        cancel = threading.Event()
        cancel.set()
        runner = OpenAIComputerUse(
            "openai-test-key", "configured-model",
            request_fn=lambda *_a, **_kw: called.append("request"),
            capture_fn=lambda _monitor=None: called.append("capture"),
        )
        with self.assertRaisesRegex(ComputerUseError, "cancelled"):
            runner.run("Open a panel", cancel_event=cancel)
        self.assertEqual(called, [])

    def test_openai_provider_config_requires_openai_api_key_and_endpoint(self):
        with patch("memory.config_manager.get_provider_config", return_value={
            "api_key": "private-test-key", "model": "gpt-6.2-sol",
            "base_url": "https://api.openai.com/v1/",
        }):
            key, model = openai_provider_config()
        self.assertEqual(key, "private-test-key")
        self.assertEqual(model, "gpt-6.2-sol")
        with patch("memory.config_manager.get_provider_config", return_value={
            "api_key": "codex-cli-is-not-an-api-key", "model": "gpt-6.2-sol",
            "base_url": "http://127.0.0.1:11434/v1",
        }):
            with self.assertRaisesRegex(ComputerUseError, "official OpenAI API"):
                openai_provider_config()

    def test_mouse_dispatch_uses_screenact_and_never_pyautogui_directly(self):
        frame = ScreenFrame("data:image/png;base64,AA==", 100, 100,
                            {"left": 20, "top": 30, "width": 50, "height": 50}, 2.0)
        observed = {}
        fake_act = SimpleNamespace(ok=True, point=(80, 75))
        with patch("core.screenact.click", return_value=fake_act) as click:
            result = _dispatch_action({"type": "click", "x": 80, "y": 90, "button": "left"},
                                      frame, player=SimpleNamespace(
                                          show_pointer_event=lambda event: observed.update(event)))
        self.assertEqual(result, "click input dispatched.")
        self.assertEqual(click.call_args.args[0].x, 60)
        self.assertEqual(click.call_args.args[0].y, 75)
        self.assertIsNotNone(click.call_args.kwargs["observer"])

    def test_retina_screenshot_coordinates_map_through_monitor_origin_to_points(self):
        frame = ScreenFrame("data:image/png;base64,AA==", 3840, 2160,
                            {"left": 1512, "top": -43,
                             "width": 1920, "height": 1080}, 2.0)
        point = _point({"x": 1000, "y": 1000}, frame)
        self.assertEqual((point.x, point.y), (2012, 457))

    def test_other_inputs_delegate_to_screenact(self):
        frame = ScreenFrame("data:image/png;base64,AA==", 100, 100,
                            {"left": 0, "top": 0, "width": 100, "height": 100}, 1.0)
        ok = SimpleNamespace(ok=True)
        with patch("core.screenact.hover", return_value=ok) as hover:
            self.assertIn("move input", _dispatch_action({"type": "move", "x": 10, "y": 20}, frame))
            hover.assert_called_once()
        with patch("core.screenact.drag", return_value=ok) as drag:
            result = _dispatch_action({"type": "drag", "path":[{"x": 1, "y": 2}, {"x": 20, "y": 30}]}, frame)
            self.assertIn("drag input", result)
            drag.assert_called_once()
        with patch("core.screenact.scroll", return_value=ok) as scroll:
            result = _dispatch_action({"type": "scroll", "x": 30, "y": 40, "scroll_y": -120}, frame)
            self.assertIn("scroll input", result)
            scroll.assert_called_once()
        with patch("core.screenact.press", return_value=ok) as press:
            result = _dispatch_action({"type": "keypress", "keys":["CTRL", "A"]}, frame)
            self.assertIn("keypress input", result)
            press.assert_called_once_with("CTRL+A")
        with patch("core.screenview._OS", "windows"), \
                patch("core.screenview.focused_editable", return_value=True), \
                patch("core.screenview.look", return_value=SimpleNamespace(
                    degraded=False, elements=[SimpleNamespace(focused=True, protected=False)])), \
                patch("core.screenact.type_text", return_value=ok) as type_text:
            result = _dispatch_action({"type": "type", "text":"hello"}, frame)
            self.assertIn("type input", result)
            type_text.assert_called_once_with("hello")

    def test_typing_refuses_uninspectable_and_protected_fields(self):
        frame = ScreenFrame("data:image/png;base64,AA==", 100, 100,
                            {"left": 0, "top": 0, "width": 100, "height": 100}, 1.0)
        with patch("core.screenview.focused_editable", return_value=True), \
                patch("core.screenview.look", return_value=SimpleNamespace(degraded=False, elements=[])):
            with self.assertRaisesRegex(ComputerUseError, "could not be inspected"):
                _dispatch_action({"type": "type", "text": "secret?"}, frame)
        protected = SimpleNamespace(focused=True, protected=True)
        with patch("core.screenview.focused_editable", return_value=True), \
                patch("core.screenview.look", return_value=SimpleNamespace(degraded=False, elements=[protected])):
            with self.assertRaisesRegex(ComputerUseError, "password or protected"):
                _dispatch_action({"type": "type", "text": "secret?"}, frame)

    def test_computer_control_requires_hud_approval_before_api_dispatch(self):
        from actions.computer_control import computer_control
        with patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", return_value="[CONFIRMATION_PENDING]") as request, \
                patch("core.computer_use_openai.run_configured_computer_use",
                      return_value="Completed.") as run:
            result = computer_control({"action": "openai_computer_use", "text": "Open the calendar"})
        self.assertEqual(result, "[CONFIRMATION_PENDING]")
        request.assert_called_once()
        self.assertIn("configured external AI service", request.call_args.kwargs["detail"])
        self.assertIn("Open the calendar", request.call_args.kwargs["detail"])
        run.assert_not_called()



def setUpModule():
    from tools import hermetic
    hermetic.isolate()


def tearDownModule():
    from tools import hermetic
    hermetic.restore()


if __name__ == "__main__":
    unittest.main()
