"""Typed commands remain visible and bounded while the Live session reconnects."""
from __future__ import annotations

import asyncio
import threading
import time
import unittest
from types import SimpleNamespace
from unittest.mock import AsyncMock, Mock, patch

import main


def _live(*, session=None):
    live = main.JarvisLive.__new__(main.JarvisLive)
    live._loop = None
    live.session = session
    live._wake_enabled = False
    live._awake = True
    live._last_user_speech = 0.0
    live._engine = None
    live._turn_done_event = None
    live._pending_text_lock = threading.Lock()
    live._pending_text_commands = []
    live._append_history = Mock()
    live.ui = SimpleNamespace(write_log=Mock())
    return live


class TypedCommandQueueTests(unittest.TestCase):
    def test_text_is_queued_and_not_silently_dropped_without_live_session(self):
        live = _live()
        live._loop = SimpleNamespace(is_closed=lambda: False, is_running=lambda: True)
        with patch("main.time.monotonic", return_value=100.0), \
             patch("main.asyncio.run_coroutine_threadsafe",
                   side_effect=AssertionError("there is no session to send to")):
            main.JarvisLive._on_text_command(live, "Open Calculator")

        self.assertEqual(live._pending_text_commands,
                         [(100.0, "Open Calculator", False)])
        live.ui.write_log.assert_called_once()
        self.assertIn("queued", live.ui.write_log.call_args.args[0].lower())

    def test_reconnect_sends_queued_command_once_and_saves_it(self):
        session = SimpleNamespace(send_client_content=AsyncMock())
        live = _live(session=session)
        live._pending_text_commands = [(time.monotonic() - 1, "Open Calculator", False)]

        asyncio.run(live._flush_pending_typed_commands(session))

        session.send_client_content.assert_awaited_once_with(
            turns={"role": "user", "parts": [{"text": "Open Calculator"}]},
            turn_complete=True)
        live._append_history.assert_called_once_with("user", "Open Calculator")
        self.assertEqual(live._pending_text_commands, [])

    def test_expired_typed_commands_are_not_replayed(self):
        session = SimpleNamespace(send_client_content=AsyncMock())
        live = _live(session=session)
        live._pending_text_commands = [
            (time.monotonic() - main._PENDING_TEXT_TTL - 1, "Open Calculator", False)]

        asyncio.run(live._flush_pending_typed_commands(session))

        session.send_client_content.assert_not_awaited()
        self.assertEqual(live._pending_text_commands, [])
        self.assertTrue(any("expired" in call.args[0].lower()
                            for call in live.ui.write_log.call_args_list))

    def test_failed_uncertain_send_is_not_retried_but_later_commands_are_kept(self):
        session = SimpleNamespace(
            send_client_content=AsyncMock(side_effect=ConnectionError("offline")))
        live = _live(session=session)
        now = time.monotonic()
        live._pending_text_commands = [
            (now, "Calculate 27 times 13", False),
            (now + 0.01, "Open Spotify", False),
        ]

        asyncio.run(live._flush_pending_typed_commands(session))

        session.send_client_content.assert_awaited_once()
        self.assertEqual([row[1] for row in live._pending_text_commands], ["Open Spotify"])
        self.assertTrue(any("resend it if there was no response" in call.args[0].lower()
                            for call in live.ui.write_log.call_args_list))

    def test_replayed_commands_wait_for_the_previous_live_turn_to_finish(self):
        async def exercise():
            live = _live()
            live._turn_done_event = asyncio.Event()
            now = time.monotonic()
            live._pending_text_commands = [
                (now, "Open Calculator", False),
                (now + 0.01, "Calculate 27 times 13", False),
            ]
            started = asyncio.Event()
            sent = []

            async def send_client_content(**kwargs):
                sent.append(kwargs["turns"]["parts"][0]["text"])
                started.set()

            session = SimpleNamespace(send_client_content=AsyncMock(
                side_effect=send_client_content))
            live.session = session
            flush = asyncio.create_task(live._flush_pending_typed_commands(session))
            await started.wait()
            await asyncio.sleep(0)
            self.assertEqual(sent, ["Open Calculator"])
            live._turn_done_event.set()
            await flush
            self.assertEqual(sent, ["Open Calculator", "Calculate 27 times 13"])

        asyncio.run(exercise())


if __name__ == "__main__":
    unittest.main()
