"""An exact reviewed workflow runs before a local text-model request."""
from __future__ import annotations

import asyncio
import unittest

from providers.engine_pipeline import PipelineEngine


class FakeLLM:
    caps = {"tools": False}

    def __init__(self):
        self.calls = 0

    async def stream(self, **_kwargs):
        self.calls += 1
        if False:
            yield ""


class FakeTTS:
    caps = {"audio_out": True}

    def __init__(self):
        self.spoken = []

    async def speak(self, text, **_kwargs):
        self.spoken.append(text)
        yield b"\x00\x00" * 16


class WorkflowFastPathTests(unittest.TestCase):
    def test_typed_exact_trigger_skips_model_and_speaks_workflow_result(self):
        async def run():
            llm, tts = FakeLLM(), FakeTTS()
            engine = PipelineEngine(llm, tts=tts)
            calls = []

            async def workflow(text):
                if text == "focus mode":
                    calls.append(text)
                    return "Focus mode actions were dispatched; result unverified."
                return None

            engine.fast_workflow_handler = workflow
            self.assertTrue(await engine.handle_fast_workflow_text("focus mode"))
            self.assertFalse(await engine.handle_fast_workflow_text("How are you?"))
            self.assertEqual(calls, ["focus mode"])
            self.assertEqual(llm.calls, 0)
            self.assertEqual(tts.spoken, ["Focus mode actions were dispatched; result unverified."])
            self.assertEqual(engine._history, [
                {"role": "user", "content": "focus mode"},
                {"role": "assistant", "content": "Focus mode actions were dispatched; result unverified."},
            ])
            events = []
            while not engine._queue.empty():
                events.append(await engine._queue.get())
            self.assertEqual([event.server_content.turn_complete for event in events
                              if event.server_content], [False, True])
            self.assertEqual(len([event for event in events if event.data]), 1)

        asyncio.run(run())


if __name__ == "__main__":
    unittest.main()
