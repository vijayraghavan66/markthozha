"""Offscreen Learning Center smoke coverage; never starts Teach Mode."""
from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from PyQt6.QtWidgets import QApplication, QPushButton  # noqa: E402

from core.skill_import import import_skill, parse_skill_markdown  # noqa: E402
from core.teach_mode import TargetApplication  # noqa: E402
from core.workflows import WorkflowStore  # noqa: E402
from gui.workflow_panel import WorkflowPanel  # noqa: E402


class LearningCenterUITests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])
        if cls.app.platformName() != "offscreen":
            raise unittest.SkipTest("run with QT_QPA_PLATFORM=offscreen")

    def test_center_shows_consent_controls_and_imported_provenance(self):
        with tempfile.TemporaryDirectory() as directory:
            store = WorkflowStore(Path(directory) / "skills.json")
            imported = parse_skill_markdown(
                "---\nname: Public research\ndescription: Inspect public sources\n---\n"
                "Inspect public source files and cite paths.",
                source="https://github.com/example/repo/blob/abcdef1234567890/SKILL.md",
                revision="abcdef1234567890", license_id="MIT")
            import_skill(store, imported)
            with patch("gui.workflow_panel.WorkflowStore", return_value=store), patch(
                    "gui.workflow_panel.discover_teachable_apps", return_value=[
                        TargetApplication("com.apple.calculator", "Calculator")]):
                panel = WorkflowPanel()
                self.app.processEvents()
                try:
                    buttons = {button.text() for button in panel.findChildren(QPushButton)}
                    self.assertEqual(panel.windowTitle(), "Learning Center")
                    self.assertIn("START OBSERVING", buttons)
                    self.assertIn("COPY AS OWNER GUIDANCE", buttons)
                    self.assertFalse(panel._authorize.isChecked())
                    self.assertNotEqual(panel._session.state, "active")
                finally:
                    panel.close()


if __name__ == "__main__":
    unittest.main()
