"""The natural-language workflow action reports engine result statuses correctly."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from actions import learned_workflows
from core.workflows import WorkflowStore


class LearnedWorkflowActionTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.store = WorkflowStore(Path(self.temp.name) / "workflows.json")
        self.workflow = self.store.create_draft(
            "Calculator setup", "start calculator setup",
            [{"tool": "open_app", "parameters": {"app_name": "Calculator"}},
             {"tool": "window_control", "parameters": {"action": "maximize", "app": "Calculator"}}],
        )
        self.store.review(self.workflow["id"], True)

    def tearDown(self):
        self.temp.cleanup()

    def test_verified_steps_are_reported_without_expecting_nonexistent_ok_field(self):
        player = SimpleNamespace(run_tool=Mock(return_value="status=done action=complete"))
        with patch.object(learned_workflows, "_store", return_value=self.store):
            result = learned_workflows.learned_workflows(
                {"operation": "run", "id": self.workflow["id"],
                 "phrase": "start calculator setup"}, player=player)
        self.assertIn("verified: 2/2", result)
        self.assertNotIn("KeyError", result)

    def test_unverified_dispatch_is_not_reported_as_completed(self):
        player = SimpleNamespace(run_tool=Mock(return_value="status=started action=open_app"))
        with patch.object(learned_workflows, "_store", return_value=self.store):
            result = learned_workflows.learned_workflows(
                {"operation": "run", "id": self.workflow["id"],
                 "phrase": "start calculator setup"}, player=player)
        self.assertIn("dispatched 2/2 steps", result)
        self.assertIn("unverified", result)
        self.assertNotIn("completed", result)


if __name__ == "__main__":
    unittest.main()
