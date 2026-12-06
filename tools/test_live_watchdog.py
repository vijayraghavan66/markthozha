"""Verify a GoAway rotation waits for an active response to finish."""
from __future__ import annotations

import asyncio
import unittest
import time
from types import SimpleNamespace

from main import JarvisLive


class _UI:
    def __init__(self):
        self.messages = []
        self.user_seen = asyncio.Event()

    def write_log(self, message):
        self.messages.append(message)
        if str(message).startswith("You:"):
            self.user_seen.set()


class _TranscriptOnlySession:
    def __init__(self):
        self.calls = 0
        self.hold = asyncio.Event()

    async def receive(self):
        if self.calls == 0:
            self.calls += 1
            yield SimpleNamespace(
                data=b"",
                go_away=None,
                session_resumption_update=None,
                tool_call=None,
                server_content=SimpleNamespace(
                    input_transcription=SimpleNamespace(text="hi"),
                    output_transcription=None,
                    turn_complete=True,
                ),
            )
        await self.hold.wait()


class LiveWatchdogTests(unittest.IsolatedAsyncioTestCase):
    async def test_spoken_transcript_arms_answer_watchdog(self):
        live = JarvisLive.__new__(JarvisLive)
        live._goaway_event = asyncio.Event()
        live._goaway_pending = False
        live._goaway_seconds = 20.0
        live._turn_done_event = asyncio.Event()
        live._rx_deadline = None
        live._interrupted = False
        live._vision_close_pending = False
        live._last_out_logged = ""
        live._session_log = []
        live._dashboard = None
        live._asst_name = "JARVIS"
        live.ui = _UI()
        live.session = _TranscriptOnlySession()
        live.audio_in_queue = asyncio.Queue()

        task = asyncio.create_task(live._receive_audio())
        await asyncio.wait_for(live.ui.user_seen.wait(), timeout=1.0)
        self.assertIsNotNone(live._rx_deadline)
        self.assertGreater(live._rx_deadline - time.monotonic(), 20.0)
        task.cancel()
        with self.assertRaises(asyncio.CancelledError):
            await task

    async def test_goaway_waits_for_active_turn_then_requests_context_reconnect(self):
        live = JarvisLive.__new__(JarvisLive)
        live._goaway_event = asyncio.Event()
        live._goaway_event.set()
        live._goaway_seconds = 30.0
        live._turn_done_event = asyncio.Event()
        live._reconnect_event = asyncio.Event()
        live._loop = asyncio.get_running_loop()
        live.ui = _UI()

        watcher = asyncio.create_task(live._watch_goaway())
        await asyncio.sleep(0.01)
        self.assertFalse(live._reconnect_event.is_set())
        live._turn_done_event.set()
        await watcher
        await asyncio.sleep(0)

        self.assertTrue(live._reconnect_event.is_set())
        self.assertTrue(any("reconnecting with context" in line
                            for line in live.ui.messages))


if __name__ == "__main__":
    unittest.main()
