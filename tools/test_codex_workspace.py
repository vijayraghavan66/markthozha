"""Focused safety tests for the Codex workspace runner; no CLI is executed."""
from __future__ import annotations

import io
import json
import os
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from core import codex_workspace as cw


class _FakeProcess:
    def __init__(self, output: bytes, *, never_exit: bool = False):
        self.stdout = io.BytesIO(output)
        self.stdin = io.BytesIO()
        self.returncode = None if never_exit else 0
        self.terminated = False
        self._never_exit = never_exit

    def poll(self):
        if self._never_exit:
            return None
        return self.returncode

    def wait(self, timeout=None):
        if self._never_exit and not self.terminated:
            raise TimeoutError()
        self.returncode = self.returncode if self.returncode is not None else -15
        return self.returncode

    def terminate(self):
        self.terminated = True
        self.returncode = -15

    def kill(self):
        self.terminated = True
        self.returncode = -9


class CodexWorkspaceTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "projects"
        self.root.mkdir()
        self.target = self.root / "sample_project"

    def tearDown(self):
        self.temp.cleanup()

    def test_refuses_unapproved_nonempty_and_outside_workspace(self):
        with self.assertRaises(cw.CodexWorkspaceRefused):
            cw._validate_workspace(self.target, False, self.root)

        self.target.mkdir()
        (self.target / "keep.txt").write_text("preserve")
        with self.assertRaises(cw.CodexWorkspaceRefused):
            cw._validate_workspace(self.target, True, self.root)

        with self.assertRaises(cw.CodexWorkspaceRefused):
            cw._validate_workspace(Path(self.temp.name) / "outside", True, self.root)

    def test_invokes_authenticated_cli_in_workspace_and_redacts_events(self):
        self.target.mkdir()
        output = b"".join(json.dumps(row).encode() + b"\n" for row in (
            {"type": "turn.started"},
            {"type": "item.completed", "item": {"text": "PRIVATE SOURCE SECRET"}},
            {"type": "turn.completed"},
        ))
        proc = _FakeProcess(output)
        captured = {}

        def popen(argv, **kwargs):
            captured.update(argv=argv, **kwargs)
            Path(kwargs["cwd"], "README.md").write_text("Project instructions")
            return proc

        logs = []
        with patch.object(cw, "_find_codex", return_value="/opt/codex/bin/codex"), \
             patch.object(cw, "configured_model", return_value="gpt-6-luna"), \
             patch.object(cw.subprocess, "Popen", side_effect=popen), \
             patch.dict(os.environ, {"OPENAI_API_KEY": "do-not-inherit",
                                     "CODEX_HOME": "/private/codex-home"}, clear=False):
            result = cw.build_project(
                self.target, "Build a tiny project", approved=True,
                approved_root=self.root, progress=logs.append)

        argv = captured["argv"]
        self.assertIn('default_permissions="workspace_only"', argv)
        self.assertIn('permissions.workspace_only.filesystem={":root"="deny",":minimal"="read",":workspace_roots"={"."="write"},":tmpdir"="deny",":slash_tmp"="deny"}', argv)
        self.assertIn("permissions.workspace_only.network.enabled=false", argv)
        self.assertIn("--config", argv)
        self.assertIn('approval_policy="never"', argv)
        self.assertIn("--strict-config", argv)
        self.assertIn("--model", argv)
        self.assertIn("gpt-6-luna", argv)
        self.assertIn("--json", argv)
        self.assertIn("--ephemeral", argv)
        self.assertIn("--ignore-user-config", argv)
        self.assertEqual(Path(captured["cwd"]), self.target.resolve())
        self.assertEqual(captured["env"]["CODEX_HOME"], "/private/codex-home")
        self.assertEqual(captured["env"]["HOME"], "/private/codex-home")
        self.assertNotIn("OPENAI_API_KEY", captured["env"])
        self.assertNotIn("Build a tiny project", argv)
        self.assertEqual(result.files, ("README.md",))
        self.assertTrue(logs)
        self.assertNotIn("PRIVATE SOURCE SECRET", " ".join(logs))
        self.assertNotIn("PRIVATE SOURCE SECRET", str(result))

    def test_configured_model_reads_only_model_field(self):
        from providers.llm_codex_cli import configured_model
        with tempfile.TemporaryDirectory() as temp:
            codex_home = Path(temp)
            (codex_home / "config.toml").write_text(
                'model = "gpt-6-luna"\n[api]\nsecret = "never-read-or-printed"\n',
                encoding="utf-8")
            with patch.dict(os.environ, {"CODEX_HOME": str(codex_home)}):
                self.assertEqual(configured_model(), "gpt-6-luna")
                self.assertEqual(configured_model("bad model id"), "")

    def test_bounds_jsonl_line_and_total_output(self):
        p = _FakeProcess(b"x" * 20 + b"\n")
        with self.assertRaises(cw.CodexWorkspaceError):
            cw._pump_process(p, timeout=2, cancel_event=threading.Event(),
                             progress=None, max_line_bytes=10,
                             max_output_bytes=100)
        self.assertTrue(p.terminated)

        p = _FakeProcess((b"x\n" * 20))
        with self.assertRaises(cw.CodexWorkspaceError):
            cw._pump_process(p, timeout=2, cancel_event=threading.Event(),
                             progress=None, max_line_bytes=10,
                             max_output_bytes=5)
        self.assertTrue(p.terminated)

    def test_timeout_and_cancellation_terminate_child(self):
        p = _FakeProcess(b"", never_exit=True)
        with self.assertRaises(cw.CodexWorkspaceTimeout):
            cw._pump_process(p, timeout=1, cancel_event=threading.Event(),
                             progress=None)
        self.assertTrue(p.terminated)

        p = _FakeProcess(b"", never_exit=True)
        cancelled = threading.Event()
        cancelled.set()
        with self.assertRaises(cw.CodexWorkspaceCancelled):
            cw._pump_process(p, timeout=20, cancel_event=cancelled,
                             progress=None)
        self.assertTrue(p.terminated)


if __name__ == "__main__":
    unittest.main()
