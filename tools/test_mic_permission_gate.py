"""A denied macOS mic must not be presented as a live microphone."""
from __future__ import annotations

import asyncio
import unittest
from unittest.mock import Mock, patch

import main


class MicrophonePermissionGateTests(unittest.TestCase):
    def _assert_permission_unavailable(self, permission, reason):
        host = type("Host", (), {})()
        host.ui = Mock()
        host._microphone_permission = lambda: permission
        with patch.object(main.sd, "InputStream", side_effect=AssertionError("mic must not open")):
            asyncio.run(main.JarvisLive._listen_audio(host))
        host.ui.set_mic_available.assert_called_once()
        args = host.ui.set_mic_available.call_args.args
        self.assertFalse(args[0])
        self.assertIn(reason, args[1])
        host.ui.write_log.assert_called_once()

    def test_denied_permission_marks_mic_unavailable_without_opening_stream(self):
        self._assert_permission_unavailable(False, "Microphone permission is denied")

    def test_unknown_preflight_uses_real_stream_result_before_labeling_mic(self):
        host = type("Host", (), {})()
        host.ui = Mock()
        host._microphone_permission = lambda: None

        class FakeStream:
            def __enter__(self):
                return self

            def __exit__(self, *_args):
                return False

        async def stop_after_open(_delay):
            raise asyncio.CancelledError()

        with patch("main.get_input_device", return_value="System default"), \
                patch("main.audio_devices.resolve", return_value=None), \
                patch.object(main.sd, "InputStream", return_value=FakeStream()), \
                patch.object(main.asyncio, "sleep", side_effect=stop_after_open):
            with self.assertRaises(asyncio.CancelledError):
                asyncio.run(main.JarvisLive._listen_audio(host))

        calls = host.ui.set_mic_available.call_args_list
        self.assertEqual(len(calls), 2)
        self.assertFalse(calls[0].args[0])
        self.assertIn("Checking the live microphone stream", calls[0].args[1])
        self.assertTrue(calls[1].args[0])
        self.assertIn("stream opened", calls[1].args[1])
        self.assertTrue(any("stream is open" in call.args[0]
                            for call in host.ui.write_log.call_args_list))


if __name__ == "__main__":
    unittest.main()
