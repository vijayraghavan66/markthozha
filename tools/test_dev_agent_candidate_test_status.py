"""Candidate-authored tests are never reported as independent behavior approval."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from actions import dev_agent
from core.codex_verifier import Verification
from core.codex_workspace import WorkspaceResult


class CandidateTestStatusTests(unittest.TestCase):
    def test_python_candidate_tests_produce_tested_not_verified_status(self):
        with tempfile.TemporaryDirectory() as temp:
            projects = Path(temp) / "projects"
            statuses = []

            def build(project, *_args, **_kwargs):
                project.mkdir(parents=True)
                (project / "app.py").write_text("def answer(): return 351\n", encoding="utf-8")
                (project / "test_app.py").write_text(
                    "def test_answer(): assert True\n", encoding="utf-8")
                return WorkspaceResult(files=("app.py", "test_app.py"), elapsed_seconds=0.1)

            def verify(*_args, **_kwargs):
                return Verification(True, "fixed pytest command", 0, "a" * 64, 0.5,
                                    "candidate tests passed", 2, tests_run=1,
                                    tests_passed=1, test_origin="candidate")

            with patch.object(dev_agent, "PROJECTS_DIR", projects), \
                    patch.object(dev_agent, "_update",
                                 side_effect=lambda status=None, **_kw: statuses.append(status)), \
                    patch("memory.config_manager.get_provider_config", return_value={"model": ""}), \
                    patch("core.codex_workspace.build_project", side_effect=build), \
                    patch("core.codex_verifier.verify_candidate", side_effect=verify), \
                    patch.object(dev_agent, "_start_static_preview", return_value=""):
                result = dev_agent._build_project_with_codex("Build a calculator", "calculator", 60)

        self.assertIn("tested", statuses)
        self.assertNotIn("verified", statuses)
        self.assertIn("Candidate-authored tests passed", result)
        self.assertIn("does not independently verify the requested behavior", result)


if __name__ == "__main__":
    unittest.main()
