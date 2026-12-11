"""Native desktop ownership, explicit transfer consent, and input redaction."""
from __future__ import annotations

import contextlib
import io
import sys
import threading
import unittest
from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import patch

from actions.computer_control import computer_control
from core import native_desktop as nd
from core.lazyimport import LazyModule


class DesktopLeaseTests(unittest.TestCase):
    def test_second_owner_is_refused_without_waiting(self):
        entered = threading.Event()
        release = threading.Event()

        def first():
            with nd.owner_lease(verify_context=False):
                entered.set()
                release.wait(1)

        worker = threading.Thread(target=first)
        worker.start()
        self.assertTrue(entered.wait(1))
        try:
            with self.assertRaisesRegex(Exception, "Another desktop-control request"):
                with nd.owner_lease(verify_context=False):
                    pass
        finally:
            release.set()
            worker.join(1)

    def test_hid_change_cancels_before_next_dispatch(self):
        samples = iter(((0,) * 10, (0,) * 9 + (1,)))
        with patch.object(nd.sys, "platform", "darwin"), \
                patch.object(nd, "require_desktop"), \
                patch("core.desktop_session.hardware_activity", side_effect=lambda: next(samples)):
            with self.assertRaisesRegex(Exception, "Human keyboard or pointer activity"):
                with nd.owner_lease(timeout=2) as check:
                    check()

    def test_nested_lease_inherits_cancellation_from_parent(self):
        cancelled = threading.Event()
        with patch.object(nd.sys, "platform", "linux"):
            with self.assertRaisesRegex(Exception, "cancelled"):
                with nd.owner_lease(cancel_event=cancelled) as outer:
                    with nd.owner_lease() as nested:
                        self.assertIs(nested, outer)
                        cancelled.set()
                        nested()

    def test_lazy_pyautogui_calls_checkpoint_inside_the_lease(self):
        proxy = LazyModule("pyautogui")
        called = []
        object.__setattr__(proxy, "_module", SimpleNamespace(press=lambda key: called.append(key)))
        with patch("core.native_desktop.checkpoint") as checkpoint:
            proxy.press("enter")
        checkpoint.assert_called_once_with()
        self.assertEqual(called, ["enter"])

    def test_legacy_settings_action_runs_while_owner_is_held(self):
        from actions import computer_settings
        with patch.object(nd.sys, "platform", "linux"), \
                patch.object(computer_settings, "_PYAUTOGUI", True), \
                patch.object(computer_settings, "_computer_settings_dispatch",
                             side_effect=lambda *_args, **_kw: "dispatched" if nd._owner._is_owned() else "unlocked"):
            result = computer_settings.computer_settings({"action": "type_text", "value": "hello"})
        self.assertEqual(result, "dispatched")

    def test_window_control_mutation_runs_while_owner_is_held(self):
        from actions import window_control
        with patch.object(nd.sys, "platform", "linux"), \
                patch.object(window_control, "_window_control_dispatch",
                             side_effect=lambda *_args, **_kw: "dispatched" if nd._owner._is_owned() else "unlocked"):
            result = window_control.window_control({"action": "focus", "app": "Notes"})
        self.assertEqual(result, "dispatched")

    def test_direct_screenact_call_acquires_the_shared_owner(self):
        from core import screenact
        entered = []

        @contextmanager
        def lease(**_kwargs):
            entered.append(True)
            yield lambda: None

        with patch("core.native_desktop.owner_lease", side_effect=lease), \
                patch("core.screenact.available", return_value=(False, "test refusal")):
            result = screenact.click(screenact.Point(20, 20, "vision"))
        self.assertFalse(result.ok)
        self.assertEqual(entered, [True])

    def test_send_message_worker_retains_owner_across_its_workflow(self):
        from actions import send_message
        with patch.object(nd.sys, "platform", "linux"), \
                patch.object(send_message, "_send_and_report_impl",
                             side_effect=lambda *_args: "owned" if nd._owner._is_owned() else "unlocked"):
            send_message._send_and_report(None, "test", "recipient", "safe text")

    def test_game_installer_input_retains_owner_and_failsafe(self):
        from actions import game_updater
        class Win:
            title = "Steam Install"
            width = 900
            height = 600
            left = 20
            top = 30
            visible = True
            def activate(self):
                pass

        input_calls = []
        fake_mouse = SimpleNamespace(FAILSAFE=False)
        fake_mouse.click = lambda *_args: input_calls.append(("click", nd._owner._is_owned()))
        fake_mouse.typewrite = lambda *_args, **_kw: input_calls.append(("type", nd._owner._is_owned()))
        with patch.object(nd.sys, "platform", "linux"), \
                patch.dict(sys.modules, pyautogui=fake_mouse,
                           pygetwindow=SimpleNamespace(getAllWindows=lambda: [Win()])), \
                patch.object(game_updater.time, "sleep", return_value=None):
            game_updater._handle_install_dialog_pyautogui("sample", {"letter": "D"})
        self.assertTrue(fake_mouse.FAILSAFE)
        self.assertEqual(input_calls, [("click", True), ("type", True), ("click", True)])


