"""Learning actions require explicit teach intent and never start observation silently."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest.mock import Mock, patch

from actions import learned_instructions, teach_mode
from core.action_loader import discover_actions
from core.teach_mode import get_teach_session
from core.workflows import WorkflowStore


class LearningActionTests(unittest.TestCase):
    def test_learning_tools_are_discovered_by_the_live_action_registry(self):
        actions_dir = Path(__file__).resolve().parents[1] / "actions"
        registry = discover_actions(actions_dir, logger=lambda _line: None)
        self.assertTrue(registry.has("teach_mode"))
        self.assertTrue(registry.has("learned_instructions"))

    def test_explicit_instruction_becomes_a_disabled_review_draft(self):
        with tempfile.TemporaryDirectory() as directory:
            store = WorkflowStore(Path(directory) / "skills.json")
            with patch.object(learned_instructions, "_store", return_value=store):
                result = learned_instructions.learned_instructions({
                    "operation": "learn", "title": "Repository research",
                    "kind": "behavioral_guideline",
                    "instruction": "Inspect relevant source files and cite their paths.",
                })
            row = store.list()[0]
        self.assertIn("disabled learning draft", result)
        self.assertEqual(row["skill_type"], "instructional")
        self.assertFalse(row["enabled"])
        self.assertEqual(row["provenance"]["origin"], "conversation")

    def test_teach_mode_open_only_shows_panel_without_starting_observation(self):
        player = SimpleNamespace(show_learning_center=Mock())
        session = get_teach_session()
        session.stop("reset test")
        result = teach_mode.teach_mode({"operation": "open"}, player=player)
        player.show_learning_center.assert_called_once()
        self.assertIn("Observation is off", result)
        self.assertNotEqual(session.state, "active")


if __name__ == "__main__":
    unittest.main()
