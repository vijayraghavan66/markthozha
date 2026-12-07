"""Mocked tests for the Codex CLI visual planner and Mark dispatcher bridge."""
from __future__ import annotations

import io
import json
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from core.computer_use_openai import ScreenFrame
from core.codex_computer_use import ACTION_SCHEMA, CodexCLIComputerUse, _invoke_codex


class _CLI:
    command = "/opt/homebrew/bin/codex"
    model = "gpt-6-luna"


class CodexCLIComputerUseTests(unittest.TestCase):
    def _frame(self, image_data="iVBORw0KGgo="):
        return ScreenFrame(
            "data:image/png;base64," + image_data, 640, 360,
            {"left": 0, "top": 0, "width": 640, "height": 360}, 1.0,
        )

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
                    '{"done":true,"action":null,"message":"ready"}')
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

    def test_action_loop_reuses_screenshots_and_dispatches_only_validated_actions(self):
        calls = []
        dispatches = []

        def plan(_command, _model, _prompt, image_path, workdir, schema_path, output_path,
                 *, timeout, cancel_event):
            self.assertTrue(Path(image_path).is_file())
            self.assertTrue(Path(schema_path).is_file())
            self.assertIn("use a screenshot-coordinate `click` action", _prompt)
            self.assertIn("verify the result from a fresh screenshot", _prompt)
            calls.append(Path(image_path).read_bytes())
            if len(calls) == 1:
                return {"done": False, "message": "Click the visible button.", "action": {
                    "type": "click", "x": 320, "y": 180, "button": "left", "path": None,
                    "keys": None, "text": None, "scroll_x": None, "scroll_y": None, "ms": None,
                }}
            return {"done": True, "message": "The requested screen changed.", "action": None}

        frames = iter((self._frame(), self._frame("iVBORw0KGgoA")))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan,
            capture_fn=lambda _monitor=None: next(frames),
            dispatch_fn=lambda action, frame, **kwargs: dispatches.append((action, kwargs)) or "click dispatched",
        )
        result = runner.run("Click the visible button.")
        self.assertEqual(result, "The requested screen changed.")
        self.assertEqual(len(calls), 2)
        self.assertEqual(len(dispatches), 1)
        self.assertEqual(dispatches[0][0]["type"], "click")
        self.assertEqual(dispatches[0][1]["label"], "Codex CLI computer use")

    def test_stops_before_dispatching_the_same_click_twice(self):
        dispatches = []
        calls = []

        def plan(*_args, **_kwargs):
            calls.append(True)
            return {"done": False, "message": "Click the 7 key.", "action": {
                "type": "click", "x": 120, "y": 180, "button": "left",
            }}

        frames = iter((self._frame(), self._frame("iVBORw0KGgoA")))
        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: next(frames),
            dispatch_fn=lambda action, *_a, **_k: dispatches.append(action) or "click dispatched",
        )
        with self.assertRaisesRegex(Exception, "same screen click twice"):
            runner.run("Click 7, then clear the display")
        self.assertEqual(len(calls), 2)
        self.assertEqual(len(dispatches), 1)

    def test_stops_when_a_fresh_capture_shows_no_visible_progress(self):
        calls = []
        dispatches = []

        def plan(*_args, **_kwargs):
            calls.append(True)
            return {"done": False, "message": "Click the next visible control.", "action": {
                "type": "click", "x": 120, "y": 180, "button": "left",
            }}

        runner = CodexCLIComputerUse(
            cli=_CLI(), invoke_fn=plan, capture_fn=lambda *_a: self._frame(),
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
            cli=_CLI(), invoke_fn=lambda *_a, **_k: {
                "done": False, "message": "bad", "action": {"type": "launch_shell"}},
            capture_fn=lambda _monitor=None: self._frame(),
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

        with patch("core.codex_computer_use.run_codex_cli_computer_use", side_effect=run) as mocked:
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

        def run(goal, *, player, cancel_event):
            calls.append(("computer_use", {"goal": goal}))
            return "Codex computer use finished."

        with patch("core.codex_computer_use.run_codex_cli_computer_use", side_effect=run):
            result = computer_control({
                "action": "computer_use", "target_app": "Calculator",
                "text": "Click the 7 key and clear the display"}, player=player)
        self.assertEqual(result, "Codex computer use finished.")
        self.assertEqual([name for name, _ in calls], ["open_app", "computer_use"])
        self.assertEqual(calls[0][1], {"app_name": "Calculator"})


if __name__ == "__main__":
    unittest.main()
