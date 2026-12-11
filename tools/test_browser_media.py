"""Browser media control must verify real player state, never trust a click."""
import unittest
from unittest import mock

from core import real_browser as rb
from core import outcome


class MediaIntent(unittest.TestCase):
    def test_play_descriptions_route_to_media(self):
        for d in ("Play button", "play", "video player", "the video", "Resume"):
            self.assertEqual(rb.looks_like_media_click(d), "play", d)
        self.assertEqual(rb.looks_like_media_click("Pause button"), "pause")
        for d in ("Playlist settings sidebar entry for my uploads", "Subscribe", ""):
            self.assertIsNone(rb.looks_like_media_click(d), d)


class AxFallback(unittest.TestCase):
    def _run(self, labels, op):
        seq = iter(labels)
        with mock.patch.object(rb, "_ax_media_button", side_effect=lambda app: (object(), next(seq))), \
             mock.patch("ApplicationServices.AXUIElementPerformAction", create=True), \
             mock.patch.object(rb, "_osa", return_value=(True, "https://www.youtube.com/watch")), \
             mock.patch("time.sleep"):
            return rb._media_keyboard_fallback(op, "chrome", "js off")

    def test_play_verified_by_label_flip(self):
        r = self._run(["Play (k)", "Pause (k)"], "play")
        self.assertFalse(outcome.is_problem(r)); self.assertIn("verified=true", r)

    def test_already_playing_is_not_toggled(self):
        r = self._run(["Pause (k)"], "play")
        self.assertIn("already=true", r)

    def test_no_state_change_is_reported_as_failure(self):
        r = self._run(["Play (k)"] * 20, "play")
        self.assertTrue(outcome.is_problem(r))

    def test_no_control_and_no_js_fails_honestly(self):
        with mock.patch.object(rb, "_ax_media_button", return_value=(None, "")), \
             mock.patch.object(rb, "_osa", return_value=(True, "https://example.com")), \
             mock.patch("time.sleep"):
            r = rb._media_keyboard_fallback("play", "chrome", "js off")
        self.assertTrue(outcome.is_problem(r))


if __name__ == "__main__":
    unittest.main()
