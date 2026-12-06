"""Verify a GoAway rotation waits for an active response to finish."""
from __future__ import annotations

import asyncio
import unittest

from main import JarvisLive


class _UI:
    def __init__(self):
        self.messages = []

    def write_log(self, message):
        self.messages.append(message)


class LiveWatchdogTests(unittest.IsolatedAsyncioTestCase):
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
