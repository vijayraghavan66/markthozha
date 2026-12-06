"""Routing checks for provider-only use when Gemini credentials are absent."""
from __future__ import annotations

import unittest
from unittest.mock import patch

from core import gemini


class GeminiProviderRoutingTests(unittest.TestCase):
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
