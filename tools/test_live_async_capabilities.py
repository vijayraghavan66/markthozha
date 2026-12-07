"""Model-gated async function calling for Gemini Live."""
from __future__ import annotations

import unittest
import asyncio
from types import SimpleNamespace

from core import gemini
from core.live_session import ToolCallDeduper


class LiveAsyncCapabilityTests(unittest.TestCase):
    def test_legacy_primary_model_is_synchronous_only(self):
        self.assertFalse(gemini.live_supports_async_function_calls(
            "models/gemini-3.1-flash-live-preview"))

    def test_documented_async_models_are_recognized(self):
        for model in ("models/gemini-3.8-live", "gemini-3.8-live",
                      "models/gemini-2.5-flash-live-preview",
                      "models/gemini-4-live"):
            with self.subTest(model=model):
                self.assertTrue(gemini.live_supports_async_function_calls(model))

    def test_task_tool_is_nonblocking_only_when_server_supports_it(self):
        source = [
            {"name": "background_tasks", "parameters": {"type": "OBJECT"}},
            {"name": "legacy_nonblocking", "behavior": "NON_BLOCKING"},
            {"name": "ordinary", "parameters": {"type": "OBJECT"}},
        ]
        sync, sync_names = gemini.prepare_live_function_declarations(
            source, "models/gemini-3.1-flash-live-preview")
        self.assertEqual(sync_names, set())
        self.assertNotIn("behavior", sync[0])
        self.assertNotIn("behavior", sync[1])
        self.assertEqual(source[1]["behavior"], "NON_BLOCKING")

        async_decls, async_names = gemini.prepare_live_function_declarations(
            source, "models/gemini-3.8-live")
        self.assertEqual(async_names, {"background_tasks", "legacy_nonblocking"})
        self.assertEqual(async_decls[0]["behavior"], "NON_BLOCKING")
        self.assertEqual(async_decls[1]["behavior"], "NON_BLOCKING")
        self.assertNotIn("behavior", async_decls[2])
        self.assertNotIn("behavior", source[0])

    def test_late_nonblocking_response_is_bound_to_owning_session(self):
        import main

        class Session:
            def __init__(self):
                self.responses = []

            async def send_tool_response(self, *, function_responses):
                self.responses.append(function_responses)

        async def run_case(stale):
            owner = Session()
            current = Session() if stale else owner
            jarvis = main.JarvisLive.__new__(main.JarvisLive)
            jarvis.session = current
            async def execute(_fc, *, nonblocking=False):
                self.assertTrue(nonblocking)
                return SimpleNamespace(name="background_tasks")
            jarvis._execute_tool = execute
            await jarvis._run_nonblocking_tool(
                SimpleNamespace(name="background_tasks"), owner)
            return owner, current

        owner, _ = asyncio.run(run_case(False))
        self.assertEqual(len(owner.responses), 1)
        old_owner, current = asyncio.run(run_case(True))
        self.assertEqual(old_owner.responses, [])
        self.assertIsNot(old_owner, current)

    def test_duplicate_ids_and_idless_signatures_are_safely_deduped(self):
        now = [10.0]
        deduper = ToolCallDeduper(signature_ttl=2.0, clock=lambda: now[0])
        identified = SimpleNamespace(id="call-1", name="open_app", args={"app": "Calculator"})
        self.assertTrue(deduper.claim(identified))
        self.assertFalse(deduper.claim(identified))

        idless = SimpleNamespace(id=None, name="open_app", args={"app": "Calculator"})
        self.assertTrue(deduper.claim(idless))
        self.assertFalse(deduper.claim(idless))
        now[0] += 2.1
        self.assertTrue(deduper.claim(idless))

    def test_call_id_cache_is_bounded(self):
        deduper = ToolCallDeduper(max_ids=2)
        for call_id in ("a", "b", "c"):
            self.assertTrue(deduper.claim(SimpleNamespace(
                id=call_id, name="noop", args={})))
        self.assertEqual(len(deduper._ids), 2)
        self.assertTrue(deduper.claim(SimpleNamespace(
            id="a", name="noop", args={})))


if __name__ == "__main__":
    unittest.main()
