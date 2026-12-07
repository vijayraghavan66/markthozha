"""Background execution should prefer the configured GPT/Codex work brain."""
from __future__ import annotations

import unittest

from core.tasks.brain import _task_rungs


class TaskBrainRoutingTests(unittest.TestCase):
    def test_coding_provider_runs_before_sidecars_and_gemini_rest_rungs(self):
        self.assertEqual(
            _task_rungs(
                "codex_cli",
                ["provider:openai_compat@openai", "provider:codex_cli"],
                ["models/gemini-flash", "models/gemini-pro"],
                "provider:",
            ),
            ["provider:codex_cli", "provider:openai_compat@openai",
             "models/gemini-flash", "models/gemini-pro"],
        )

    def test_duplicate_coding_provider_is_only_tried_once(self):
        self.assertEqual(
            _task_rungs("codex_cli", ["provider:codex_cli"], ["provider:codex_cli", "g"], "provider:"),
            ["provider:codex_cli", "g"],
        )


if __name__ == "__main__":
    unittest.main()
