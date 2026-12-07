"""Keyless first-run defaults preserve explicit engine and slot choices."""
from __future__ import annotations

import unittest
from unittest.mock import patch

from memory import config_manager as cfg


class KeylessPipelineDefaultTests(unittest.TestCase):
    def test_keyless_setup_defaults_to_codex_whisper_system_voice(self):
        with patch.object(cfg, "get_providers", return_value={}), \
                patch.object(cfg, "load_api_keys", return_value={"local_only": True}):
            self.assertEqual(cfg.get_provider_mode(), cfg.PROVIDER_MODE_PIPELINE)
            self.assertEqual(cfg.get_pipeline(), {
                "llm": "codex_cli", "stt": "whisper@local",
                "tts": "system_tts@system"})

    def test_gemini_key_keeps_gemini_default(self):
        with patch.object(cfg, "get_providers", return_value={}), \
                patch.object(cfg, "load_api_keys", return_value={"gemini_api_key": "configured"}):
            self.assertEqual(cfg.get_provider_mode(), cfg.PROVIDER_MODE_GEMINI)
            self.assertEqual(cfg.get_pipeline(), {})

    def test_explicit_engine_and_explicit_empty_slots_are_preserved(self):
        providers = {"mode": "gemini", "pipeline": {"llm": "", "stt": "", "tts": ""}}
        with patch.object(cfg, "get_providers", return_value=providers), \
                patch.object(cfg, "load_api_keys", return_value={"local_only": True}):
            self.assertEqual(cfg.get_provider_mode(), cfg.PROVIDER_MODE_GEMINI)
            self.assertEqual(cfg.get_pipeline(), {"llm": "", "stt": "", "tts": ""})

    def test_unsolicited_startup_briefing_is_off_without_saved_preference(self):
        with patch.object(cfg, "load_api_keys", return_value={}):
            self.assertFalse(cfg.get_brief_enabled())


if __name__ == "__main__":
    unittest.main()
