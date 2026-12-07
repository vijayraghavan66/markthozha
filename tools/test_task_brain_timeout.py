"""Durable Codex child tasks need a longer planning timeout than live chat."""
from __future__ import annotations

import unittest
from unittest.mock import patch

from core import gemini
from core.tasks import brain


class TaskBrainTimeoutTests(unittest.TestCase):
    def test_codex_provider_round_gets_background_task_timeout(self):
        class FakeLLM:
            def __init__(self):
                self.kwargs = None

            def complete(self, messages, *, tools=None, timeout=None):
                self.kwargs = {"messages": messages, "tools": tools, "timeout": timeout}
                return "planned", []

        llm = FakeLLM()
        with patch("memory.config_manager.get_provider_config", return_value={}), \
                patch("providers.registry.build", return_value=llm), \
                patch("providers.schema.to_openai", return_value=[{"type": "function"}]):
            result = brain._ask_provider(
                gemini.PROVIDER_PREFIX + "codex_cli",
                "role instructions", [{"role": "user", "text": "delegate"}],
                [{"name": "delegate_task"}],
            )

        self.assertEqual(result["text"], "planned")
        self.assertEqual(llm.kwargs["timeout"], 240)
        self.assertEqual(result["calls"], [])


if __name__ == "__main__":
    unittest.main()
