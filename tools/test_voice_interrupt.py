"""Voice barge-in needs EchoGuard's sustained evidence and queues once."""
from __future__ import annotations

import threading
import time
import unittest
from types import SimpleNamespace
from unittest.mock import Mock, patch

import numpy as np

import main
from core.echo import EchoGuard


class VoiceBargeInTests(unittest.TestCase):
    def _host(self, *, speech=True, run=5, required=5):
        callbacks = []
        logs = []
        host = main.JarvisLive.__new__(main.JarvisLive)
        host._echo = SimpleNamespace(
            is_user_speech=Mock(return_value=speech), _run=run,
            required_blocks=required)
        host._voice_interrupt_pending = threading.Event()
        host._loop = SimpleNamespace(call_soon_threadsafe=callbacks.append)
        host._speaking_lock = threading.Lock()
        host._is_speaking = True
        host.ui = SimpleNamespace(write_log=logs.append)
        host.interrupt = Mock()
        return host, callbacks, logs

    def test_voice_interrupt_waits_for_echo_guard_threshold(self):
        host, callbacks, _logs = self._host(run=4, required=5)
        with patch("main._pcm_level", return_value=0.2):
            self.assertFalse(host._try_voice_barge_in(b"pcm"))
        self.assertEqual(callbacks, [])

    def test_sustained_voice_interrupt_is_queued_once_and_stops_response(self):
        host, callbacks, logs = self._host()
        with patch("main._pcm_level", return_value=0.2):
            self.assertTrue(host._try_voice_barge_in(b"pcm"))
            self.assertFalse(host._try_voice_barge_in(b"pcm"))
        self.assertEqual(len(callbacks), 1)
        callbacks[0]()
        host.interrupt.assert_called_once()
        self.assertIn("SYS: Voice interruption detected.", logs)
        self.assertFalse(host._voice_interrupt_pending.is_set())

    def test_echo_guard_false_positive_does_not_interrupt(self):
        host, callbacks, _logs = self._host(speech=False)
        with patch("main._pcm_level", return_value=0.2):
            self.assertFalse(host._try_voice_barge_in(b"pcm"))
        self.assertEqual(callbacks, [])
        host.interrupt.assert_not_called()

    def test_synthetic_speech_interrupts_after_real_echo_calibration(self):
        guard = EchoGuard()
        sr = 16_000
        n = 512
        t = np.arange(n, dtype=np.float32) / sr
        assistant_echo = (0.22 * np.sin(2 * np.pi * 440 * t)).astype(np.float32)
        distinct_user_voice = (0.20 * np.sin(2 * np.pi * 3400 * t)).astype(np.float32)
        base = time.monotonic() + 1.0

        # Teach EchoGuard what assistant playback looks like, then add a
        # spectrally distinct user signal while the same output continues.
        clock = [base + block * 0.032 for block in range(24 + guard.required_blocks)]
        with patch("core.echo.time.monotonic", side_effect=clock):
            for block in range(24):
                now = base + block * 0.032
                guard.note_output(assistant_echo, sr, 0.25, now)
                guard.is_user_speech(assistant_echo, sr, 0.20)

            self.assertTrue(guard.calibrated)

            host, callbacks, logs = self._host()
            host._echo = guard
            voiced_block = assistant_echo + distinct_user_voice
            with patch("main._pcm_level", return_value=0.30):
                for block in range(guard.required_blocks):
                    now = base + (24 + block) * 0.032
                    guard.note_output(assistant_echo, sr, 0.25, now)
                    host._try_voice_barge_in(voiced_block)

        self.assertEqual(len(callbacks), 1)
        callbacks[0]()
        host.interrupt.assert_called_once()
        self.assertIn("SYS: Voice interruption detected.", logs)


if __name__ == "__main__":
    unittest.main()
