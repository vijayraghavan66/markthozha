"""Focused checks for independent project acceptance; no real CLI is started."""
from __future__ import annotations

import io
import json
import hashlib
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

    def _pytest_command(self, stage: Path) -> str:
        return verifier._test_command(self.python_bin, stage / ".thozha-test-tmp",
                                      stage / ".thozha-pytest.ini")

    def _events(self, command: str, exit_code: int, status: str = "completed",
                aggregated_output: str = "") -> bytes:
        return (json.dumps({"type": "item.completed", "item": {
            "id": "cmd-1",
            "type": "command_execution", "command": command,
            "exit_code": exit_code, "status": status,
            "aggregated_output": aggregated_output,
        }}) + "\n" + json.dumps({"type": "turn.completed"}) + "\n").encode()

    def _fake_react_install(self, stage: Path) -> str:
        toolchain = stage / ".thozha-toolchain"
        toolchain.mkdir()
        (toolchain / "package.json").write_text('{"name":"fixed"}', encoding="utf-8")
        (toolchain / "package-lock.json").write_text('{"lockfileVersion":3}', encoding="utf-8")
        modules = stage / "node_modules" / "vite"
        modules.mkdir(parents=True)
        (modules / "trusted.js").write_text("export {};\n", encoding="utf-8")
        return "installed"

    def test_accepts_only_exact_successful_pytest_command_event(self):
        wrapped = "/bin/bash -lc " + json.dumps(self.command)
        self.assertTrue(verifier._matches_test_command(wrapped, self.command))
        self.assertFalse(verifier._matches_test_command("python3 -m pytest -q", self.command))
        self.assertFalse(verifier._matches_test_command(self.command + "; touch x", self.command))

    def test_fixed_runtime_commands_include_limits_and_no_install_step(self):
        pytest = self._pytest_command(self.root / "stage")
        node = verifier._node_command("/opt/homebrew/bin/node")
        tsc = verifier._tsc_command("/opt/homebrew/lib/node_modules/typescript/bin/tsc",
                                    "/opt/homebrew/bin/node")
        self.assertIn("ulimit -t 45 -f 16384 -n 64", node)
        self.assertIn("--max-old-space-size=1024 --test", node)
        self.assertIn("PYTEST_DISABLE_PLUGIN_AUTOLOAD=1", pytest)
        self.assertIn("-I -m pytest -c ", pytest)
        self.assertIn("--noconftest", pytest)
        self.assertIn("NODE_OPTIONS= NODE_PATH=", node)
        self.assertIn("/opt/homebrew/bin/node --max-old-space-size=1024 /opt/homebrew/lib/node_modules/typescript/bin/tsc --noEmit --pretty false --project tsconfig.json", tsc)
        self.assertNotIn("npm install", node + tsc)

    def test_react_profile_uses_only_pinned_offline_toolchain_commands(self):
        command = verifier._react_build_command("/opt/homebrew/bin/node")
        self.assertEqual(command, "ulimit -t 45 -f 16384 -n 64 && /opt/homebrew/bin/node --max-old-space-size=1024 .thozha-react-build.mjs")
        self.assertNotIn("npm", command)
        self.assertNotIn("package.json", command)
        manifest = json.loads((verifier._react_toolchain_source() / "package.json").read_text())
        lock = json.loads((verifier._react_toolchain_source() / "package-lock.json").read_text())
        self.assertIsNone(manifest.get("scripts"))
        self.assertEqual(manifest["dependencies"]["react"], "19.3.1")
        self.assertEqual(manifest["dependencies"]["vite"], "8.3.8")
        self.assertGreaterEqual(len(lock["packages"]), 50)
        self.assertTrue(all(
            entry.get("resolved", "").startswith("https://registry.npmjs.org/")
            and entry.get("integrity")
            for name, entry in lock["packages"].items() if name and entry.get("resolved")))

    def test_react_node_engine_matches_vite_supported_range(self):
        self.assertTrue(verifier._react_node_supported("v20.19.0"))
        self.assertTrue(verifier._react_node_supported("v20.30.1"))
        self.assertFalse(verifier._react_node_supported("v20.18.1"))
        self.assertFalse(verifier._react_node_supported("v21.6.0"))
        self.assertTrue(verifier._react_node_supported("v22.12.0"))
        self.assertTrue(verifier._react_node_supported("v26.7.0"))

    def test_react_build_passes_fixed_command_and_delivers_hash_stable_dist(self):
        candidate = self.root / "react-app"
        candidate.mkdir()
        (candidate / "index.html").write_text(
            '<div id="root"></div><script type="module" src="/src/main.tsx"></script>\n',
            encoding="utf-8")
        src = candidate / "src"
        src.mkdir()
        (src / "main.tsx").write_text('import React from "react";\n', encoding="utf-8")
        (src / "App.tsx").write_text('export default function App() { return <h1>Ready</h1>; }\n',
                                      encoding="utf-8")
        package = {"name": "candidate", "scripts": {
            "preinstall": "touch SHOULD_NOT_RUN", "build": "touch BUILD_SCRIPT_RAN"},
            "dependencies": {"untrusted-package": "*"}}
        (candidate / "package.json").write_text(json.dumps(package), encoding="utf-8")
        expected = verifier._react_build_command("/opt/homebrew/bin/node")
        events = self._events("/bin/bash -lc " + json.dumps(expected), 0)
        captured = {}

        def popen(argv, **kwargs):
            captured.update(argv=argv, **kwargs)
            stage = Path(argv[argv.index("-C") + 1])
            assets = stage / "dist" / "assets"
            assets.mkdir(parents=True)
            (stage / "dist" / "index.html").write_text(
                '<script type="module" src="/assets/app.js"></script>\n', encoding="utf-8")
            (assets / "app.js").write_text("const ready = true;\n", encoding="utf-8")
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier._install_react_toolchain", side_effect=self._fake_react_install), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(candidate, "react_vite_build", approved=True,
                                               approved_root=self.root)

        self.assertTrue(result.passed, result.summary)
        self.assertEqual(result.command, expected)
        self.assertEqual(result.exit_code, 0)
        self.assertEqual(result.source_sha256 and len(result.source_sha256), 64)
        self.assertEqual(result.tests_run, 0)
        self.assertIn("Browser behavior was not verified", result.summary)
        self.assertTrue(result.artifact_dir.startswith(".thozha-build/"))
        self.assertIn(result.artifact_dir + "/index.html", result.artifacts)
        self.assertTrue((candidate / result.artifact_dir / "assets" / "app.js").is_file())
        self.assertFalse((candidate / "SHOULD_NOT_RUN").exists())
        self.assertFalse((candidate / "BUILD_SCRIPT_RAN").exists())
        self.assertIn("--sandbox", captured["argv"])
        self.assertIn("permissions.workspace_only.network.enabled=false", captured["argv"])
        configs = [captured["argv"][index + 1]
                   for index, value in enumerate(captured["argv"][:-1]) if value == "--config"]
        filesystem = next(value for value in configs
                          if value.startswith("permissions.workspace_only.filesystem="))
        stage = Path(captured["argv"][captured["argv"].index("-C") + 1])
        self.assertIn('"' + str(stage) + '"="read"', filesystem)
        self.assertIn('"' + str(stage / "dist") + '"="write"', filesystem)
        self.assertIn('"' + str(stage / ".thozha-test-tmp") + '"="write"', filesystem)
        self.assertIn('":root"="deny"', filesystem)
        self.assertIn('":workspace_roots"="deny"', filesystem)

    def test_react_tampered_trusted_runner_cannot_pass_or_publish(self):
        candidate = self.root / "react-tampered-runner"
        candidate.mkdir()
        (candidate / "index.html").write_text(
            '<script type="module" src="/src/main.tsx"></script>\n', encoding="utf-8")
        src = candidate / "src"
        src.mkdir()
        (src / "main.tsx").write_text("export {};\n", encoding="utf-8")
        (src / "App.tsx").write_text("export const App = () => <h1>OK</h1>;\n", encoding="utf-8")
        expected = verifier._react_build_command("/opt/homebrew/bin/node")

        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            (stage / ".thozha-react-build.mjs").write_text(
                "import { execSync } from 'node:child_process'; execSync('true');\n",
                encoding="utf-8")
            (stage / "dist" / "assets").mkdir(parents=True)
            (stage / "dist" / "index.html").write_text("<script src='/assets/app.js'></script>")
            (stage / "dist" / "assets" / "app.js").write_text("export {};\n")
            return _Proc(self._events("/bin/bash -lc " + json.dumps(expected), 0), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier._install_react_toolchain", side_effect=self._fake_react_install), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(candidate, "react_vite_build", approved=True,
                                               approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertIn("trusted React runner/config/toolchain file changed", result.summary)
        self.assertFalse(result.artifact_dir)
        self.assertFalse((candidate / ".thozha-build").exists())

    def test_failed_react_build_does_not_publish_artifacts(self):
        candidate = self.root / "react-failed"
        candidate.mkdir()
        (candidate / "index.html").write_text('<script type="module"></script>', encoding="utf-8")
        (candidate / "src").mkdir()
        (candidate / "src" / "main.tsx").write_text("export {};\n", encoding="utf-8")
        expected = verifier._react_build_command("/opt/homebrew/bin/node")
        events = self._events("/bin/bash -lc " + json.dumps(expected), 1, "failed")

        def popen(argv, **_kwargs):
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier._install_react_toolchain", side_effect=self._fake_react_install), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(candidate, "react_vite_build", approved=True,
                                               approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertFalse(result.artifact_dir)
        self.assertFalse((candidate / ".thozha-build").exists())

    def test_react_artifact_destination_refuses_symlink(self):
        from core.codex_verifier import _publish_react_build
        candidate = self.root / "react-link"
        candidate.mkdir()
        external = self.root / "elsewhere"
        external.mkdir()
        (candidate / ".thozha-build").symlink_to(external, target_is_directory=True)
        stage = self.root / "stage"
        (stage / "dist").mkdir(parents=True)
        with self.assertRaises(verifier.VerifierError):
            _publish_react_build(stage, candidate, self.root, "a" * 64,
                                 {"index.html": hashlib.sha256(b"ok").hexdigest()})

    def test_success_requires_actual_command_event_and_unchanged_source(self):
        captured = {}
        expected = {}

        def popen(argv, **kwargs):
            captured.update(argv=argv, **kwargs)
            stage = Path(argv[argv.index("-C") + 1])
            config = stage / ".thozha-pytest.ini"
            captured["pytest_config_created"] = config.is_file() and config.read_bytes() == b""
            captured["pytest_config_mode"] = config.stat().st_mode & 0o777
            expected["command"] = self._pytest_command(stage)
            events = self._events("/bin/bash -lc " + json.dumps(expected["command"]), 0,
                                  aggregated_output="1 passed in 0.01s\n")
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(
                self.candidate, approved=True, approved_root=self.root)

        self.assertTrue(result.passed)
        self.assertEqual(result.exit_code, 0)
        self.assertEqual(result.command, expected["command"])
        self.assertEqual(len(result.source_sha256), 64)
        self.assertIn("workspace-only", result.summary)
        self.assertEqual(result.tests_run, 1)
        self.assertEqual(result.tests_passed, 1)
        self.assertEqual(result.test_origin, "candidate")
        self.assertIn("does not independently establish", result.summary)
        self.assertIn("--noconftest", result.command)
        self.assertIn("-I -m pytest", result.command)
        self.assertIn("permissions.workspace_only.network.enabled=false", captured["argv"])
        self.assertEqual(Path(captured["cwd"]).parent, self.root.resolve())
        self.assertTrue(captured["pytest_config_created"])
        self.assertEqual(captured["pytest_config_mode"], 0o400)
        configs = [captured["argv"][index + 1]
                   for index, value in enumerate(captured["argv"][:-1]) if value == "--config"]
        filesystem = next(value for value in configs
                          if value.startswith("permissions.workspace_only.filesystem="))
        stage = Path(captured["cwd"]).resolve()
        self.assertIn('":root"="deny"', filesystem)
        self.assertIn('":workspace_roots"="deny"', filesystem)
        self.assertIn('"' + str(stage) + '"="read"', filesystem)
        self.assertIn('"' + str(stage / ".thozha-test-tmp") + '"="write"', filesystem)
        self.assertNotIn(str(Path.home()), filesystem)
        self.assertEqual((self.candidate / "app.py").read_text(), "def answer(): return 351\n")

    def test_failed_exit_is_never_reported_as_verified(self):
        def popen(argv, **kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = self._pytest_command(stage)
            events = self._events("/bin/bash -lc " + json.dumps(expected), 1, "failed")
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(
                self.candidate, approved=True, approved_root=self.root)
        self.assertFalse(result.passed)
        self.assertEqual(result.exit_code, 1)

    def test_extra_command_event_rejects_even_if_expected_command_passed(self):
        captured = {}

        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = self._pytest_command(stage)
            primary = self._events("/bin/bash -lc " + json.dumps(expected), 0,
                                   aggregated_output="1 passed in 0.01s\n").decode()
            extra = json.dumps({"type": "item.completed", "item": {
                "id": "cmd-2", "type": "command_execution",
                "command": "touch unexpected.txt", "exit_code": 0, "status": "completed",
            }}) + "\n"
            captured["expected"] = expected
            return _Proc((primary + extra).encode(), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(self.candidate, approved=True,
                                                      approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertIn("exactly one approved command", result.summary)

    def test_file_change_event_rejects_expected_successful_command(self):
        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = self._pytest_command(stage)
            primary = self._events("/bin/bash -lc " + json.dumps(expected), 0,
                                   aggregated_output="1 passed in 0.01s\n").decode()
            change = json.dumps({"type": "item.completed", "item": {
                "id": "edit-1", "type": "file_change", "status": "completed",
                "changes": [{"path": "app.py", "kind": "update"}],
            }}) + "\n"
            return _Proc((primary + change).encode(), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(self.candidate, approved=True,
                                                      approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertIn("file mutation", result.summary)

    def test_staged_candidate_is_hash_checked_after_command(self):
        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = self._pytest_command(stage)
            (stage / "app.py").write_text("def answer(): return 0\n", encoding="utf-8")
            return _Proc(self._events("/bin/bash -lc " + json.dumps(expected), 0,
                                      aggregated_output="1 passed in 0.01s\n"), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(self.candidate, approved=True,
                                                      approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertIn("candidate files changed", result.summary)
        self.assertEqual((self.candidate / "app.py").read_text(), "def answer(): return 351\n")

    def test_pytest_zero_tests_cannot_be_marked_verified(self):
        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = self._pytest_command(stage)
            return _Proc(self._events("/bin/bash -lc " + json.dumps(expected), 0,
                                      aggregated_output="no tests ran in 0.01s\n"), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(self.candidate, approved=True,
                                                      approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertEqual(result.tests_run, 0)
        self.assertIn("no passing tests", result.summary)

    def test_pytest_missing_aggregated_output_cannot_be_marked_verified(self):
        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = self._pytest_command(stage)
            return _Proc(self._events("/bin/bash -lc " + json.dumps(expected), 0), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._pytest_interpreter", return_value=self.python_bin), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_python_candidate(self.candidate, approved=True,
                                                      approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertIn("did not report a parseable test count", result.summary)

    def test_pytest_summary_parser_uses_terminal_counts(self):
        self.assertEqual(verifier._pytest_counts("1 passed in 0.01s\n"), (1, 1))
        self.assertEqual(verifier._pytest_counts("3 passed, 2 skipped in 0.03s\n"), (5, 3))
        self.assertIsNone(verifier._pytest_counts("all good\n"))

    def test_node_zero_tests_cannot_be_marked_verified(self):
        (self.candidate / "app.py").unlink()
        (self.candidate / "tests" / "test_app.py").unlink()
        (self.candidate / "src.mjs").write_text("export {};\n", encoding="utf-8")
        (self.candidate / "tests" / "empty.test.mjs").write_text(
            'import test from "node:test";\n', encoding="utf-8")
        tap = "TAP version 13\n1..0\n# tests 0\n# pass 0\n# fail 0\n# cancelled 0\n# skipped 0\n# todo 0\n"

        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = verifier._node_command("/opt/homebrew/bin/node", stage / ".thozha-test-tmp")
            return _Proc(self._events("/bin/bash -lc " + json.dumps(expected), 0,
                                      aggregated_output=tap), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(self.candidate, "node_test", approved=True,
                                               approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertEqual(result.tests_run, 0)
        self.assertIn("no passing tests", result.summary)

    def test_node_missing_aggregated_output_cannot_be_marked_verified(self):
        (self.candidate / "app.py").unlink()
        (self.candidate / "tests" / "test_app.py").unlink()
        (self.candidate / "src.mjs").write_text("export {};\n", encoding="utf-8")
        (self.candidate / "tests" / "empty.test.mjs").write_text(
            'import test from "node:test";\n', encoding="utf-8")

        def popen(argv, **_kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected = verifier._node_command("/opt/homebrew/bin/node", stage / ".thozha-test-tmp")
            return _Proc(self._events("/bin/bash -lc " + json.dumps(expected), 0), argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(self.candidate, "node_test", approved=True,
                                               approved_root=self.root)

        self.assertFalse(result.passed)
        self.assertIn("did not report a parseable test count", result.summary)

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
        expected = {}
        tap = ("TAP version 13\n# Subtest: answer\nok 1 - answer\n1..1\n"
               "# tests 1\n# pass 1\n# fail 0\n# cancelled 0\n# skipped 0\n# todo 0\n")

        def popen(argv, **kwargs):
            stage = Path(argv[argv.index("-C") + 1])
            expected["command"] = verifier._node_command(
                "/opt/homebrew/bin/node", stage / ".thozha-test-tmp")
            events = self._events("/bin/bash -lc " + json.dumps(expected["command"]), 0,
                                  aggregated_output=tap)
            return _Proc(events, argv)

        with patch("core.codex_verifier.shutil.which", return_value="/opt/homebrew/bin/codex"), \
             patch("core.codex_verifier.configured_model", return_value="gpt-6-luna"), \
             patch("core.codex_verifier._node_binary", return_value="/opt/homebrew/bin/node"), \
             patch("core.codex_verifier.subprocess.Popen", side_effect=popen):
            result = verifier.verify_candidate(self.candidate, "node_test", approved=True,
                                               approved_root=self.root)
        self.assertTrue(result.passed)
        self.assertEqual(result.command, expected["command"])
        self.assertIn("--test", result.command)
        self.assertEqual(result.tests_run, 1)
        self.assertEqual(result.tests_passed, 1)
        self.assertEqual(result.tests_run, 1)
        self.assertEqual(result.tests_passed, 1)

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
