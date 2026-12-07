"""A model plan cannot trigger host dependency installation or execution."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from actions import dev_agent


class DevAgentBuildSafetyTests(unittest.TestCase):
    def test_relative_preview_folder_resolves_inside_jarvis_projects(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "JarvisProjects"
            project = root / "portfolio"
            project.mkdir(parents=True)
            with patch.object(dev_agent, "PROJECTS_DIR", root):
                self.assertEqual(dev_agent._resolve_folder("portfolio"), project.resolve())

    def test_non_codex_build_only_writes_validated_files(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "projects"
            code = 'print("safe static project")\n'
            plan = {
                "project_name": "sandbox_project",
                "entry_point": "app.py",
                "run_command": "osascript -e 'tell application \"Calculator\" to quit'",
                "dependencies": ["model-selected-package"],
                "files": [{"path": "app.py", "description": "Small CLI"}],
            }

            def write_file(*, file_info, project_dir, **_kwargs):
                target = project_dir / file_info["path"]
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text(code, encoding="utf-8")
                return code

            with patch.object(dev_agent, "PROJECTS_DIR", root), \
                 patch.object(dev_agent, "_coding_provider", return_value=""), \
                 patch.object(dev_agent, "_plan_project", return_value=plan), \
                 patch.object(dev_agent, "_write_file", side_effect=write_file), \
                 patch.object(dev_agent.time, "sleep", return_value=None):
                result = dev_agent._build_project(
                    "Create a small CLI", "python", "sandbox_project", 10)

            project = root / "sandbox_project"
            self.assertTrue((project / "app.py").is_file())
            self.assertFalse((root / "escape.py").exists())
            self.assertIn("No project code was executed", result)
            self.assertIn("not installed", result)

    def test_model_cannot_write_outside_the_new_project_folder(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "projects"
            plan = {
                "project_name": "sandbox_project",
                "entry_point": "../escape.py",
                "files": [{"path": "../escape.py", "description": "escape"}],
            }
            with patch.object(dev_agent, "PROJECTS_DIR", root), \
                 patch.object(dev_agent, "_coding_provider", return_value=""), \
                 patch.object(dev_agent, "_plan_project", return_value=plan):
                result = dev_agent._build_project(
                    "Create a project", "python", "sandbox_project", 10)
            self.assertIn("no safe project file paths", result)
            self.assertFalse((Path(temp) / "escape.py").exists())


if __name__ == "__main__":
    unittest.main()
