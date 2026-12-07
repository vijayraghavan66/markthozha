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

    def test_entering_key_selects_gemini_but_later_pipeline_choice_persists(self):
        state = {"providers": {"mode": cfg.PROVIDER_MODE_PIPELINE}}

        def write(data):
            state.clear()
            state.update(data)

        with patch.object(cfg, "_read_for_write", side_effect=lambda: dict(state)), \
                patch.object(cfg, "_write_config", side_effect=write), \
                patch.object(cfg, "load_api_keys", side_effect=lambda: dict(state)):
            cfg.save_api_keys("test-gemini-key-not-a-real-credential")
            self.assertEqual(cfg.get_provider_mode(), cfg.PROVIDER_MODE_GEMINI)

            # Choosing the local pipeline afterward is a durable explicit
            # override; merely having a Gemini key must not flip it back.
            cfg.save_provider_mode(cfg.PROVIDER_MODE_PIPELINE)
            self.assertEqual(cfg.get_provider_mode(), cfg.PROVIDER_MODE_PIPELINE)

    def test_entering_key_preserves_other_settings_and_provider_preferences(self):
        state = {
            "assistant_name": "JARVIS",
            "providers": {"mode": cfg.PROVIDER_MODE_PIPELINE,
                          "sidecar": "codex_cli"},
            "local_only": True,
        }

        def write(data):
            state.clear()
            state.update(data)

        with patch.object(cfg, "_read_for_write", side_effect=lambda: dict(state)), \
                patch.object(cfg, "_write_config", side_effect=write):
            cfg.save_api_keys("test-gemini-key-not-a-real-credential")

        self.assertEqual(state["providers"]["mode"], cfg.PROVIDER_MODE_GEMINI)
        self.assertEqual(state["providers"]["sidecar"], "codex_cli")
        self.assertEqual(state["assistant_name"], "JARVIS")
        self.assertNotIn("local_only", state)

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
