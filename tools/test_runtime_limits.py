"""Capability text distinguishes direct vision from screenshot delegation."""
from __future__ import annotations

import unittest

import main
from pathlib import Path
from core.action_loader import discover_actions


class RuntimeLimitTests(unittest.TestCase):
    def test_live_registry_exposes_codex_cli_computer_use(self):
        registry = discover_actions(Path("actions"), reserved_names=set(), logger=lambda *_: None)
        self.assertTrue(main._has_computer_use(registry.get_tool_declarations()))

    def test_text_engine_advertises_codex_cli_screenshot_path_when_available(self):
        limits = main._describe_limits(False, True, has_computer_use=True)
        self.assertIn("cannot inspect screen pixels directly", limits)
        self.assertIn("action='computer_use'", limits)
        self.assertIn("Screenshots and the task go to the Codex service", limits)
        self.assertNotIn("You have no sight at all", limits)

    def test_text_engine_does_not_claim_computer_use_when_tool_is_absent(self):
        limits = main._describe_limits(False, True)
        self.assertIn("You have no sight at all", limits)
        self.assertNotIn("action='computer_use'", limits)


if __name__ == "__main__":
    unittest.main()
