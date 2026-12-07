"""Codex tool arguments remain valid for nested task-delegation payloads."""
from __future__ import annotations

import json
import unittest

from providers.llm_codex_cli import _parse_output, _response_schema


class CodexCliToolCallTests(unittest.TestCase):
    def test_output_schema_uses_structured_argument_objects(self):
        schema = _response_schema()
        item = schema["properties"]["tool_calls"]["items"]
        self.assertEqual(item["required"], ["name", "arguments"])
        self.assertEqual(item["properties"]["arguments"]["type"], "object")
        self.assertTrue(item["properties"]["arguments"]["additionalProperties"])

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
        text, calls = _parse_output(raw, [{"name": "delegate_task"}])
        self.assertEqual(text, "")
        self.assertEqual(calls[0].name, "delegate_task")
        self.assertEqual(calls[0].args, args)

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


if __name__ == "__main__":
    unittest.main()
