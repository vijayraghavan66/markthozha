"""Owner-only task storage tests, including default umask 022 behavior."""
from __future__ import annotations

import os
import tempfile
import unittest
from pathlib import Path

from core.tasks.engine import TaskEngine
from core.tasks.store import TaskStore, write_private_text
from core.tasks.tools import TaskTools


@unittest.skipIf(os.name == "nt", "POSIX permission bits are not Windows ACLs")
class PrivateTaskStorageTests(unittest.TestCase):
    def test_task_turn_workspace_tool_report_and_research_writes_are_private(self):
        old_umask = os.umask(0o022)
        try:
            with tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                tasks = root / "tasks"
                store = TaskStore(tasks)
                task = {"id": "task1", "created": 1, "status": "queued"}
                store.create(task)
                store.save_turns("task1", [{"role": "user", "text": "private"}])
                workspace = store.workdir("task1")
                tool = TaskTools(workspace, ["write_file", "notes"], log=lambda _msg: None)
                tool.execute("write_file", {"path": "nested/output.txt", "content": "private"})
                tool.execute("notes", {"action": "add", "text": "private note"})
                research_pages = workspace / "research" / "pages"
                write_private_text(research_pages / "page.txt", "private page")

                agents = root / "agents"
                agents.mkdir()
                engine = TaskEngine(tasks, root / "reports", [agents], autostart=False)
                report = engine._write_report({
                    "id": "task1", "title": "private", "agent": "general",
                    "task": "private task", "created": 1, "started": 1,
                    "used": {"seconds": 1, "rounds": 1}}, "private result")

                expected_dirs = [tasks, workspace, workspace / "files",
                                 workspace / "files" / "nested", workspace / "research",
                                 research_pages, root / "reports"]
                for path in expected_dirs:
                    self.assertEqual(path.stat().st_mode & 0o777, 0o700, str(path))
                expected_files = [tasks / "task1.json", tasks / "task1.turns.json",
                                  workspace / "files" / "nested" / "output.txt",
                                  workspace / "notes.md", research_pages / "page.txt", report]
                for path in expected_files:
                    self.assertEqual(path.stat().st_mode & 0o777, 0o600, str(path))
        finally:
            os.umask(old_umask)

    def test_startup_repairs_existing_loose_task_tree_modes(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / "tasks"
            root.mkdir(mode=0o755)
            workspace = root / "task1"
            workspace.mkdir(mode=0o755)
            data = root / "task1.json"
            data.write_text('{"id":"task1","status":"done"}', encoding="utf-8")
            artifact = workspace / "output.txt"
            artifact.write_text("private", encoding="utf-8")
            for path in (root, workspace):
                path.chmod(0o755)
            for path in (data, artifact):
                path.chmod(0o644)
            TaskStore(root)
            self.assertEqual(root.stat().st_mode & 0o777, 0o700)
            self.assertEqual(workspace.stat().st_mode & 0o777, 0o700)
            self.assertEqual(data.stat().st_mode & 0o777, 0o600)
            self.assertEqual(artifact.stat().st_mode & 0o777, 0o600)


if __name__ == "__main__":
    unittest.main()