class TransferConsentTests(unittest.TestCase):
    def test_local_calculator_reports_safe_accessibility_failure_reason(self):
        from core.computer_use_openai import ComputerUseError

        player = SimpleNamespace(on_interrupt=lambda: None,
                                 run_tool=lambda *_args: "status=done action=open_app verified=true")
        with patch.object(nd.sys, "platform", "darwin"), \
                patch("core.screenview._OS", "mac"), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.calculator_ax.execute",
                      side_effect=__import__("core.calculator_ax", fromlist=["x"]).CalculatorError(
                          "Calculator opened, but Accessibility is unavailable; no button was pressed.")):
            result = computer_control({
                "action": "computer_use", "target_app": "Calculator",
                "text": "Calculate 27 * 13"}, player=player)

        self.assertIn("status=failed", result)
        self.assertIn("Accessibility is unavailable", result)
        self.assertIn("no button was pressed", result)

    def test_visual_task_waits_for_hud_approval_before_any_capture(self):
        request = {}
        player = SimpleNamespace(request_say=lambda _msg: None,
                                 write_log=lambda _msg: None)

        def pending(**kwargs):
            request.update(kwargs)
            return "[CONFIRMATION_PENDING]"

        with patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=pending), \
                patch("actions.computer_control._screen_find",
                      side_effect=AssertionError("capture before consent")):
            result = computer_control({"action": "screen_find", "description": "button"}, player=player)
        self.assertIn("CONFIRMATION_PENDING", result)
        self.assertIn("screen or Accessibility context", request["detail"])
        self.assertTrue(callable(request["run"]))

    def test_local_calculator_ax_does_not_request_external_transfer_consent(self):
        player = SimpleNamespace(on_interrupt=lambda: None,
                                 run_tool=lambda *_args: "status=done action=open_app verified=true")
        with patch.object(nd.sys, "platform", "darwin"), \
                patch("core.screenview._OS", "mac"), \
                patch("core.confirm.pending_title", return_value="") as pending, \
                patch("core.confirm.request", side_effect=AssertionError("local AX is not external")), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.calculator_ax.execute", return_value="351") as run, \
                patch("core.codex_computer_use.run_codex_cli_computer_use",
                      side_effect=AssertionError("local Calculator must not use Codex")):
            result = computer_control({
                "action": "computer_use", "target_app": "Calculator",
                "text": "Calculate 27 × 13",
            }, player=player)
        self.assertIn("351", result)
        pending.assert_not_called()
        run.assert_called_once()

    def test_open_calculator_phrase_uses_local_ax_without_pointer_consent(self):
        player = SimpleNamespace(on_interrupt=lambda: None,
                                 run_tool=lambda *_args: "status=done action=open_app verified=true")
        with patch.object(nd.sys, "platform", "darwin"), \
                patch("core.screenview._OS", "mac"), \
                patch("core.confirm.pending_title", return_value="") as pending, \
                patch("core.confirm.request", side_effect=AssertionError("local AX is not external")), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.calculator_ax.execute", return_value="351") as run, \
                patch("core.codex_computer_use.run_codex_cli_computer_use",
                      side_effect=AssertionError("local Calculator must not use Codex")):
            result = computer_control({
                "action": "computer_use",
                "text": "Open Calculator and calculate 27 * 13",
            }, player=player)
        self.assertIn("351", result)
        pending.assert_not_called()
        run.assert_called_once()
        self.assertEqual((run.call_args.args[0].left, run.call_args.args[0].right), ("27", "13"))
        self.assertEqual(run.call_args.kwargs["pid"], 42)

    def test_calculator_followup_uses_local_ax_when_calculator_is_frontmost(self):
        player = SimpleNamespace(on_interrupt=lambda: None,
                                 run_tool=lambda *_args: "status=done action=open_app verified=true")
        with patch.object(nd.sys, "platform", "darwin"), \
                patch("core.screenview._OS", "mac"), \
                patch("core.authorization.frontmost_app_name", return_value="Calculator"), \
                patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=AssertionError(
                    "a follow-up calculation in Calculator needs no screenshot consent")), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.calculator_ax.execute", return_value="351") as run, \
                patch("core.codex_computer_use.run_codex_cli_computer_use",
                      side_effect=AssertionError("local Calculator must not use Codex")):
            result = computer_control({
                "action": "computer_use", "text": "Calculate 27 times 13",
            }, player=player)

        self.assertIn("351", result)
        run.assert_called_once()
        self.assertEqual(run.call_args.kwargs["pid"], 42)

    def test_openai_route_still_uses_local_calculator_without_screen_consent(self):
        player = SimpleNamespace(on_interrupt=lambda: None,
                                 run_tool=lambda *_args: "status=done action=open_app verified=true")
        with patch.object(nd.sys, "platform", "darwin"), \
                patch("core.screenview._OS", "mac"), \
                patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=AssertionError("no screenshot is needed")), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.calculator_ax.execute", return_value="351") as run, \
                patch("core.codex_computer_use.run_codex_cli_computer_use",
                      side_effect=AssertionError("local Calculator must not use Codex")), \
                patch("core.computer_use_openai.run_configured_computer_use",
                      side_effect=AssertionError("the local Calculator request must not use this API")):
            result = computer_control({
                "action": "openai_computer_use",
                "text": "Open Calculator and calculate 27 * 13",
            }, player=player)

        self.assertIn("351", result)
        run.assert_called_once()
        self.assertEqual(run.call_args.kwargs["pid"], 42)

    def test_calculator_launch_is_not_misreported_when_ax_control_is_unavailable(self):
        player = SimpleNamespace(on_interrupt=lambda: None,
                                 run_tool=lambda *_args: "status=done action=open_app verified=true")
        with patch.object(nd.sys, "platform", "darwin"), \
                patch("core.screenview._OS", "mac"), \
                patch("core.confirm.request", side_effect=AssertionError("local Calculator should not share a screenshot")), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=0), \
                patch("core.platform_support.macos_permissions", return_value={"accessibility": False}), \
                patch("core.calculator_ax.execute") as run:
            result = computer_control({
                "action": "computer_use", "text": "Open Calculator and calculate 27 * 13"},
                player=player)
        self.assertIn("Calculator was opened", result)
        self.assertIn("Accessibility permission is not available", result)
        self.assertIn("No Calculator control was pressed", result)
        run.assert_not_called()

    def test_screen_debug_waits_for_explicit_approval_before_capture(self):
        from actions.code_helper import code_helper
        request = {}
        player = SimpleNamespace(request_say=lambda _msg: None)
        with patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=lambda **kwargs: request.update(kwargs) or "pending"), \
                patch("actions.code_helper._screen_debug_action",
                      side_effect=AssertionError("screenshot captured before consent")):
            result = code_helper({"action": "screen_debug", "description": "inspect error"}, player=player)
        self.assertEqual(result, "pending")
        self.assertIn("send it to Gemini", request["detail"])
        self.assertTrue(callable(request["run"]))

    def test_every_external_computer_route_is_idle_until_consent(self):
        player = SimpleNamespace(request_say=lambda _msg: None, write_log=lambda _msg: None)
        routes = [
            {"action": "computer_use", "text": "inspect the screen"},
            {"action": "openai_computer_use", "text": "inspect the screen"},
            {"action": "screen_find", "description": "button"},
            {"action": "screen_click", "description": "button"},
        ]
        for params in routes:
            with self.subTest(action=params["action"]):
                with patch("core.confirm.pending_title", return_value=""), \
                        patch("core.confirm.request", return_value="pending"), \
                        patch("core.codex_computer_use.run_codex_cli_computer_use",
                              side_effect=AssertionError("Codex before consent")), \
                        patch("core.computer_use_openai.run_configured_computer_use",
                              side_effect=AssertionError("Responses before consent")), \
                        patch("actions.computer_control._screen_find",
                              side_effect=AssertionError("screen_find before consent")), \
                        patch("actions.computer_control._click",
                              side_effect=AssertionError("click before consent")):
                    self.assertEqual(computer_control(params, player=player), "pending")

    def test_approved_external_routes_hold_owner_and_honor_interrupt(self):
        routes = [
            {"action": "computer_use", "text": "inspect the screen"},
            {"action": "openai_computer_use", "text": "inspect the screen"},
            {"action": "screen_find", "description": "button"},
            {"action": "screen_click", "description": "button"},
        ]
        for params in routes:
            with self.subTest(action=params["action"]):
                calls = []
                player = SimpleNamespace(on_interrupt=lambda: calls.append("original"),
                                         request_say=lambda _msg: None,
                                         write_log=lambda _msg: None)

                def accepted(**kwargs):
                    try:
                        calls.append(kwargs["run"]())
                    except Exception as exc:
                        calls.append(str(exc))
                    return "pending"

                def dispatch(*_args, **kwargs):
                    self.assertTrue(nd._owner._is_owned())
                    event = kwargs.get("cancel_event")
                    if event is not None:
                        player.on_interrupt()
                        self.assertTrue(event.is_set())
                    return "dispatched"

                class Runner:
                    max_total_seconds = 60.0
                    def run(self, _goal, *, player, cancel_event, owner_check, **_kwargs):
                        self.assert_owned()
                        player.on_interrupt()
                        if not cancel_event.is_set():
                            raise AssertionError("the Codex cancellation event was not set")
                        owner_check()
                    @staticmethod
                    def assert_owned():
                        if not nd._owner._is_owned():
                            raise AssertionError("Codex did not retain the native owner")

                patches = [
                    patch.object(nd.sys, "platform", "linux"),
                    patch("core.confirm.pending_title", return_value=""),
                    patch("core.confirm.request", side_effect=accepted),
                    patch("core.codex_computer_use.CodexCLIComputerUse", Runner),
                    patch("core.computer_use_openai.run_configured_computer_use", side_effect=dispatch),
                    patch("actions.computer_control._screen_find", side_effect=lambda *_a: (
                        self.assertTrue(nd._owner._is_owned()), player.on_interrupt(), (4, 5)
                    )[-1]),
                    patch("actions.computer_control._click", side_effect=lambda **_kw: (
                        self.assertTrue(nd._owner._is_owned()), nd.checkpoint(), calls.append("click")
                    )),
                    patch("actions.computer_control.time.sleep", return_value=None),
                ]
                with contextlib.ExitStack() as stack:
                    for item in patches:
                        stack.enter_context(item)
                    computer_control(params, player=player)
                if params["action"] == "screen_click":
                    self.assertNotIn("click", calls)
                self.assertIn("original", calls)

    def test_approved_external_routes_dispatch_under_owner(self):
        class Runner:
            max_total_seconds = 60.0
            def run(self, _goal, *, owner_check, **_kwargs):
                if not nd._owner._is_owned():
                    raise AssertionError("Codex dispatch did not own desktop")
                owner_check()
                return "Codex complete"

        player = SimpleNamespace(request_say=lambda _msg: None, write_log=lambda _msg: None)
        calls = []

        def accept(**kwargs):
            return kwargs["run"]()

        def external_dispatch(*_args, **_kwargs):
            if not nd._owner._is_owned():
                raise AssertionError("external computer-use dispatch was unlocked")
            calls.append("openai")
            return "OpenAI complete"

        def click(**_kwargs):
            if not nd._owner._is_owned():
                raise AssertionError("screen click dispatch was unlocked")
            calls.append("click")
            return "click done"

        with patch.object(nd.sys, "platform", "linux"), \
                patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=accept), \
                patch("core.codex_computer_use.CodexCLIComputerUse", Runner), \
                patch("core.computer_use_openai.run_configured_computer_use",
                      side_effect=external_dispatch), \
                patch("actions.computer_control._screen_find", return_value=(4, 5)), \
                patch("actions.computer_control._click", side_effect=click), \
                patch("actions.computer_control.time.sleep", return_value=None):
            self.assertEqual(computer_control({"action": "computer_use", "text": "inspect"}, player=player),
                             "Codex complete")
            self.assertEqual(computer_control({"action": "openai_computer_use", "text": "inspect"}, player=player),
                             "OpenAI complete")
            self.assertEqual(computer_control({"action": "screen_find", "description": "button"}, player=player),
                             "4,5")
            self.assertIn("Screen click for 'button': click done",
                          computer_control({"action": "screen_click", "description": "button"}, player=player))
        self.assertEqual(calls, ["openai", "click"])

    def test_accepted_screen_find_runs_only_from_confirmation_callback(self):
        player = SimpleNamespace(request_say=lambda _msg: None,
                                 write_log=lambda _msg: None)
        observed = []

        def accept(**kwargs):
            observed.append(kwargs["run"]())
            return "[CONFIRMATION_PENDING]"

        with patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=accept), \
                patch("actions.computer_control._screen_find", return_value=(8, 9)) as find, \
                patch.object(nd.sys, "platform", "linux"):
            computer_control({"action": "screen_find", "description": "button"}, player=player)
        find.assert_called_once_with("button")
        self.assertEqual(observed, ["8,9"])


