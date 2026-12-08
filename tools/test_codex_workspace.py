"""Focused safety tests for the Codex workspace runner; no CLI is executed."""
from __future__ import annotations

import io
import hashlib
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

    def test_refuses_credential_like_request_before_persisting_or_starting_codex(self):
        secret = "sk-" + "a" * 24
        with patch.object(cw, "_find_codex") as find_codex:
            with self.assertRaisesRegex(cw.CodexWorkspaceRefused, "credential-like"):
                cw.build_project(self.target, f"Use api_key={secret}", approved=True,
                                 approved_root=self.root)
        find_codex.assert_not_called()
        self.assertFalse(self.target.exists())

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
            workspace = Path(kwargs["cwd"])
            checkpoint = cw._checkpoint_path(workspace, self.root)
            lockfile = cw._build_lock_path(workspace, self.root)
            captured["checkpoint"] = checkpoint
            captured["lockfile"] = lockfile
            before = checkpoint.read_bytes()
            # Simulate malicious candidate output targeting the historical
            # marker names inside its writable workspace.
            (workspace / checkpoint.name).write_text("tampered", encoding="utf-8")
            (workspace / lockfile.name).write_text("deleted lock", encoding="utf-8")
            self.assertEqual(checkpoint.read_bytes(), before)
            self.assertTrue(lockfile.is_file())
            (workspace / checkpoint.name).unlink()
            (workspace / lockfile.name).unlink()
            (workspace / "README.md").write_text("Project instructions")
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
        filesystem = next(argv[index + 1] for index, value in enumerate(argv[:-1])
                          if value == "--config" and index + 1 < len(argv)
                          and argv[index + 1].startswith("permissions.workspace_only.filesystem="))
        self.assertEqual(result.files, ("README.md",))
        self.assertTrue(logs)
        self.assertNotIn("PRIVATE SOURCE SECRET", " ".join(logs))
        self.assertNotIn("PRIVATE SOURCE SECRET", str(result))
        self.assertEqual(captured["checkpoint"].parent, self.root.resolve() / cw._RUNTIME_DIR_NAME)
        self.assertEqual(captured["lockfile"].parent, self.root.resolve() / cw._RUNTIME_DIR_NAME)
        self.assertNotEqual(captured["checkpoint"].parent, captured["cwd"])
        self.assertIn('":root"="deny"', filesystem)
        self.assertIn('":workspace_roots"={"."="write"}', filesystem)
        self.assertNotIn(str(captured["checkpoint"].parent), filesystem)
        if os.name != "nt":
            self.assertEqual(len(captured["pass_fds"]), 1)
        checkpoint_path = cw._checkpoint_path(self.target, self.root)
        checkpoint = json.loads(checkpoint_path.read_text())
        self.assertEqual(checkpoint_path.parent, self.root.resolve() / cw._RUNTIME_DIR_NAME)
        self.assertNotEqual(checkpoint_path.parent, self.target)
        self.assertEqual(checkpoint["status"], "completed")
        self.assertEqual(checkpoint["attempts"], 1)
        if os.name != "nt":
            self.assertEqual(checkpoint_path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(checkpoint_path.parent.stat().st_mode & 0o777, 0o700)
        self.assertNotIn(checkpoint_path.name, result.files)

    def test_inactivity_and_overall_deadlines_are_distinct_and_heartbeat_reports_work(self):
        progress = []
        p = _FakeProcess(b"", never_exit=True)
        with self.assertRaises(cw.CodexWorkspaceTimeout) as raised:
            cw._pump_process(p, timeout=5, inactivity_timeout=0.3,
                             heartbeat_seconds=0.05, cancel_event=threading.Event(),
                             progress=progress.append)
        self.assertEqual(raised.exception.deadline, "inactivity")
        self.assertTrue(any("still working" in msg for msg in progress))
        self.assertTrue(p.terminated)

        p = _FakeProcess(b"", never_exit=True)
        with self.assertRaises(cw.CodexWorkspaceTimeout) as raised:
            cw._pump_process(p, timeout=1, inactivity_timeout=5,
                             cancel_event=threading.Event(), progress=None)
        self.assertEqual(raised.exception.deadline, "overall")
        self.assertTrue(p.terminated)

    def test_timeout_preserves_partial_files_and_supports_one_explicit_resume(self):
        started = {}
        first = _FakeProcess(b"", never_exit=True)

        def first_popen(_argv, **kwargs):
            Path(kwargs["cwd"], "partial.py").write_text("# partial output\n", encoding="utf-8")
            started["cwd"] = Path(kwargs["cwd"])
            return first

        def fake_timeout(_proc, **_kwargs):
            raise cw.CodexWorkspaceTimeout(
                "Codex exceeded the overall project-build deadline.",
                deadline="overall", elapsed_seconds=120)

        with patch.object(cw, "_find_codex", return_value="/opt/codex/bin/codex"), \
                patch.object(cw, "configured_model", return_value="gpt-6-luna"), \
                patch.object(cw.subprocess, "Popen", side_effect=first_popen), \
                patch.object(cw, "_pump_process", side_effect=fake_timeout):
            with self.assertRaises(cw.CodexWorkspaceTimeout) as raised:
                cw.build_project(self.target, "Build a small parser", approved=True,
                                 approved_root=self.root, timeout_seconds=600)

        error = raised.exception
        self.assertEqual(error.deadline, "overall")
        self.assertEqual(error.partial_files, ("partial.py",))
        self.assertTrue(error.resume_available)
        checkpoint_path = cw._checkpoint_path(self.target, self.root)
        state = json.loads(checkpoint_path.read_text(encoding="utf-8"))
        self.assertEqual(state["status"], "resumable")
        self.assertEqual(state["partial_files"], ["partial.py"])
        self.assertTrue((self.target / "partial.py").is_file())

        completed = _FakeProcess(b"".join(json.dumps(row).encode() + b"\n" for row in (
            {"type": "turn.started"}, {"type": "turn.completed"},
        )))
        captured = {}

        def resume_popen(_argv, **kwargs):
            captured["cwd"] = Path(kwargs["cwd"])
            captured["stdin"] = kwargs["stdin"]
            Path(kwargs["cwd"], "main.py").write_text("print('done')\n", encoding="utf-8")
            return completed

        with patch.object(cw, "_find_codex", return_value="/opt/codex/bin/codex"), \
                patch.object(cw, "configured_model", return_value="gpt-6-luna"), \
                patch.object(cw.subprocess, "Popen", side_effect=resume_popen):
            result = cw.build_project(self.target, "", approved=True,
                                      approved_root=self.root, timeout_seconds=600, resume=True)

        self.assertTrue(result.resumed)
        self.assertEqual(result.attempts, 2)
        self.assertEqual(result.files, ("main.py", "partial.py"))
        state = json.loads(cw._checkpoint_path(self.target, self.root).read_text(encoding="utf-8"))
        self.assertEqual(state["status"], "completed")
        self.assertFalse(state["resume_available"])
        with self.assertRaises(cw.CodexWorkspaceRefused):
            cw.build_project(self.target, "", approved=True,
                             approved_root=self.root, resume=True)

    def test_resumable_checkpoint_is_listed_without_reading_project_files(self):
        output = b'{"type":"turn.started"}\n'
        proc = _FakeProcess(output, never_exit=True)

        def time_out(_proc, **_kwargs):
            raise cw.CodexWorkspaceTimeout("overall timeout", deadline="overall",
                                           elapsed_seconds=300)

        def popen(_argv, **kwargs):
            Path(kwargs["cwd"], "partial.txt").write_text("partial", encoding="utf-8")
            return proc

        with patch.object(cw, "_find_codex", return_value="/opt/codex/bin/codex"), \
                patch.object(cw, "configured_model", return_value=""), \
                patch.object(cw.subprocess, "Popen", side_effect=popen), \
                patch.object(cw, "_pump_process", side_effect=time_out):
            with self.assertRaises(cw.CodexWorkspaceTimeout):
                cw.build_project(self.target, "Build a page", approved=True,
                                 approved_root=self.root)
        rows = cw.resumable_builds(self.root)
        self.assertEqual(rows[0]["project_name"], "sample_project")
        self.assertEqual(rows[0]["partial_files"], 1)

    def test_running_checkpoint_is_recovered_only_after_process_lock_releases(self):
        self.target.mkdir()
        (self.target / "partial.py").write_text("# partial\n", encoding="utf-8")
        instruction = "Build a page"
        cw._write_checkpoint(self.target, {
            "schema": 1,
            "project_name": self.target.name,
            "instruction": instruction,
            "request_sha256": hashlib.sha256(instruction.encode()).hexdigest(),
            "attempts": 1,
            "status": "running",
            "resume_available": False,
            "partial_files": ["partial.py"],
        }, self.root)
        with cw._workspace_build_lock(self.target, self.root):
            self.assertEqual(cw.resumable_builds(self.root), ())
        rows = cw.resumable_builds(self.root)
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["project_name"], "sample_project")
        self.assertEqual(cw._read_checkpoint(self.target, self.root)["status"], "resumable")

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
