"""Typed requests reset the same idle clock used by proactive activity."""
from __future__ import annotations

import unittest
import threading
from types import SimpleNamespace
from unittest.mock import AsyncMock, patch

import main


class TypedActivityTests(unittest.TestCase):
    def test_typed_user_command_resets_idle_timestamp(self):
        app = SimpleNamespace(
            _loop=SimpleNamespace(is_closed=lambda: False, is_running=lambda: True),
            session=object(), _wake_enabled=False, _awake=True,
            _last_user_speech=0.0, _engine=None,
            _pending_text_lock=threading.Lock(), _pending_text_commands=[],
            _send_typed_command=AsyncMock(),
        )
        scheduled = SimpleNamespace(add_done_callback=lambda _callback: None)

        def schedule(coroutine, _loop):
            coroutine.close()
            return scheduled

        with patch("main.time.monotonic", return_value=123.0), \
                patch("main.asyncio.run_coroutine_threadsafe",
                      side_effect=schedule):
            main.JarvisLive._on_text_command(app, "Please search the web.")
        self.assertEqual(app._last_user_speech, 123.0)


if __name__ == "__main__":
    unittest.main()
