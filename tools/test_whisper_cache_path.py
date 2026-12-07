"""Whisper model downloads stay with the app's private data directory."""
from __future__ import annotations

import unittest

from core.paths import memory_dir
from providers.stt_whisper import WhisperSTT


class WhisperCachePathTests(unittest.TestCase):
    def test_default_model_cache_is_not_the_global_home_cache(self):
        stt = WhisperSTT({})
        self.assertEqual(stt.download_root, str(memory_dir() / "whisper_models"))

    def test_explicit_model_cache_setting_is_respected(self):
        stt = WhisperSTT({"download_root": "/tmp/thozha-whisper-test"})
        self.assertEqual(stt.download_root, "/tmp/thozha-whisper-test")


if __name__ == "__main__":
    unittest.main()
