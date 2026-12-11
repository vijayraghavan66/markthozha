from __future__ import annotations

import threading
import unittest
from contextlib import contextmanager
from types import SimpleNamespace
from unittest.mock import Mock, patch

from actions.computer_control import _computer_control_dispatch
from core import outcome


class LocalCalculatorRouteTests(unittest.TestCase):
    def test_explicit_calculator_suffix_uses_ax_without_codex_or_screen_consent(self):
        player = SimpleNamespace(
            run_tool=Mock(return_value=outcome.done("open_app", app="Calculator")),
            show_pointer_event=Mock(),
            on_interrupt=None,
        )

        @contextmanager
        def lease(**_kwargs):
            yield lambda: None

        @contextmanager
        def interrupt(_player):
            yield threading.Event()

        with patch("core.screenview._OS", "mac"), \
                patch("core.authorization.frontmost_app_name", return_value="Thozha"), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.native_desktop.owner_lease", side_effect=lease), \
                patch("actions.computer_control._user_interrupt_event", side_effect=interrupt), \
                patch("core.calculator_ax.execute", return_value="351") as execute_product, \
                patch("core.codex_computer_use.run_codex_cli_computer_use",
                      side_effect=AssertionError("local Calculator must not invoke Codex")), \
                patch("core.confirm.request",
                      side_effect=AssertionError("local Calculator must not request screenshot consent")):
            result = _computer_control_dispatch({
                "action": "computer_use",
                "text": "Calculate 27 * 13 in Calculator",
            }, player=player)

        self.assertTrue(result.startswith("status=done action=calculator_ax"), result)
        self.assertIn("result=351", result)
        self.assertIn("verified=true", result)
        args, kwargs = execute_product.call_args
        self.assertEqual((args[0].left, args[0].right), ("27", "13"))
        self.assertEqual(kwargs["pid"], 42)
        self.assertIs(kwargs["observer"], player.show_pointer_event)
        player.run_tool.assert_called_once_with("open_app", {"app_name": "Calculator"})


if __name__ == "__main__":
    unittest.main()
