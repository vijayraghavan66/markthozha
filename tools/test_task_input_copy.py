"""Task input copies preserve duplicate names and enforce total size bounds."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from core.tasks.engine import TaskEngine


class TaskInputCopyTests(unittest.TestCase):
    def test_delegated_project_artifacts_keep_relative_import_layout(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            engine = TaskEngine(root / "tasks", root / "reports", [], autostart=False)
            parent = engine.start("Coordinate the project", deliver="silent")
            candidate = engine.store.workdir(parent["id"]) / "delegates" / "coder-child"
            sources = {
                "src/segment.js": "export const segment = 42;\n",
                "bin/segment.js": "import { segment } from '../src/segment.js';\n",
                "tests/segment.test.js": "import { segment } from '../src/segment.js';\n",
            }
            source_paths = []
            for relative, content in sources.items():
                path = candidate / relative
                path.parent.mkdir(parents=True, exist_ok=True)
                path.write_text(content, encoding="utf-8")
                source_paths.append(path)

            copied = engine._copy_inputs("verifier-task", source_paths)
            self.assertEqual(copied, [
                "inputs/src/segment.js",
                "inputs/bin/segment.js",
                "inputs/tests/segment.test.js",
            ])
            inputs = engine.store.workdir("verifier-task") / "inputs"
            for relative, content in sources.items():
                self.assertEqual((inputs / relative).read_text(encoding="utf-8"), content)
            self.assertFalse((inputs / "segment.js").exists())

    def test_duplicate_basenames_are_preserved_under_distinct_paths(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            first = root / "one" / "report.txt"
            second = root / "two" / "report.txt"
            first.parent.mkdir(); second.parent.mkdir()
            first.write_text("first", encoding="utf-8")
            second.write_text("second", encoding="utf-8")
            engine = TaskEngine(root / "tasks", root / "reports", [], autostart=False)
            copied = engine._copy_inputs("task1", [first, second])
            folder = engine.store.workdir("task1") / "inputs"
            self.assertEqual(copied, ["inputs/report.txt", "inputs/report__2.txt"])
            self.assertEqual((folder / "report.txt").read_text(), "first")
            self.assertEqual((folder / "report__2.txt").read_text(), "second")

    def test_combined_size_limit_and_symlinks_are_enforced(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp)
            files = []
            for name, content in (("a.txt", "123456"), ("b.txt", "abcdef")):
                path = root / name
                path.write_text(content, encoding="utf-8")
                files.append(path)
            link = root / "link.txt"
            link.symlink_to(files[0])
            engine = TaskEngine(root / "tasks", root / "reports", [], autostart=False,
                                log=lambda _msg: None)
            with patch("core.tasks.engine.MAX_TASK_INPUT_BYTES", 8):
                copied = engine._copy_inputs("task2", [files[0], files[1], link])
            self.assertEqual(copied, ["inputs/a.txt"])
            self.assertEqual((engine.store.workdir("task2") / copied[0]).read_text(), "123456")


if __name__ == "__main__":
    unittest.main()