class InputRedactionTests(unittest.TestCase):
    def test_type_prefers_focused_ax_text_without_keyboard_fallback(self):
        player = SimpleNamespace(show_pointer_event=lambda *_args: None)
        with patch.object(nd.sys, "platform", "linux"), \
                patch("actions.computer_control._get_os", return_value="mac"), \
                patch("actions.computer_control._keyboard_fallback_enabled", return_value=False), \
                patch("core.screenview.look", return_value=SimpleNamespace(
                    pid=4242, source="ax", degraded=False)), \
                patch("core.screenact.accessibility_type_text",
                      return_value=SimpleNamespace(ok=True, error="")) as ax_type, \
                patch("core.screenact.type_text",
                      side_effect=AssertionError("keyboard fallback must remain off")):
            result = computer_control({"action": "type", "text": "Harmless sample"}, player=player)

        self.assertIn("native Accessibility", result)
        self.assertEqual(ax_type.call_args.args, ("Harmless sample",))
        self.assertEqual(ax_type.call_args.kwargs["pid"], 4242)

    def test_type_refuses_cleanly_when_ax_has_no_safe_focused_text_target(self):
        with patch.object(nd.sys, "platform", "linux"), \
                patch("actions.computer_control._get_os", return_value="mac"), \
                patch("actions.computer_control._keyboard_fallback_enabled", return_value=False), \
                patch("core.screenview.look", return_value=SimpleNamespace(
                    pid=4242, source="ax", degraded=False)), \
                patch("core.screenact.accessibility_type_text",
                      return_value=SimpleNamespace(ok=False, error="no focused text control")), \
                patch("core.screenact.type_text",
                      side_effect=AssertionError("keyboard fallback must remain off")):
            result = computer_control({"action": "type", "text": "Harmless sample"})

        self.assertIn("no focused text control", result)

    def test_type_reports_accessibility_denial_without_enabling_keyboard_fallback(self):
        with patch.object(nd.sys, "platform", "linux"), \
                patch("actions.computer_control._get_os", return_value="mac"), \
                patch("actions.computer_control._keyboard_fallback_enabled", return_value=False), \
                patch("core.screenview.look", return_value=SimpleNamespace(
                    pid=4242, source="none", degraded=True,
                    reason="macOS Accessibility permission is not granted")), \
                patch("core.screenact.type_text",
                      side_effect=AssertionError("do not inject keys")):
            result = computer_control({"action": "type", "text": "Harmless sample"})

        self.assertIn("Accessibility permission is not granted", result)
        self.assertIn("no text was entered", result)

    def test_typed_text_is_neither_logged_nor_echoed(self):
        secret = "SENTINEL_PRIVATE_TEXT_83d4"
        output = io.StringIO()
        with patch.object(nd.sys, "platform", "linux"), \
                patch("actions.computer_control._keyboard_fallback_enabled", return_value=True), \
                patch("core.screenact.type_text", return_value=SimpleNamespace(ok=True, error="")), \
                contextlib.redirect_stdout(output):
            result = computer_control({"action": "type", "text": secret})
        self.assertNotIn(secret, output.getvalue())
        self.assertNotIn(secret, result)
        self.assertIn(f"{len(secret)} characters", result)

    def test_arguments_are_not_printed_for_ordinary_actions(self):
        secret = "SENTINEL_SECRET_ARGUMENT"
        output = io.StringIO()
        with patch.object(nd.sys, "platform", "linux"), \
                patch("actions.computer_control._keyboard_fallback_enabled", return_value=True), \
                patch("core.screenact.type_text", return_value=SimpleNamespace(ok=True, error="")), \
                contextlib.redirect_stdout(output):
            computer_control({"action": "type", "text": secret})
        self.assertNotIn(secret, output.getvalue())
        self.assertIn("[arguments redacted]", output.getvalue())



def setUpModule():
    from tools import hermetic
    hermetic.isolate()


def tearDownModule():
    from tools import hermetic
    hermetic.restore()


if __name__ == "__main__":
    unittest.main()
