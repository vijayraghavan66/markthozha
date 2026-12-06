"""Routing checks for provider-only use when Gemini credentials are absent."""
from __future__ import annotations

import unittest
import tempfile
from unittest.mock import patch
from pathlib import Path

from core import gemini
from memory import config_manager


class GeminiProviderRoutingTests(unittest.TestCase):
    def test_clean_config_defaults_text_fallback_and_coding_to_codex_cli(self):
        with patch.object(config_manager, "load_api_keys", return_value={}):
            self.assertEqual(config_manager.get_sidecar_provider(), "codex_cli")
            self.assertEqual(config_manager.get_coding_provider(), "codex_cli")
        with patch.object(config_manager, "get_providers", return_value={"sidecar": "", "coding": ""}):
            self.assertEqual(config_manager.get_sidecar_provider(), "")
            self.assertEqual(config_manager.get_coding_provider(), "")

    def test_clean_install_uses_codex_sidecar_even_before_config_file_exists(self):
        previous = gemini._prov_cache
        try:
            with tempfile.TemporaryDirectory() as tmp:
                with patch.object(gemini, "_KEY_FILE", Path(tmp) / "missing.json"), \
                        patch("memory.config_manager.get_sidecar_provider", return_value="codex_cli"), \
                        patch("memory.config_manager.get_sidecar_first", return_value=False):
                    gemini._prov_cache = (-1, "", False)
                    self.assertEqual(gemini._provider_settings(), ("codex_cli", False))
                    self.assertEqual(gemini._provider_rungs(gemini.FAST),
                                     (gemini.PROVIDER_PREFIX + "codex_cli",))
        finally:
            gemini._prov_cache = previous

    def test_explicit_codex_provider_is_not_discarded_without_gemini_key(self):
        with patch.object(gemini, "api_key", return_value=""), \
                patch.object(gemini, "_provider_rungs", return_value=()), \
                patch.object(gemini, "_provider_call",
                             return_value=gemini._Reply("Codex answered.")) as call:
            response = gemini.call("Reply briefly.", provider="codex_cli")

        self.assertEqual(response.text, "Codex answered.")
        self.assertEqual(call.call_args.args[0], gemini.PROVIDER_PREFIX + "codex_cli")

    def test_no_key_and_no_provider_still_returns_none(self):
        with patch.object(gemini, "api_key", return_value=""), \
                patch.object(gemini, "_provider_rungs", return_value=()), \
                patch.object(gemini, "_provider_call") as call:
            response = gemini.call("Reply briefly.")

        self.assertIsNone(response)
        call.assert_not_called()


if __name__ == "__main__":
    unittest.main()
