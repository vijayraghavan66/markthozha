"""Security checks for the authenticated one-shot Codex provider."""
from __future__ import annotations

import json
import os
import tempfile
import unittest
from pathlib import Path
from subprocess import CompletedProcess
from unittest.mock import patch

from providers.llm_codex_cli import CodexCLI


class CodexCliEnvironmentTests(unittest.TestCase):
    def test_complete_keeps_codex_auth_but_drops_unrelated_credentials(self):
        with tempfile.TemporaryDirectory() as codex_home:
            cli = CodexCLI({"command": "/usr/bin/codex", "model": "gpt-6-luna"})
            with patch.dict(os.environ, {
                "CODEX_HOME": codex_home,
                "GEMINI_API_KEY": "must-not-be-forwarded",
                "OPENAI_API_KEY": "must-not-be-forwarded-either",
                "AWS_SECRET_ACCESS_KEY": "also-private",
            }, clear=False):
                def run(args, **kwargs):
                    env = kwargs["env"]
                    self.assertEqual(env["CODEX_HOME"], codex_home)
                    self.assertEqual(env["HOME"], codex_home)
                    self.assertNotIn("GEMINI_API_KEY", env)
                    self.assertNotIn("OPENAI_API_KEY", env)
                    self.assertNotIn("AWS_SECRET_ACCESS_KEY", env)
                    self.assertIn("--sandbox", args)
                    self.assertEqual(args[args.index("--sandbox") + 1], "read-only")
                    configs = [args[index + 1] for index, value in enumerate(args[:-1])
                               if value == "--config"]
                    filesystem = next(value for value in configs
                                      if value.startswith("permissions.workspace_only.filesystem="))
                    self.assertIn('":root"="deny"', filesystem)
                    self.assertIn('":minimal"="read"', filesystem)
                    self.assertIn('":workspace_roots"="deny"', filesystem)
                    self.assertIn('"' + str(Path(kwargs["cwd"]).resolve()) + '"="read"', filesystem)
                    self.assertNotIn(codex_home, filesystem)
                    self.assertIn("permissions.workspace_only.network.enabled=false", configs)
                    output_path = Path(args[args.index("--output-last-message") + 1])
                    output_path.write_text(json.dumps({"content": "READY", "tool_calls": []}))
                    return CompletedProcess(args, 0, stdout="", stderr="")

                with patch("providers.llm_codex_cli.subprocess.run", side_effect=run):
                    text, calls = cli.complete([{"role": "user", "content": "Reply READY."}])

        self.assertEqual(text, "READY")
        self.assertEqual(calls, [])

    def test_probe_uses_minimal_environment(self):
        with tempfile.TemporaryDirectory() as codex_home:
            cli = CodexCLI({"command": "/usr/bin/codex"})
            with patch.dict(os.environ, {
                "CODEX_HOME": codex_home,
                "GEMINI_API_KEY": "must-not-be-forwarded",
            }, clear=False):
                def run(args, **kwargs):
                    self.assertEqual(args[1:], ["login", "status"])
                    self.assertNotIn("GEMINI_API_KEY", kwargs["env"])
                    self.assertEqual(kwargs["cwd"], codex_home)
                    return CompletedProcess(args, 0, stdout="signed in as private-account", stderr="")

                with patch("providers.llm_codex_cli.os.access", return_value=True), \
                        patch("providers.llm_codex_cli.subprocess.run", side_effect=run):
                    ok, message = cli.probe()

        self.assertTrue(ok)
        self.assertNotIn("private-account", message)


if __name__ == "__main__":
    unittest.main()
