"""React/Vite builds are selected, labeled, and previewed from verified output."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from actions import dev_agent
from core.codex_verifier import Verification
from core.codex_workspace import WorkspaceResult


class DevAgentReactProfileTests(unittest.TestCase):
    def test_react_candidate_builds_in_fixed_profile_and_previews_verified_artifact(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "projects"
            project = root / "portfolio"
            artifact_dir = ".thozha-build/sourcehash-outputhash"
            output = project / artifact_dir
            output.mkdir(parents=True)
            (output / "index.html").write_text("<h1>Built</h1>", encoding="utf-8")
            (project / "index.html").write_text(
                '<div id="root"></div><script type="module" src="/src/main.tsx"></script>',
                encoding="utf-8")
            (project / "src").mkdir(parents=True)
            (project / "src" / "main.tsx").write_text("import React from 'react';\n", encoding="utf-8")
            (project / "src" / "App.tsx").write_text("export default () => <h1>Ready</h1>;\n",
                                                       encoding="utf-8")
            called = {}
            statuses = []

            def build(candidate, *_args, **_kwargs):
                candidate.mkdir(parents=True, exist_ok=True)
                for rel in ("index.html", "src/main.tsx", "src/App.tsx"):
                    target = candidate / rel
                    target.parent.mkdir(parents=True, exist_ok=True)
                    target.write_text((project / rel).read_text(encoding="utf-8"), encoding="utf-8")
                return WorkspaceResult(files=("index.html", "src/main.tsx", "src/App.tsx"),
                                       elapsed_seconds=0.2)

            def verify(candidate, profile, **_kwargs):
                called["profile"] = profile
                called["candidate"] = candidate
                return Verification(True, "fixed React/Vite build command", 0, "a" * 64,
                                    1.25, "build passed; browser behavior unverified", 3,
                                    artifact_dir=artifact_dir,
                                    artifacts=(f"{artifact_dir}/index.html",))

            def status(status=None, **_kwargs):
                if status:
                    statuses.append(status)

            with patch.object(dev_agent, "PROJECTS_DIR", root), \
                 patch.object(dev_agent, "_update", side_effect=status), \
                 patch("memory.config_manager.get_provider_config", return_value={"model": "gpt-6-luna"}), \
                 patch("core.codex_workspace.build_project", side_effect=build), \
                 patch("core.codex_verifier.verify_candidate", side_effect=verify), \
                 patch.object(dev_agent, "_verify_browser_artifact", return_value={
                     "status": "unavailable", "passed": False,
                     "summary": "Playwright is not installed; browser behavior remains unverified."}) as browser_check, \
                 patch.object(dev_agent, "_start_static_preview", return_value="http://127.0.0.1:1234/") as preview:
                result = dev_agent._build_project_with_codex("Build a React portfolio", "portfolio", 60)

            self.assertEqual(called["profile"], "react_vite_build")
            self.assertEqual(called["candidate"], project)
            self.assertIn("built", statuses)
            self.assertIn("browser behavior remains unverified", result)
            self.assertIn(f"Build artifacts: {artifact_dir}", result)
            browser_check.assert_called_once_with(project / artifact_dir, None)
            self.assertEqual(preview.call_args.args[0], project / artifact_dir)

    def test_static_website_is_marked_smoke_passed_only_after_browser_smoke(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "projects"
            project = root / "site"

            def build(candidate, *_args, **_kwargs):
                candidate.mkdir(parents=True, exist_ok=True)
                (candidate / "index.html").write_text("<h1>Portfolio</h1>", encoding="utf-8")
                return WorkspaceResult(files=("index.html",), elapsed_seconds=0.1)

            statuses = []
            updates = []
            browser_result = {
                "status": "passed", "passed": True,
                "summary": "Browser smoke acceptance passed.",
                "report_path": str(root / ".thozha-browser-acceptance/site/report.json"),
                "screenshots": [str(root / ".thozha-browser-acceptance/site/mobile.png")],
            }

            def update(status=None, **kwargs):
                updates.append(kwargs)
                if status:
                    statuses.append(status)

            with patch.object(dev_agent, "PROJECTS_DIR", root), \
                 patch.object(dev_agent, "_coding_provider", return_value="codex_cli@gpt"), \
                 patch.object(dev_agent, "_update", side_effect=update), \
                 patch("core.codex_workspace.build_project", side_effect=build), \
                 patch.object(dev_agent, "_start_static_preview", return_value="http://127.0.0.1:4321/"), \
                 patch.object(dev_agent, "_verify_browser_artifact", return_value=browser_result) as browser_check:
                result = dev_agent._build_project_with_codex("Build a portfolio", "site", 60)

            browser_check.assert_called_once_with(project, None)
            self.assertIn("browser_smoke_passed", statuses)
            self.assertIn("Headless browser smoke acceptance passed", result)
            self.assertIn("mobile.png", result)
            self.assertTrue(any(row.get("verification", {}).get("browser_acceptance", {}).get("passed")
                                for row in updates))

    def test_preview_selection_prefers_latest_verified_build(self):
        with tempfile.TemporaryDirectory() as temp:
            project = Path(temp) / "site"
            old = project / ".thozha-build" / "old"
            new = project / ".thozha-build" / "new"
            old.mkdir(parents=True); new.mkdir(parents=True)
            (old / "index.html").write_text("old", encoding="utf-8")
            (new / "index.html").write_text("new", encoding="utf-8")
            (old / "index.html").touch()
            (new / "index.html").touch()
            import os
            os.utime(old, (10, 10))
            os.utime(new, (20, 20))
            self.assertEqual(dev_agent._preferred_preview_dir(project), new)


if __name__ == "__main__":
    unittest.main()
