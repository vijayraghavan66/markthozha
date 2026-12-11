import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

from actions.computer_control import _type_into_named_app
from core import outcome


class TargetedTextTests(unittest.TestCase):
    def test_named_app_text_uses_ax_and_verifies_inserted_sentence(self):
        sentence = "This is a harmless Thozha acceptance test."
        before = SimpleNamespace(
            pid=42, source="ax", degraded=False,
            elements=[SimpleNamespace(role="edit", focused=True, protected=False)],
        )
        after = SimpleNamespace(
            pid=42, source="ax", degraded=False,
            elements=[SimpleNamespace(role="edit", value=sentence, protected=False)],
        )
        player = SimpleNamespace(
            run_tool=Mock(return_value=outcome.done("open_app", app="TextEdit")),
            show_pointer_event=Mock(),
        )
        with patch("actions.computer_control._get_os", return_value="mac"), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.screenview.look_application", side_effect=[before, after]), \
                patch("core.screenact.accessibility_type_text",
                      return_value=SimpleNamespace(ok=True, error="")) as type_text:
            result = _type_into_named_app(sentence, "TextEdit", player=player)

        self.assertTrue(result.startswith("status=done action=native_type"), result)
        self.assertIn("verified=true", result)
        player.run_tool.assert_called_once_with("open_app", {"app_name": "TextEdit"})
        type_text.assert_called_once()
        self.assertEqual(type_text.call_args.kwargs["pid"], 42)

    def test_named_app_without_safe_focused_field_refuses_without_typing(self):
        before = SimpleNamespace(
            pid=42, source="ax", degraded=False,
            elements=[SimpleNamespace(role="text", focused=False, protected=False)],
        )
        with patch("actions.computer_control._get_os", return_value="mac"), \
                patch("actions.computer_control._wait_for_explicit_target_foreground", return_value=42), \
                patch("core.screenview.look_application", return_value=before), \
                patch("core.screenact.accessibility_type_text") as type_text:
            result = _type_into_named_app("sample", "TextEdit",
                                          player=SimpleNamespace(run_tool=lambda *_: "status=done"))
        self.assertTrue(result.startswith("status=failed"), result)
        type_text.assert_not_called()


if __name__ == "__main__":
    unittest.main()
