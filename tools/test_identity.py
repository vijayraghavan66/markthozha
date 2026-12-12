"""Unified identity: one authoritative name/owner/provenance for every component."""
import json, os, sys, tempfile, unittest
from pathlib import Path
from unittest import mock
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core import identity


class IdentityTests(unittest.TestCase):
    def test_default_and_inherited_names(self):
        self.assertEqual(identity.assistant_name({}), "Thozha")
        self.assertEqual(identity.assistant_name({"assistant_name": "JARVIS"}), "Thozha")
        self.assertEqual(identity.assistant_name({"assistant_name": "Jarvis"}), "Thozha")
        self.assertEqual(identity.assistant_name({"assistant_name": "  Nova "}), "Nova")
        self.assertEqual(identity.owner_name({}), "Vijay Raghavan P")

    def test_rejects_garbage_names(self):
        for bad in ("", "  ", "<script>", "a" * 60, "!!"):
            self.assertEqual(identity.normalise_name(bad), "", bad)

    def test_provenance_separates_app_and_models(self):
        b = identity.provenance_block("Nova", "Vijay")
        self.assertIn("Your name is Nova", b)
        self.assertIn("developed and maintained by Vijay", b)
        self.assertIn("Google Gemini", b)
        self.assertIn("OpenAI GPT/Codex", b)
        self.assertIn("never claim Google or OpenAI developed", b)
        self.assertIn("NOT Jarvis", b)
        self.assertIn("Mark LVIII", b)
        self.assertIn("CREDITS.md", b)

    def test_set_name_persists_and_resets(self):
        store = {}
        with mock.patch("memory.config_manager.update_config", side_effect=lambda **f: store.update(f)):
            self.assertEqual(identity.set_assistant_name("call me <x>"), "")
            self.assertEqual(identity.set_assistant_name("Nova"), "Nova")
            self.assertEqual(store["assistant_name"], "Nova")
            self.assertEqual(identity.set_assistant_name("default"), "Thozha")
            self.assertEqual(store["assistant_name"], "Thozha")

    def test_every_consumer_reads_the_same_name(self):
        cfg = {"assistant_name": "Nova"}
        with mock.patch("memory.config_manager.load_api_keys", return_value=cfg):
            from memory import config_manager
            from core import edition
            from core.tasks.engine import default_context
            self.assertEqual(config_manager.get_assistant_name(), "Nova")
            self.assertEqual(edition.name(), "Nova")
            self.assertEqual(default_context()["assistant_name"], "Nova")
            self.assertEqual(default_context()["owner_name"], "Vijay Raghavan P")
        with mock.patch("memory.config_manager.load_api_keys", return_value={}):
            from core.tasks.engine import default_context
            self.assertEqual(default_context()["assistant_name"], "Thozha")

    def test_background_task_prompt_carries_identity(self):
        from core.tasks import engine
        eng = engine.TaskEngine.__new__(engine.TaskEngine)
        eng._context_fn = lambda: {"assistant_name": "Nova", "owner_name": "Vijay",
                                   "user_name": "", "language": "", "reviewed_instructions": []}
        try:
            prompt = eng._system_prompt({"task": "write a file", "budget": {"minutes": 5, "rounds": 5}}, __import__("types").SimpleNamespace(title="Dev", instructions="x", key="dev", name="dev"), False)
        except Exception as exc:  # signature drift should fail loudly
            self.fail(f"_system_prompt failed: {exc!r}")
        self.assertIn("Your name is Nova", prompt)
        self.assertIn("developed and maintained by Vijay", prompt)

    def test_self_tool_set_name_notifies_ui(self):
        from actions import thozha_self
        calls = []
        class P:
            def apply_identity(self, n): calls.append(n)
        with mock.patch("core.identity.assistant_name", return_value="Thozha"), \
             mock.patch("core.identity.set_assistant_name", return_value="Friday"):
            out = thozha_self.thozha_self({"operation": "set_name", "value": "Friday"}, player=P())
        self.assertIn("Friday", out)
        self.assertEqual(calls, ["Friday"])
        out = thozha_self.thozha_self({"operation": "identity"})
        self.assertIn("Vijay", out); self.assertIn("Gemini", out)


if __name__ == "__main__":
    unittest.main()
