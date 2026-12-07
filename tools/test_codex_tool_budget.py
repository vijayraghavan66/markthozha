"""The authenticated Codex fallback must retain project and browser tools."""
from __future__ import annotations

import unittest
from pathlib import Path

import main
from core.action_loader import discover_actions
from providers import schema
from providers.llm_codex_cli import CodexCLI, _prompt
from core.action_loader import strip_meta


class CodexToolBudgetTests(unittest.TestCase):
    def test_codex_cli_budget_keeps_autonomous_workflows(self):
        actions = discover_actions(Path("actions"), logger=lambda _message: None)
        declarations = list(main.TOOL_DECLARATIONS) + actions.get_tool_declarations()
        provider = CodexCLI({})
        kept = schema.budget(
            declarations,
            max_tools=provider.caps["max_tools"],
            max_chars=provider.caps["max_tool_chars"],
        )
        names = {decl.get("name") for decl in kept}
        self.assertTrue({
            "computer_control", "browser_control", "background_tasks",
            "dev_agent", "repo_research",
        }.issubset(names))
        self.assertLessEqual(len(kept), provider.caps["max_tools"])
        self.assertLessEqual(schema.payload_size(kept), provider.caps["max_tool_chars"])
        computer = next(decl for decl in kept if decl.get("name") == "computer_control")
        self.assertIn("computer_use", computer["description"])
        self.assertIn("AXPress", computer["description"])
        self.assertIn("without moving the physical mouse", computer["description"])
        browser = next(decl for decl in kept if decl.get("name") == "browser_control")
        self.assertIn("isolated_profile=true", browser["description"])

    def test_runtime_budget_is_applied_before_mark_metadata_is_stripped(self):
        actions = discover_actions(Path("actions"), logger=lambda _message: None)
        declarations = list(main.TOOL_DECLARATIONS) + actions.get_tool_declarations()
        provider = CodexCLI({})
        limits = {
            "max_tools": provider.caps["max_tools"],
            "max_chars": provider.caps["max_tool_chars"],
        }

        # This mirrors main.py's config assembly and PipelineEngine's later
        # budget pass. Without the first pass, strip_meta removes every short
        # `brief`, leaving the later pass unable to fit essential actions.
        compacted = schema.budget(declarations, **limits)
        wire_declarations = strip_meta(compacted)
        runtime = schema.budget(wire_declarations, **limits)
        names = {decl.get("name") for decl in runtime}
        self.assertTrue({
            "computer_control", "browser_control", "background_tasks",
            "dev_agent", "repo_research",
        }.issubset(names))
        self.assertLessEqual(schema.payload_size(runtime), limits["max_chars"])

    def test_text_engine_is_told_that_mark_tools_still_work(self):
        prompt = _prompt([], [{
            "type": "function",
            "function": {"name": "computer_control", "description": "Use Mark."},
        }])
        self.assertIn("Text-only describes your conversation modality", prompt)
        self.assertIn("Do not claim you cannot use a Mark function", prompt)
        self.assertIn("computer_control", prompt)
        self.assertIn("localhost preview URLs", prompt)

    def test_router_keeps_gemini_conversational_and_uses_specialized_codex_tools(self):
        prompt = Path("core/prompt.txt").read_text(encoding="utf-8")
        self.assertIn("Gemini Live remains the fast", prompt)
        self.assertIn("action='computer_use'", prompt)
        self.assertIn("call dev_agent", prompt)
        self.assertIn("researcher, coder and verifier", prompt)


if __name__ == "__main__":
    unittest.main()
