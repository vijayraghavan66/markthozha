"""Focused checks for independent project acceptance; no real CLI is started."""
from __future__ import annotations

import io
import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from core import codex_verifier as verifier


class _Proc:
    def __init__(self, output: bytes, argv: list[str]):
        self.stdout = io.BytesIO(output)
        self.stdin = io.BytesIO()
        self.returncode = 0
        self.pid = 12345
        self.terminated = False
        result_path = Path(argv[argv.index("--output-last-message") + 1])
        result_path.write_text(json.dumps({"passed": True, "command": "a command was recorded",
                                          "summary": "1 passed"}), encoding="utf-8")

    def poll(self):
        return self.returncode

    def wait(self, timeout=None):
        return self.returncode

    def terminate(self):
        self.terminated = True
        self.returncode = -15

    def kill(self):
        self.terminated = True
        self.returncode = -9


class CodexVerifierTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name) / "projects"
        self.root.mkdir()
        self.candidate = self.root / "sample"
        self.candidate.mkdir()
        self.python_bin = "/opt/homebrew/bin/python3.14"
        self.command = verifier._test_command(self.python_bin)
        (self.candidate / "app.py").write_text("def answer(): return 351\n", encoding="utf-8")
        tests = self.candidate / "tests"
        tests.mkdir()
        (tests / "test_app.py").write_text("def test_answer(): assert 27 * 13 == 351\n",
                                           encoding="utf-8")

    def tearDown(self):
        self.temp.cleanup()

    def _events(self, command: str, exit_code: int, status: str = "completed") -> bytes:
        return (json.dumps({"type": "item.completed", "item": {
            "type": "command_execution", "command": command,
            "exit_code": exit_code, "status": status,
        }}) + "\n" + json.dumps({"type": "turn.completed"}) + "\n").encode()

    def test_accepts_only_exact_successful_pytest_command_event(self):
        wrapped = "/bin/bash -lc " + json.dumps(self.command)
        self.assertTrue(verifier._matches_test_command(wrapped, self.command))
        self.assertFalse(verifier._matches_test_command("python3 -m pytest -q", self.command))
        self.assertFalse(verifier._matches_test_command(self.command + "; touch x", self.command))

    def test_fixed_runtime_commands_include_limits_and_no_install_step(self):
        node = verifier._node_command("/opt/homebrew/bin/node")
        tsc = verifier._tsc_command("/opt/homebrew/lib/node_modules/typescript/bin/tsc",
                                    "/opt/homebrew/bin/node")
        self.assertIn("ulimit -t 45 -f 16384 -n 64", node)
        self.assertIn("--max-old-space-size=1024 --test", node)
        self.assertIn("/opt/homebrew/bin/node --max-old-space-size=1024 /opt/homebrew/lib/node_modules/typescript/bin/tsc --noEmit --pretty false --project tsconfig.json", tsc)
        self.assertNotIn("npm install", node + tsc)

    def test_success_requires_actual_command_event_and_unchanged_source(self):
        events = self._events("/bin/bash -lc " + json.dumps(self.command), 0)
        captured = {}

        def popen(argv, **kwargs):
            captured.update(argv=argv, **kwargs)
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(
                self.candidate, approved=True, approved_root=self.root)

        self.assertTrue(result.passed)
        self.assertEqual(result.exit_code, 0)
        self.assertEqual(result.command, self.command)
        self.assertEqual(len(result.source_sha256), 64)
        self.assertIn("workspace-only", result.summary)
        self.assertIn("permissions.workspace_only.network.enabled=false", captured["argv"])
        self.assertEqual(Path(captured["cwd"]).parent, self.root.resolve())
        self.assertEqual((self.candidate / "app.py").read_text(), "def answer(): return 351\n")

    def test_failed_exit_is_never_reported_as_verified(self):
        events = self._events("/bin/bash -lc " + json.dumps(self.command), 1, "failed")

        def popen(argv, **kwargs):
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(
                self.candidate, approved=True, approved_root=self.root)
        self.assertFalse(result.passed)
        self.assertEqual(result.exit_code, 1)

    def test_refuses_missing_tests_or_unapproved_paths(self):
        (self.candidate / "tests" / "test_app.py").unlink()
        (self.candidate / "tests").rmdir()
        with self.assertRaises(verifier.VerifierError):
            verifier.verify_python_candidate(self.candidate, approved=True, approved_root=self.root)
        with self.assertRaises(verifier.VerifierError):
            verifier.verify_python_candidate(self.candidate, approved=False, approved_root=self.root)

    def test_secret_files_are_not_copied_into_verifier_workspace(self):
        from core.codex_verifier import _copy_candidate
        (self.candidate / ".env.local").write_text("SECRET=not-in-stage", encoding="utf-8")
        (self.candidate / "private.key").write_text("not-in-stage", encoding="utf-8")
        (self.candidate / "config").mkdir()
        (self.candidate / "config" / "api_keys.json").write_text(
            '{"gemini_api_key":"not-in-stage"}', encoding="utf-8")
        (self.candidate / ".npmrc").write_text("//registry.example/:_authToken=not-in-stage",
                                                encoding="utf-8")
        aws = self.candidate / ".aws"
        aws.mkdir()
        (aws / "credentials").write_text("[default]\naws_secret_access_key=not-in-stage",
                                         encoding="utf-8")
        with tempfile.TemporaryDirectory(dir=self.root) as temp:
            manifest, count, _size = _copy_candidate(self.candidate, Path(temp))
            self.assertNotIn(".env.local", manifest)
            self.assertNotIn("private.key", manifest)
            self.assertNotIn("config/api_keys.json", manifest)
            self.assertNotIn(".npmrc", manifest)
            self.assertNotIn(".aws/credentials", manifest)
            self.assertEqual(count, 2)

    def test_node_builtin_tests_are_independently_executed(self):
        (self.candidate / "app.py").unlink()
        (self.candidate / "tests" / "test_app.py").unlink()
        (self.candidate / "src.js").write_text("export const answer = 351;\n", encoding="utf-8")
        (self.candidate / "tests" / "answer.test.js").write_text(
            'import test from "node:test";\nimport assert from "node:assert/strict";\n'
            'import { answer } from "../src.js";\ntest("answer", () => assert.equal(answer, 351));\n',
            encoding="utf-8")
        expected = verifier._node_command("/opt/homebrew/bin/node")
        events = self._events("/bin/bash -lc " + json.dumps(expected), 0)

        def popen(argv, **kwargs):
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(self.candidate, "node_test", approved=True,
                                               approved_root=self.root)
        self.assertTrue(result.passed)
        self.assertIn("--test", result.command)

    def test_typescript_compiler_check_is_not_reported_as_application_test(self):
        (self.candidate / "app.py").unlink()
        (self.candidate / "tests" / "test_app.py").unlink()
        (self.candidate / "tsconfig.json").write_text('{"compilerOptions":{}}', encoding="utf-8")
        (self.candidate / "app.ts").write_text("export const answer: number = 351;\n", encoding="utf-8")
        expected = verifier._tsc_command("/opt/homebrew/lib/node_modules/typescript/bin/tsc",
                                         "/opt/homebrew/bin/node")
        events = self._events("/bin/bash -lc " + json.dumps(expected), 0)

        def popen(argv, **kwargs):
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._tsc_binary", return_value="/opt/homebrew/lib/node_modules/typescript/bin/tsc"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(self.candidate, "typescript_check", approved=True,
                                               approved_root=self.root)
        self.assertTrue(result.passed)
        self.assertIn("--noEmit", result.command)
        self.assertNotIn("build", result.summary.lower())


if __name__ == "__main__":
    unittest.main()
