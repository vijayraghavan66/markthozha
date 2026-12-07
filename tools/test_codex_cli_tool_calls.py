"""Codex tool arguments remain valid for nested task-delegation payloads."""
from __future__ import annotations

import json
import unittest

from providers.llm_codex_cli import _compact_messages, _parse_output, _prompt, _response_schema


class CodexCliToolCallTests(unittest.TestCase):
    def test_output_schema_uses_structured_argument_objects(self):
        schema = _response_schema([{"name": "delegate_task", "parameters": {
            "type": "object", "properties": {"agent": {"type": "string"}},
            "required": ["agent"]}}])
        item = schema["properties"]["tool_calls"]["items"]
        variant = item["anyOf"][0]
        self.assertEqual(variant["required"], ["name", "arguments"])
        self.assertEqual(variant["properties"]["arguments"]["type"], "object")
        self.assertFalse(variant["properties"]["arguments"]["additionalProperties"])

    def test_nested_dependency_handoff_parses_without_json_string_escaping(self):
        args = {
            "agent": "coder",
            "task": "Implement the verified note requirements.\nUse node:test.",
            "files": ["delegates/researcher/requirements.md"],
            "depends_on": ["t1207e0c98d"],
        }
        raw = json.dumps({
            "content": "",
            "tool_calls": [{"name": "delegate_task", "arguments": args}],
        })
        declarations = [{"name": "delegate_task", "parameters": {
            "type": "object", "properties": {
                "agent": {"type": "string"},
                "task": {"type": "string"},
                "files": {"type": "array", "items": {"type": "string"}},
                "depends_on": {"type": "array", "items": {"type": "string"}},
            }, "required": ["agent", "task"]}}]
        text, calls = _parse_output(raw, declarations)
        self.assertEqual(text, "")
        self.assertEqual(calls[0].name, "delegate_task")
        self.assertEqual(calls[0].args, args)

    def test_optional_nested_arguments_are_nullable_in_strict_response_schema(self):
        declarations = [{"name": "delegate_task", "parameters": {
            "type": "object", "properties": {
                "agent": {"type": "string"},
                "task": {"type": "string"},
                "depends_on": {"type": "array", "items": {"type": "string"}},
            }, "required": ["agent", "task"]}}]
        schema = _response_schema(declarations)
        args = schema["properties"]["tool_calls"]["items"]["anyOf"][0]["properties"]["arguments"]
        self.assertEqual(args["additionalProperties"], False)
        self.assertEqual(args["required"], ["agent", "task", "depends_on"])
        self.assertIn("null", args["properties"]["depends_on"]["anyOf"][1]["type"])

    def test_legacy_json_string_arguments_remain_accepted(self):
        args = {"agent": "researcher", "task": "Summarize requirements."}
        raw = json.dumps({
            "content": "",
            "tool_calls": [{
                "name": "delegate_task",
                "arguments_json": json.dumps(args),
            }],
        })
        _text, calls = _parse_output(raw, [{"name": "delegate_task"}])
        self.assertEqual(calls[0].args, args)

    def test_prompt_compaction_shortens_only_old_tool_results(self):
        messages = [
            {"role": "tool", "tool_call_id": "old-call", "name": "web_search",
             "content": "old result " * 2_000},
            {"role": "tool", "tool_call_id": "recent-call", "name": "verify_project",
             "content": "recent result " * 2_000},
            {"role": "user", "content": "latest request stays complete"},
        ]

        compacted = _compact_messages(messages, max_chars=1, old_tool_chars=30,
                                      keep_recent_tools=1)

        self.assertEqual(compacted[0]["tool_call_id"], "old-call")
        self.assertIn("shortened", compacted[0]["content"])
        self.assertEqual(compacted[1]["content"], messages[1]["content"])
        self.assertEqual(compacted[2]["content"], "latest request stays complete")
        self.assertGreater(len(messages[0]["content"]), len(compacted[0]["content"]))

    def test_codex_prompt_uses_compacted_transcript_without_mutating_input(self):
        messages = [
            {"role": "tool", "tool_call_id": f"call-{index}", "name": "search_web",
             "content": "evidence " * 2_000}
            for index in range(9)
        ]
        messages.append({"role": "user", "content": "summarize"})
        original_length = len(messages[0]["content"])
        prompt = _prompt(messages, [])

        self.assertIn("earlier tool output shortened", prompt)
        self.assertEqual(len(messages[0]["content"]), original_length)
        self.assertIn('"tool_call_id":"call-1"', prompt)


if __name__ == "__main__":
    unittest.main()
