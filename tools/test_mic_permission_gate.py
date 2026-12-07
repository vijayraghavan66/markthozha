"""A denied macOS mic must not be presented as a live microphone."""
from __future__ import annotations

import asyncio
import unittest
from unittest.mock import Mock, patch

import main


class MicrophonePermissionGateTests(unittest.TestCase):
    def test_denied_permission_marks_mic_unavailable_without_opening_stream(self):
        host = type("Host", (), {})()
        host.ui = Mock()
        host._microphone_permission = lambda: False
        with patch.object(main.sd, "InputStream", side_effect=AssertionError("mic must not open")):
            asyncio.run(main.JarvisLive._listen_audio(host))
        host.ui.set_mic_available.assert_called_once()
        args = host.ui.set_mic_available.call_args.args
        self.assertFalse(args[0])
        self.assertIn("Microphone permission is denied", args[1])
        host.ui.write_log.assert_called_once()


if __name__ == "__main__":
    unittest.main()
