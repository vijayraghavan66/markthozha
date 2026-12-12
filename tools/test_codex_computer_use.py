"""Mocked tests for the Codex CLI visual planner and Mark dispatcher bridge."""
from __future__ import annotations

import io
import json
import os
import tempfile
import threading
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import patch

from core.computer_use_openai import ScreenFrame
from core.codex_computer_use import (
    ACTION_SCHEMA, MAX_STEPS, CodexCLIComputerUse, _accessibility_context,
    _calculator_ax_value, _calculator_postcondition_value, _invoke_codex,
    _planner_prompt, run_codex_cli_computer_use,
    action_schema,
)
from core.screenview import Element, View


class _CLI:
    command = "/opt/homebrew/bin/codex"
    model = "gpt-6-luna"


def _response(*, done, action=None, message="", postcondition_met=None, observation=""):
    return {"done": done, "action": action, "message": message,
            "postcondition_met": postcondition_met, "observation": observation}


class CodexCLIComputerUseTests(unittest.TestCase):
    def test_calculator_request_uses_native_ax_before_codex_screenshot_planner(self):
        from core.native_desktop import CalculatorRequest, Status

        verified = SimpleNamespace(
            status=Status.VERIFIED,
            detail="Calculator verified 27 × 13 = 351.",
        )
        with patch("core.screenview._OS", "mac"), \
             patch("core.native_desktop.submit", return_value=verified) as submit, \
             patch.object(CodexCLIComputerUse, "run",
                          side_effect=AssertionError("local AX must not call Codex")):
            result = run_codex_cli_computer_use(
                "Open Calculator and calculate 27 * 13",
                target_app="Calculator", target_pid=4242)

        self.assertEqual(result, verified.detail)
        request = submit.call_args.args[0]
        self.assertIsInstance(request, CalculatorRequest)
        self.assertEqual(request.pid, 4242)
        self.assertEqual(request.product.result, "351")

    def test_accessibility_context_includes_read_only_postcondition_values(self):
        view = View(source="ax", degraded=False, app="Calculator", pid=123, elements=[
            Element(1, "button", "Equals", "", 10, 10, 20, 20, True),
            Element(2, "text", "Edit field", "351", 30, 10, 30, 20),
            Element(3, "text", "Password", "secret-value", 0, 0, 20, 20,
                    protected=True),
        ])
        context = _accessibility_context(view)
        self.assertIn('"text":"351"', context)
        self.assertIn('"name":"Equals"', context)
        self.assertNotIn("secret-value", context)

    def test_empty_accessibility_snapshot_does_not_instruct_user_to_enable_pointer_fallback(self):
        view = View(source="ax", degraded=False, app="Calculator", pid=123, elements=[])
        context = _accessibility_context(view)
        self.assertIn("No interactable Accessibility controls", context)
        prompt = _planner_prompt("Open Calculator and calculate 27 * 13", [], context,
                                pointer_fallback_enabled=False)
        self.assertIn("no action was dispatched", prompt)
        self.assertIn("Do not misdiagnose this as a missing macOS permission", prompt)
        self.assertNotIn("enable Physical Pointer Fallback", prompt)

    def test_calculator_display_postcondition_extracts_exact_numeric_value(self):
        self.assertEqual(
            _calculator_postcondition_value("Calculator display shows 27."), 27)
        self.assertIsNone(
            _calculator_postcondition_value("The Multiply button is selected."))
        expression = View(source="ax", degraded=False, elements=[
            Element(1, "text", "Edit field", "27 × 13", 1, 1, 100, 20),
        ])
        self.assertEqual(_calculator_ax_value(expression), 13)

    def _frame(self, image_data="iVBORw0KGgo="):
        return ScreenFrame(
            "data:image/png;base64," + image_data, 640, 360,
            {"left": 0, "top": 0, "width": 640, "height": 360}, 1.0,
        )

    def _solid_frame(self, color):
        from PIL import Image
        import base64
        import io as bytes_io
        output = bytes_io.BytesIO()
        Image.new("RGB", (64, 36), color).save(output, format="PNG")
        return self._frame(base64.b64encode(output.getvalue()).decode("ascii"))

    def test_cli_uses_image_and_strict_workspace_only_no_network_profile(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            image = root / "screen.png"
            schema = root / "schema.json"
            output = root / "result.json"
            image.write_bytes(b"png")
            schema.write_text(json.dumps(ACTION_SCHEMA))
            captured = {}

            class Process:
                stdin = io.BytesIO()
                returncode = 0
                pid = 123
                def poll(self): return 0

            def popen(args, **kwargs):
                captured.update(args=args, kwargs=kwargs)
                Path(args[args.index("--output-last-message") + 1]).write_text(
                    '{"done":true,"action":null,"message":"ready",'
                    '"postcondition_met":null,"observation":""}')
                return Process()

            with patch("core.codex_computer_use.subprocess.Popen", side_effect=popen):
                response = _invoke_codex(
                    _CLI.command, _CLI.model, "look at the test image", image, root,
                    schema, output, timeout=5, cancel_event=threading.Event(),
                )

        args = captured["args"]
        self.assertEqual(response["message"], "ready")
        self.assertIn("--image", args)
        for feature in ("shell_tool", "unified_exec", "unified_exec_tty",
                        "browser_use", "browser_use_external", "computer_use", "apps"):
            self.assertIn(feature, args)
        self.assertIn("permissions.workspace_only.network.enabled=false", args)
        self.assertIn('default_permissions="workspace_only"', args)
        self.assertNotIn("OPENAI_API_KEY", captured["kwargs"]["env"])
        self.assertEqual(captured["kwargs"]["env"]["CODEX_HOME"],
                         str(Path.home() / ".codex"))
        self.assertIn("precondition", ACTION_SCHEMA["properties"]["action"]["required"])
        self.assertIn("postcondition", ACTION_SCHEMA["properties"]["action"]["required"])
        self.assertIn("postcondition_met", ACTION_SCHEMA["required"])
        pending_schema = action_schema(pending_postcondition=True)
        self.assertEqual(pending_schema["properties"]["postcondition_met"], {"type": "boolean"})
        self.assertEqual(pending_schema["properties"]["observation"]["minLength"], 1)
        self.assertEqual(ACTION_SCHEMA["properties"]["postcondition_met"]["type"], "null")
        self.assertEqual(ACTION_SCHEMA["properties"]["observation"]["enum"], [""])

    def test_action_loop_reuses_screenshots_and_dispatches_only_validated_actions(self):
        calls = []
        dispatches = []

        def plan(_command, _model, _prompt, image_path, workdir, schema_path, output_path,
                 *, timeout, cancel_event):
            self.assertTrue(Path(image_path).is_file())
            self.assertTrue(Path(schema_path).is_file())
            self.assertIn("screenshot-coordinate pointer actions are enabled", _prompt)
            self.assertIn("After dispatch, the next planner call receives a fresh screenshot", _prompt)
            self.assertIn("precondition", _prompt)
            self.assertIn("postcondition", _prompt)
            self.assertIn("entering the last operand is not completion", _prompt)
            self.assertIn("Screenshot coordinates start at the top-left", _prompt)
            self.assertIn("Keypress/keyboard injection is disabled", _prompt)
            schema = json.loads(Path(schema_path).read_text(encoding="utf-8"))
            if not calls:
                self.assertEqual(schema["properties"]["postcondition_met"]["type"], "null")
            else:
                self.assertEqual(schema["properties"]["postcondition_met"]["type"], "boolean")
                self.assertEqual(schema["properties"]["observation"]["minLength"], 1)
            calls.append(Path(image_path).read_bytes())
            if len(calls) == 1:
                return _response(done=False, message="Click the visible button.", action={
                    "type": "click", "x": 320, "y": 180, "button": "left", "path": None,
                    "keys": None, "text": None, "scroll_x": None, "scroll_y": None, "ms": None,
                    "precondition": "The target window is foreground and the button is visible.",
                    "postcondition": "The button's resulting state is visible.",
                })
            return _response(done=True, message="The requested screen changed.", action=None,
                             postcondition_met=True,
                             observation="The screen shows the button's changed state.")

        frames = iter((self._frame(), self._frame("iVBORw0KGgoA")))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan,
            capture_fn=lambda _monitor=None: next(frames),
            observe_fn=lambda **_kw: None,
            allow_pointer_fallback=True,
            dispatch_fn=lambda action, frame, **kwargs: dispatches.append((action, kwargs)) or "click dispatched",
        )
        result = runner.run("Click the visible button.")
        self.assertEqual(result, "The requested screen changed.")
        self.assertEqual(len(calls), 2)
        self.assertEqual(len(dispatches), 1)
        self.assertEqual(dispatches[0][0]["type"], "click")
        self.assertEqual(dispatches[0][1]["label"], "Codex CLI computer use")

    @staticmethod
    def _view(*, pid=120, title="Calculator", elements=None):
        elements = list(elements or ())
        return View(os_name="mac", source="ax", degraded=False, app="Calculator",
                    title=title, pid=pid, bounds=(0, 0, 640, 360),
                    window_rect=(0, 0, 640, 360), elements=elements,
                    digest="|".join(f"{el.role}:{el.label}:{el.enabled}" for el in elements))

    def test_accessibility_action_uses_exact_fresh_target_and_mark_dispatcher(self):
        element = Element(7, "button", "7", "", 100, 120, 30, 30)
        planned = self._view(elements=[element])
        fresh = self._view(elements=[element])
        observed = []
        ghost_observer = lambda event: None
        player = type("Player", (), {"show_pointer_event": staticmethod(ghost_observer)})()
        frames = iter((self._frame(), self._frame("iVBORw0KGgoA")))
        views = iter((planned, fresh, fresh))

        def plan(_command, _model, _prompt, *_args, **_kwargs):
            self.assertIn('"name":"7"', _prompt)
            self.assertIn('"role":"button"', _prompt)
            return _response(done=False, message="Use the exposed control.", action={
                "type": "click_element", "element_id": 7,
                "element_name": "7", "element_role": "button",
                "precondition": "Calculator is foreground and the 7 button is visible.",
                "postcondition": "The display shows the value 7.",
            }) if len(observed) == 0 else _response(
                done=True, message="Calculator accepted the click.", action=None,
                postcondition_met=True, observation="The display value is 7.")

        def dispatch_element(target, *, pid, observer):
            observed.append((target, observer))
            return type("Act", (), {"ok": True, "error": ""})()

        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan,
            capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: next(views),
        )
        with patch("core.screenact.accessibility_click", side_effect=dispatch_element) as click:
            result = runner.run("Click the 7 key", player=player)
        self.assertEqual(result, "Calculator accepted the click.")
        click.assert_called_once()
        self.assertEqual(observed[0][0], element)
        self.assertIs(observed[0][1], ghost_observer)

    def test_accessibility_click_refuses_if_foreground_window_changed(self):
        from core.codex_computer_use import _dispatch_accessible_click, ComputerUseError
        planned = self._view(elements=[Element(2, "button", "Clear", "", 10, 10, 40, 20)])
        other = self._view(pid=999, elements=[Element(2, "button", "Clear", "", 10, 10, 40, 20)])
        with patch("core.screenact.accessibility_click") as click:
            with self.assertRaisesRegex(ComputerUseError, "Foreground changed during Codex planning") as caught:
                _dispatch_accessible_click(
                    {"element_id": 2, "element_name": "Clear", "element_role": "button"},
                    planned, observe_fn=lambda **_kw: other,
                )
        click.assert_not_called()
        self.assertIn("Calculator (pid 120)", str(caught.exception))
        self.assertIn("Calculator (pid 999)", str(caught.exception))
        self.assertIn("No automatic refocus was attempted", str(caught.exception))

    def test_focused_text_action_uses_ax_selected_text_not_keyboard(self):
        from core.codex_computer_use import _dispatch_accessible_type
        element = Element(6, "edit", "Document text", "existing", 30, 40, 300, 200,
                          focused=True)
        planned = self._view(elements=[element])
        fresh = self._view(elements=[element])
        action = {"element_id": 6, "element_name": "Document text", "element_role": "edit",
                  "text": "hello from Thozha"}
        with patch("core.screenact.accessibility_type_text",
                   return_value=type("Act", (), {"ok": True, "error": ""})()) as insert, \
                patch("core.screenact.type_text", side_effect=AssertionError("keyboard injection")):
            result = _dispatch_accessible_type(
                action, planned, observe_fn=lambda **_kw: fresh)
        self.assertIn("focused edit accessibility control", result)
        insert.assert_called_once_with(
            "hello from Thozha", pid=120, target=element, observer=None)

    def test_keyboard_fallback_is_refused_before_dispatch_by_default(self):
        frames = iter((self._frame(),))
        dispatches = []
        runner = CodexCLIComputerUse(
            cli=_CLI(),
            invoke_fn=lambda *_a, **_kw: _response(done=False, action={
                "type": "keypress", "keys": ["ENTER"],
                "precondition": "TextEdit is foreground.",
                "postcondition": "The editor accepts the key.",
            }),
            capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: None,
            dispatch_fn=lambda *a, **kw: dispatches.append((a, kw)),
            allow_pointer_fallback=True,
        )
        with patch.object(runner, "_keyboard_fallback_enabled", return_value=False):
            with self.assertRaisesRegex(Exception, "Keyboard injection is disabled"):
                runner.run("Press Enter")
        self.assertEqual(dispatches, [])

    def test_explicit_target_is_refocused_once_only_when_thozha_regained_focus(self):
        target = Element(1, "button", "2", "", 100, 100, 30, 30)
        calc = self._view(pid=120, elements=[target])
        hud = View(os_name="mac", source="ax", degraded=False, app="Thozha",
                   title="Thozha", pid=os.getpid(), bounds=(0, 0, 640, 360),
                   window_rect=(0, 0, 640, 360), elements=[])
        views = iter((calc, hud, calc, calc, calc))
        frames = iter((self._solid_frame((10, 10, 10)),
                       self._solid_frame((40, 40, 40)),
                       self._solid_frame((80, 80, 80))))
        plans, refocus_calls = [], []

        def plan(*_args, **_kwargs):
            plans.append(True)
            if len(plans) <= 2:
                return _response(done=False, action={
                    "type": "click_element", "element_id": 1,
                    "element_name": "2", "element_role": "button",
                    "precondition": "Calculator is foreground and 2 is visible.",
                    "postcondition": "The Calculator display shows 2.",
                })
            return _response(done=True, action=None, message="Calculator shows 2.",
                             postcondition_met=True, observation="AX display value is 2.")

        def refocus(_player, app_name, pid):
            refocus_calls.append((app_name, pid))
            return calc

        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: next(views), refocus_fn=refocus,
        )
        with patch("core.screenact.accessibility_click", return_value=type("Act", (), {"ok": True})()) as click:
            result = runner.run("Click Calculator 2", target_app="Calculator", target_pid=120)
        self.assertEqual(result, "Calculator shows 2.")
        self.assertEqual(refocus_calls, [("Calculator", 120)])
        self.assertEqual(len(plans), 3)
        click.assert_called_once()

    def test_explicit_target_is_not_refocused_over_a_third_party_app(self):
        target = Element(1, "button", "2", "", 100, 100, 30, 30)
        calc = self._view(pid=120, elements=[target])
        other = View(os_name="mac", source="ax", degraded=False, app="TextEdit",
                     title="TextEdit", pid=999, bounds=(0, 0, 640, 360),
                     window_rect=(0, 0, 640, 360), elements=[])
        views = iter((calc, other))
        frames = iter((self._solid_frame((10, 10, 10)),))
        calls, refocus = [], []
        runner = CodexCLIComputerUse(
            cli=_CLI(),
            invoke_fn=lambda *_a, **_k: calls.append(True) or _response(done=False, action={
                "type": "click_element", "element_id": 1, "element_name": "2",
                "element_role": "button", "precondition": "2 is visible.",
                "postcondition": "Display shows 2.",
            }),
            capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: next(views),
            refocus_fn=lambda *_a: refocus.append(True),
        )
        with patch("core.screenact.accessibility_click") as click:
            with self.assertRaisesRegex(Exception, "Foreground changed during Codex planning"):
                runner.run("Click Calculator 2", target_app="Calculator", target_pid=120)
        self.assertEqual(refocus, [])
        self.assertEqual(calls, [True])
        click.assert_not_called()

    def test_capture_targets_the_monitor_containing_the_foreground_window(self):
        view = self._view()
        target_monitor = {"left": 1512, "top": -43, "width": 1920, "height": 1080}
        captured = []
        runner = CodexCLIComputerUse(
            cli=_CLI(),
            invoke_fn=lambda *_a, **_kw: _response(done=True, action=None, message="done"),
            capture_fn=lambda monitor=None: captured.append(monitor) or self._frame(),
            observe_fn=lambda **_kw: view,
        )
        with patch("core.screenview.monitor_rect", return_value=target_monitor):
            self.assertEqual(runner.run("Inspect the foreground window"), "done")
        self.assertEqual(captured, [target_monitor])

    def test_coordinate_action_is_refused_if_accessibility_state_changed_during_planning(self):
        before = self._view(elements=[Element(1, "button", "Save", "", 10, 10, 40, 20)])
        after = self._view(elements=[Element(1, "button", "Save As", "", 10, 10, 40, 20)])
        views = iter((before, after))
        dispatches = []
        runner = CodexCLIComputerUse(
            cli=_CLI(),
            invoke_fn=lambda *_a, **_kw: _response(
                done=False, message="Click Save.",
                action={"type": "click", "x": 20, "y": 20,
                        "precondition": "The Save control is visible.",
                        "postcondition": "The document save state is visible."}),
            capture_fn=lambda *_a: self._solid_frame((20, 20, 20)),
            observe_fn=lambda **_kw: next(views),
            allow_pointer_fallback=True,
            dispatch_fn=lambda *a, **kw: dispatches.append((a, kw)),
        )
        with self.assertRaisesRegex(Exception, "accessibility state changed"):
            runner.run("Click Save")
        self.assertEqual(dispatches, [])

    def test_visual_fallback_rechecks_the_fresh_screen_before_dispatch(self):
        view = View(os_name="mac", source="none", degraded=True, app="Calculator",
                    title="Calculator", pid=120, bounds=(0, 0, 640, 360),
                    window_rect=(0, 0, 640, 360))
        frames = iter((self._solid_frame((16, 16, 16)),
                       self._solid_frame((240, 240, 240))))
        dispatches = []
        runner = CodexCLIComputerUse(
            cli=_CLI(),
            invoke_fn=lambda *_a, **_kw: _response(
                done=False, message="Click 7.",
                action={"type": "click", "x": 120, "y": 180,
                        "precondition": "Calculator is foreground and 7 is visible.",
                        "postcondition": "The display changes to 7."}),
            capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: view,
            allow_pointer_fallback=True,
            dispatch_fn=lambda *a, **kw: dispatches.append((a, kw)),
        )
        with patch("core.screenview.monitor_rect", return_value={
                "left": 0, "top": 0, "width": 640, "height": 360}):
            with self.assertRaisesRegex(Exception, "screenshot changed"):
                runner.run("Click 7")
        self.assertEqual(dispatches, [])

    def test_accessibility_state_change_counts_as_progress_when_pixels_are_stable(self):
        before = self._view(elements=[Element(1, "button", "7", "", 100, 100, 30, 30)])
        after = self._view(elements=[Element(1, "button", "7", "", 100, 100, 30, 30),
                                     Element(2, "text", "Display", "7", 10, 10, 80, 20)])
        views = iter((before, before, after))
        frames = iter((self._solid_frame((32, 32, 32)), self._solid_frame((32, 32, 32))))
        dispatched = []
        plans = []

        def plan(*_args, **_kwargs):
            plans.append(True)
            if len(plans) == 1:
                return _response(done=False, message="Click 7.", action={
                    "type": "click_element", "element_id": 1,
                    "element_name": "7", "element_role": "button",
                    "precondition": "The Calculator 7 button is enabled.",
                    "postcondition": "The Calculator display contains 7.",
                })
            return _response(done=True, message="Verified by a fresh accessibility scan.",
                             action=None, postcondition_met=True,
                             observation="The AX display value is 7.")

        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan,
            capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: next(views),
        )
        with patch("core.screenact.accessibility_click", return_value=type("Act", (), {"ok": True})()) as click:
            result = runner.run("Click 7")
        self.assertEqual(result, "Verified by a fresh accessibility scan.")
        self.assertEqual(len(plans), 2)
        click.assert_called_once()

    def test_replans_once_from_observed_state_then_verifies_the_correction(self):
        plans = []
        dispatches = []

        def plan(*_args, **_kwargs):
            plans.append(True)
            if len(plans) == 1:
                return _response(done=False, message="Click 7.", action={
                    "type": "click", "x": 100, "y": 100,
                    "precondition": "Calculator is foreground and 7 is visible.",
                    "postcondition": "The display shows 7.",
                })
            if len(plans) == 2:
                return _response(done=False, message="Clear the unexpected value.",
                                 postcondition_met=False,
                                 observation="The display reads 77, so the first click repeated.",
                                 action={"type": "click", "x": 200, "y": 100,
                                         "precondition": "All Clear is visible.",
                                         "postcondition": "The display reads 0."})
            return _response(done=True, message="Calculator is clear.", action=None,
                             postcondition_met=True,
                             observation="The fresh accessibility value is 0.")

        frames = iter((self._solid_frame((20, 20, 20)),
                       self._solid_frame((60, 60, 60)),
                       self._solid_frame((100, 100, 100))))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: None,
            allow_pointer_fallback=True,
            dispatch_fn=lambda action, *_a, **_k: dispatches.append(action) or "input dispatched",
        )
        self.assertEqual(runner.run("Click 7, then clear if duplicated."), "Calculator is clear.")
        self.assertEqual(len(plans), 3)
        self.assertEqual(len(dispatches), 2)

    def test_invalid_postcondition_comparison_gets_one_fresh_replan(self):
        view = self._view(elements=[
            Element(13, "button", "Clear", "", 100, 100, 35, 25),
            Element(14, "button", "All Clear", "", 140, 100, 45, 25),
        ])
        prompts, targets = [], []

        def plan(_command, _model, prompt, *_args, **_kwargs):
            prompts.append(prompt)
            if len(prompts) == 1:
                return _response(done=False, action={
                    "type": "click_element", "element_id": 13,
                    "element_name": "Clear", "element_role": "button",
                    "precondition": "Clear is visible.",
                    "postcondition": "The display reads 0.",
                })
            if len(prompts) == 2:
                return _response(done=False, action=None, postcondition_met=None,
                                 observation="")
            if len(prompts) == 3:
                self.assertIn("A corrective replan is now requested from this fresh screen: True", prompt)
                return _response(done=False, action={
                    "type": "click_element", "element_id": 14,
                    "element_name": "All Clear", "element_role": "button",
                    "precondition": "All Clear is visible while the display is nonzero.",
                    "postcondition": "The display reads 0.",
                }, postcondition_met=False, observation="The display still reads 27×.")
            return _response(done=True, action=None, message="Calculator is clear.",
                             postcondition_met=True, observation="AX display value is 0.")

        frames = iter(self._solid_frame((n * 30, n * 30, n * 30)) for n in range(1, 5))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: view,
        )
        with patch("core.screenact.accessibility_click", side_effect=lambda el, **_kw:
                   targets.append((el.eid, el.label)) or type("Act", (), {"ok": True})()):
            result = runner.run("Clear Calculator")
        self.assertEqual(result, "Calculator is clear.")
        self.assertEqual(targets, [(13, "Clear"), (14, "All Clear")])
        self.assertEqual(len(prompts), 4)

    def test_second_invalid_postcondition_comparison_fails_closed(self):
        view = self._view(elements=[Element(1, "button", "Clear", "", 100, 100, 35, 25)])
        prompts = []

        def plan(*_args, **_kwargs):
            prompts.append(True)
            if len(prompts) == 1:
                return _response(done=False, action={
                    "type": "click_element", "element_id": 1,
                    "element_name": "Clear", "element_role": "button",
                    "precondition": "Clear is visible.",
                    "postcondition": "Display shows 0.",
                })
            return _response(done=False, action=None, postcondition_met=None, observation="")

        frames = iter(self._solid_frame((n * 20, n * 20, n * 20)) for n in range(1, 4))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: view,
        )
        with patch("core.screenact.accessibility_click", return_value=type("Act", (), {"ok": True})()):
            with self.assertRaisesRegex(Exception, "invalid postcondition comparison twice"):
                runner.run("Clear Calculator")
        self.assertEqual(len(prompts), 3)

    def test_forced_recovery_then_full_calculator_run_fits_default_step_budget(self):
        math_steps = [
            (2, "2", "The display shows 2."),
            (7, "7", "The display shows 27."),
            (8, "Multiply", "The display shows 27 times."),
            (1, "1", "The display shows 27 times 1."),
            (3, "3", "The display shows 27 times 13."),
            (9, "Equals", "The result is 351."),
        ]
        view = self._view(elements=[
            Element(13, "button", "Clear", "", 20, 20, 35, 25),
            Element(14, "button", "All Clear", "", 60, 20, 45, 25),
            *[Element(eid, "button", label, "", 100 + index * 35, 20, 30, 25)
              for index, (eid, label, _postcondition) in enumerate(math_steps)],
        ])
        plans, targets = [], []

        def plan(_command, _model, prompt, *_args, **_kwargs):
            index = len(plans)
            plans.append(prompt)
            if index == 0:
                return _response(done=False, message="Clear the value.", action={
                    "type": "click_element", "element_id": 13,
                    "element_name": "Clear", "element_role": "button",
                    "precondition": "The Clear button is enabled.",
                    "postcondition": "The Calculator display reads 0.",
                })
            if index == 1:
                return _response(done=True, action=None, message="Clear was not confirmed.",
                                 postcondition_met=False,
                                 observation="The display now reads 27×.")
            if index == 2:
                self.assertIn("A corrective replan is now requested from this fresh screen: True", prompt)
                return _response(done=False, message="Use All Clear.",
                                 postcondition_met=False,
                                 observation="The display still reads 27× and All Clear is enabled.",
                                 action={
                                     "type": "click_element", "element_id": 14,
                                     "element_name": "All Clear", "element_role": "button",
                                     "precondition": "All Clear is enabled while the display reads 27×.",
                                     "postcondition": "The Calculator display reads 0.",
                                 })
            math_index = index - 3
            if math_index < len(math_steps):
                eid, label, postcondition = math_steps[math_index]
                previous_observation = (
                    "The fresh AX display value is 0." if math_index == 0
                    else math_steps[math_index - 1][2]
                )
                return _response(done=False, message=f"Press {label}.",
                                 postcondition_met=True,
                                 observation=previous_observation,
                                 action={
                                     "type": "click_element", "element_id": eid,
                                     "element_name": label, "element_role": "button",
                                     "precondition": f"Calculator button {label} is enabled.",
                                     "postcondition": postcondition,
                                 })
            return _response(done=True, action=None,
                             message="Calculator shows 351.", postcondition_met=True,
                             observation="The fresh AX display value is 351.")

        frames = iter(self._solid_frame((20 * n, 20 * n, 20 * n))
                      for n in range(1, 11))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: view,
        )

        def click(element, *, pid, observer):
            targets.append((element.eid, element.label))
            return type("Act", (), {"ok": True})()

        with patch("core.screenact.accessibility_click", side_effect=click):
            result = runner.run("Recover, then calculate 27 multiplied by 13")
        self.assertEqual(result, "Calculator shows 351.")
        self.assertEqual(targets, [(13, "Clear"), (14, "All Clear")]
                         + [(eid, label) for eid, label, _postcondition in math_steps])
        self.assertEqual(len(plans), 10)
        self.assertGreaterEqual(MAX_STEPS, len(plans))

    def test_stops_after_the_single_corrective_replan_also_fails(self):
        plans = []
        dispatches = []

        def plan(*_args, **_kwargs):
            plans.append(True)
            if len(plans) == 1:
                return _response(done=False, action={"type": "click", "x": 100, "y": 100,
                    "precondition": "The first button is visible.",
                    "postcondition": "The display reads 7."})
            return _response(done=False, action={"type": "click", "x": 200, "y": 100,
                "precondition": "The clear button is visible.",
                "postcondition": "The display reads 0."},
                postcondition_met=False, observation="The display still reads 77.")

        frames = iter((self._solid_frame((10, 10, 10)),
                       self._solid_frame((40, 40, 40)),
                       self._solid_frame((80, 80, 80))))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: None,
            allow_pointer_fallback=True,
            dispatch_fn=lambda action, *_a, **_k: dispatches.append(action) or "input dispatched",
        )
        with self.assertRaisesRegex(Exception, "failed after one corrective replan"):
            runner.run("Click 7, then clear it")
        self.assertEqual(len(plans), 3)
        self.assertEqual(len(dispatches), 2)

    def test_calculator_27_times_13_uses_six_distinct_accessibility_targets(self):
        buttons = [
            Element(2, "button", "2", "", 20, 20, 30, 30),
            Element(7, "button", "7", "", 60, 20, 30, 30),
            Element(8, "button", "Multiply", "", 100, 20, 30, 30),
            Element(1, "button", "1", "", 140, 20, 30, 30),
            Element(3, "button", "3", "", 180, 20, 30, 30),
            Element(9, "button", "Equals", "", 220, 20, 30, 30),
        ]
        view = self._view(elements=buttons)
        steps = [
            (2, "2", "The display shows 2."),
            (7, "7", "The display shows 27."),
            (8, "Multiply", "The display shows 27 times."),
            (1, "1", "The display shows 27 times 1."),
            (3, "3", "The display shows 27 times 13."),
            (9, "Equals", "The result is 351."),
        ]
        plans, targets, logs = [], [], []

        def plan(*_args, **_kwargs):
            index = len(plans)
            plans.append(True)
            if index == len(steps):
                return _response(done=True, action=None, message="Calculator shows 351.",
                                 postcondition_met=True,
                                 observation="The fresh AX display value is 351.")
            eid, label, postcondition = steps[index]
            observation = "" if index == 0 else steps[index - 1][2]
            action = {"type": "click_element", "element_id": eid,
                      "element_name": label, "element_role": "button",
                      "precondition": f"Calculator button {label} is visible and enabled.",
                      "postcondition": postcondition}
            return _response(done=False, action=action,
                             message=f"Click Calculator {label}.",
                             postcondition_met=None if index == 0 else True,
                             observation=observation)

        frames = iter(self._solid_frame((n * 25, n * 25, n * 25))
                      for n in range(len(steps) + 1))
        player = type("Player", (), {"write_log": staticmethod(logs.append)})()
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: view,
        )

        def record_target(element, *, pid, observer):
            targets.append((element.eid, element.label))
            return type("Act", (), {"ok": True})()

        with patch("core.screenact.accessibility_click", side_effect=record_target):
            result = runner.run("Calculate 27 multiplied by 13", player=player)
        self.assertEqual(result, "Calculator shows 351.")
        self.assertEqual(targets, [(eid, label) for eid, label, _ in steps])
        self.assertEqual(len(plans), 7)
        self.assertTrue(any("Equals" in line and "id=9" in line for line in logs))

    def test_stops_before_dispatching_the_same_click_twice(self):
        dispatches = []
        calls = []

        def plan(*_args, **_kwargs):
            calls.append(True)
            return _response(done=False, message="Click the 7 key.",
                             postcondition_met=False if len(calls) > 1 else None,
                             observation="The display did not change." if len(calls) > 1 else "",
                             action={"type": "click", "x": 120, "y": 180,
                                     "button": "left",
                                     "precondition": "Calculator is foreground.",
                                     "postcondition": "The display shows 7."})

        frames = iter((self._frame(), self._frame("iVBORw0KGgoA")))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            observe_fn=lambda **_kw: None,
            allow_pointer_fallback=True,
            dispatch_fn=lambda action, *_a, **_k: dispatches.append(action) or "click dispatched",
        )
        with self.assertRaisesRegex(Exception, "same screen target"):
            runner.run("Click 7, then clear the display")
        self.assertEqual(len(calls), 2)
        self.assertEqual(len(dispatches), 1)

    def test_stops_before_repeating_the_same_accessibility_target(self):
        element = Element(4, "button", "7", "", 100, 100, 30, 30)
        view = self._view(elements=[element])
        views = iter((view, view, view))
        frames = iter((self._frame(), self._frame("iVBORw0KGgoA")))
        calls = []

        def plan(*_args, **_kwargs):
            calls.append(True)
            return _response(
                done=False, message="Click 7 again.",
                postcondition_met=False if len(calls) > 1 else None,
                observation="The display did not change." if len(calls) > 1 else "",
                action={
                    "type": "click_element", "element_id": 4,
                    "element_name": "7", "element_role": "button",
                    "precondition": "The Calculator 7 button is still enabled.",
                    "postcondition": "The display changes to 7.",
                })

        with patch("core.screenact.accessibility_click", return_value=type("Act", (), {"ok": True})()) as click:
            runner = CodexCLIComputerUse(
                cli=_CLI(),
                invoke_fn=plan,
                capture_fn=lambda *_a: next(frames),
                observe_fn=lambda **_kw: next(views),
            )
            with self.assertRaisesRegex(Exception, "same screen target"):
                runner.run("Click the 7 button")
        self.assertEqual(len(calls), 2)
        click.assert_called_once()

    def test_stops_when_a_fresh_capture_shows_no_visible_progress(self):
        calls = []
        dispatches = []

        def plan(*_args, **_kwargs):
            calls.append(True)
            return _response(done=False, message="Click the next visible control.",
                             action={"type": "click", "x": 120, "y": 180,
                                     "button": "left",
                                     "precondition": "The control is visible.",
                                     "postcondition": "The screen visibly changes."})

        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: self._frame(),
            observe_fn=lambda **_kw: None,
            allow_pointer_fallback=True,
            dispatch_fn=lambda action, *_a, **_k: dispatches.append(action) or "click dispatched",
        )
        with self.assertRaisesRegex(Exception, "did not visibly change"):
            runner.run("Click the next visible control")
        self.assertEqual(len(calls), 1)
        self.assertEqual(len(dispatches), 1)

    def test_cancellation_stops_before_capture_or_cli(self):
        cancel = threading.Event()
        cancel.set()
        called = []
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=lambda *_a, **_k: called.append("cli"),
            capture_fn=lambda *_a: called.append("capture"),
        )
        from core.codex_computer_use import CodexComputerUseCancelled
        with self.assertRaises(CodexComputerUseCancelled):
            runner.run("Check the screen", cancel_event=cancel)
        self.assertEqual(called, [])

    def test_nonterminal_plan_requires_one_supported_action(self):
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=lambda *_a, **_k: _response(
                done=False, message="bad", action={
                    "type": "launch_shell", "precondition": "The target app is open.",
                    "postcondition": "The target screen changes."}),
            capture_fn=lambda _monitor=None: self._frame(),
            observe_fn=lambda **_kw: None,
            dispatch_fn=lambda *_a, **_k: self.fail("unsupported action reached dispatcher"),
        )
        with self.assertRaisesRegex(Exception, "unsupported computer action"):
            runner.run("Check something")

    def test_computer_control_defaults_to_signed_in_codex_without_api_key(self):
        from actions.computer_control import computer_control
        player = type("Player", (), {})()
        original_calls = []
        player.on_interrupt = lambda: original_calls.append("interrupt")
        capture = {}

        def run(goal, *, player, cancel_event):
            self.assertEqual(goal, "Open the calendar")
            player.on_interrupt()
            capture["cancelled"] = cancel_event.is_set()
            return "Codex computer use was cancelled."

        with patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=lambda **kwargs: kwargs["run"]()), \
                patch("core.codex_computer_use.run_codex_cli_computer_use", side_effect=run) as mocked:
            result = computer_control({"action": "computer_use", "text": "Open the calendar"},
                                      player=player)
        self.assertEqual(result, "Codex computer use was cancelled.")
        mocked.assert_called_once()
        self.assertTrue(capture["cancelled"])
        self.assertEqual(original_calls, ["interrupt"])

    def test_named_target_app_is_brought_forward_before_screenshot_loop(self):
        from actions.computer_control import computer_control
        player = type("Player", (), {})()
        calls = []
        player.run_tool = lambda name, params: calls.append((name, params)) or \
            "status=done action=open_app app=Calculator verified=true"

        def run(goal, *, player, cancel_event, target_app="", target_pid=0):
            calls.append(("computer_use", {"goal": goal}))
            self.assertEqual((target_app, target_pid), ("Calculator", 321))
            return "Codex computer use finished."

        with patch("core.confirm.pending_title", return_value=""), \
                patch("core.confirm.request", side_effect=lambda **kwargs: kwargs["run"]()), \
                patch("core.screenview._OS", "windows"), \
                patch("core.screenview.look", return_value=SimpleNamespace(pid=321)), \
                patch("core.screenview.foreground_pid", return_value=321), \
                patch("actions.computer_control.appidentity.running",
                      return_value=[SimpleNamespace(pid=321)]), \
                patch("core.codex_computer_use.run_codex_cli_computer_use", side_effect=run):
            result = computer_control({
                "action": "computer_use", "target_app": "Calculator",
                "text": "Click the 7 key and clear the display"}, player=player)
        self.assertEqual(result, "Codex computer use finished.")
        self.assertEqual([name for name, _ in calls], ["open_app", "computer_use"])
        self.assertEqual(calls[0][1], {"app_name": "Calculator"})



def setUpModule():
    from tools import hermetic
    hermetic.isolate()


def tearDownModule():
    from tools import hermetic
    hermetic.restore()


if __name__ == "__main__":
    unittest.main()
