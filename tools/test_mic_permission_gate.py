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

    def test_unknown_permission_fails_closed_without_claiming_mic_active(self):
        self._assert_permission_unavailable(None, "Microphone permission is unknown")


if __name__ == "__main__":
    unittest.main()
