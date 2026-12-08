"""A model plan cannot trigger host dependency installation or execution."""
from __future__ import annotations

import tempfile
import unittest
import hashlib
from pathlib import Path
from unittest.mock import patch

from actions import dev_agent
from core import codex_workspace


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

    def test_status_lists_only_resumable_codex_checkpoints(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "projects"
            project = root / "portfolio"
            project.mkdir(parents=True)
            instruction = "Build a portfolio"
            codex_workspace._write_checkpoint(project, {
                "schema": 1, "project_name": project.name, "instruction": instruction,
                "request_sha256": hashlib.sha256(instruction.encode()).hexdigest(),
                "attempts": 1, "status": "resumable", "resume_available": True,
                "partial_files": ["index.html"], "updated": 1.0,
            }, root)
            with patch.object(dev_agent, "PROJECTS_DIR", root), \
                    patch.object(dev_agent, "_job_snapshot", return_value={}):
                result = dev_agent._status_report()
            self.assertIn("Resumable Codex builds: portfolio", result)
            self.assertIn("1 partial files", result)

    def test_resume_mode_reuses_only_a_named_supported_checkpoint(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "projects"
            project = root / "portfolio"
            project.mkdir(parents=True)
            instruction = "Build a portfolio"
            codex_workspace._write_checkpoint(project, {
                "schema": 1, "project_name": project.name, "instruction": instruction,
                "request_sha256": hashlib.sha256(instruction.encode()).hexdigest(),
                "attempts": 1, "status": "resumable", "resume_available": True,
                "partial_files": ["index.html"], "updated": 1.0,
            }, root)
            with patch.object(dev_agent, "PROJECTS_DIR", root), \
                    patch.object(dev_agent, "_run_job", return_value="resume queued") as run:
                result = dev_agent._start_resume("portfolio")
                self.assertEqual(result, "resume queued")
                job = run.call_args.args[0]
                with patch.object(dev_agent, "_build_project_with_codex", return_value="resumed") as build:
                    self.assertEqual(job(), "resumed")
                    build.assert_called_once_with("", "portfolio", 600,
                                                  player=None, resume=True)
            if dev_agent._job_lock.locked():
                dev_agent._job_lock.release()

    def test_model_cannot_choose_a_shorter_codex_wall_clock_timeout(self):
        with patch.object(dev_agent, "_coding_provider", return_value="codex_cli"), \
                patch.object(dev_agent, "_start_build", return_value="started") as start:
            result = dev_agent.dev_agent({"mode": "build", "description": "Build a portfolio",
                                          "timeout": 120})
        self.assertEqual(result, "started")
        self.assertEqual(start.call_args.args[3], 600)
        self.assertNotIn("timeout", dev_agent.TOOL["parameters"]["properties"])


if __name__ == "__main__":
    unittest.main()
