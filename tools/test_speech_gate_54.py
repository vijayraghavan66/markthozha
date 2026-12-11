import tempfile
import unittest
from pathlib import Path

import numpy as np

from core.speech_gate import SpeechGate, transcript_plausible


def tone(amp, n=1024):
    t = np.arange(n) / 16000
    return (amp * np.sin(2 * np.pi * 220 * t)).astype(np.int16)


def noise(amp, n=1024, seed=0):
    return (np.random.default_rng(seed).normal(0, amp, n)).astype(np.int16)


class GateTests(unittest.TestCase):
    def test_room_noise_becomes_silence(self):
        g = SpeechGate()
        for i in range(60):
            out = g.process(noise(80, seed=i))
            self.assertEqual(out, [bytes(2048)])
        self.assertEqual(g.stats.passed, 0)

    def test_speech_passes_with_preroll_and_hangover(self):
        g = SpeechGate()
        for i in range(30):
            g.process(noise(80, seed=i))
        first = g.process(tone(4000))
        self.assertEqual(first, [bytes(2048)])          # attack not yet met
        opened = g.process(tone(4000))
        self.assertGreater(len(opened), 1)              # pre-roll flushed
        self.assertEqual(opened[-1], tone(4000).tobytes())
        # brief pause inside speech stays open
        self.assertNotEqual(g.process(noise(80, seed=99))[0], bytes(2048))
        for i in range(20):
            g.process(noise(80, seed=200 + i))
        self.assertFalse(g.is_open)

    def test_single_click_rejected(self):
        g = SpeechGate()
        for i in range(30):
            g.process(noise(80, seed=i))
        g.process(tone(6000))
        self.assertEqual(g.process(noise(80, seed=5)), [bytes(2048)])
        self.assertEqual(g.stats.onsets, 0)

    def test_disabled_passthrough(self):
        g = SpeechGate(enabled=False)
        b = noise(50)
        self.assertEqual(g.process(b), [b.tobytes()])

    def test_output_length_preserved(self):
        g = SpeechGate()
        for i in range(10):
            for c in g.process(noise(80, seed=i)):
                self.assertEqual(len(c), 2048)


class PlausibilityTests(unittest.TestCase):
    def test_expected(self):
        for t in ["Hello, kekudha unaku?", "கேக்குதா உனக்கு?", "open safari"]:
            self.assertTrue(transcript_plausible(t, "ta"), t)

    def test_noise_scripts(self):
        for t in ["¿Qué tal?", "루비는 미리오", "पावे टिक टिक गया", "응."]:
            self.assertFalse(transcript_plausible(t, "ta"), t)


class ConversationNoiseTests(unittest.TestCase):
    def setUp(self):
        from memory.conversations import ConversationStore

        class H:
            def conversations(self):
                return []
            def list(self, **k):
                return []
        self.tmp = tempfile.TemporaryDirectory()
        self.st = ConversationStore(Path(self.tmp.name) / "c.json", history=H())

    def tearDown(self):
        self.tmp.cleanup()

    def test_noise_does_not_title(self):
        cid = self.st.create()
        self.st.touch(cid, "user", "¿Qué tal?")
        self.assertEqual(self.st.get(cid)["title"], "New conversation")
        self.st.touch(cid, "user", "Leah")
        self.assertEqual(self.st.get(cid)["title"], "New conversation")
        self.st.touch(cid, "user", "Open my portfolio project")
        self.assertEqual(self.st.get(cid)["title"], "Open my portfolio project")

    def test_cleanup_archives_only_candidates_never_active(self):
        good = self.st.create("Portfolio website plan")
        bad = self.st.create("루비는 미리오")
        act = self.st.create("¿Es de la")          # active
        ids = {c["id"] for c in self.st.cleanup_candidates()}
        self.assertIn(bad, ids)
        self.assertNotIn(good, ids)
        self.assertNotIn(act, ids)
        self.assertEqual(self.st.archive_many(ids | {act}), 1)
        self.assertTrue(self.st.get(bad)["archived"])
        self.assertFalse(self.st.get(act)["archived"])
        self.assertTrue(self.st.archive(bad, False))   # reversible

    def test_restart_restores_active(self):
        from memory.conversations import ConversationStore
        cid = self.st.create("Keep me")
        st2 = ConversationStore(self.st.path, history=self.st._history)
        self.assertEqual(st2.active(), cid)


class QuietSpeechRegression(unittest.TestCase):
    """The pre-5.4.1 average-based floor silenced speech 5-8 dB above the room."""

    def _signal(self, snr_db, seed=0):
        import numpy as np
        rng = np.random.default_rng(seed)
        R = 16000
        x = rng.normal(0, 60, R * 8)
        t = np.arange(R * 3) / R
        amp = 60 * 10 ** (snr_db / 20) * np.sqrt(2)
        x[R * 3:R * 6] += amp * np.sin(2 * np.pi * 180 * t) * (0.6 + 0.4 * np.sin(2 * np.pi * 3 * t))
        return np.clip(x, -32768, 32767).astype(np.int16)

    def test_quiet_speech_8db_passes(self):
        from core.speech_gate import SpeechGate, evaluate
        r = evaluate(self._signal(8), SpeechGate(min_rms=40))
        self.assertGreater(r["loud_retained_pct"], 90)

    def test_steady_noise_is_silenced(self):
        import numpy as np
        from core.speech_gate import SpeechGate, evaluate
        noise = np.random.default_rng(3).normal(0, 60, 16000 * 8).astype(np.int16)
        g = SpeechGate(min_rms=40)
        evaluate(noise, g)
        self.assertLess(g.stats.passed / g.stats.blocks, 0.05)

    def test_live_settings_apply_and_clamp(self):
        from core import speech_gate as sg
        from unittest import mock
        g = sg.SpeechGate()
        sg.register_live(g)
        try:
            with mock.patch("memory.config_manager.update_config") as up, \
                 mock.patch("memory.config_manager.load_api_keys", return_value={}):
                sg.apply_settings(ratio=99)
                self.assertEqual(g.ratio, 6.0)
                sg.apply_settings(enabled=False)
                self.assertFalse(g.enabled)
                self.assertTrue(up.called)
            m = sg.meter()
            self.assertTrue(m["available"])
            self.assertNotIn("text", m)
        finally:
            sg.register_live(None)


if __name__ == "__main__":
    unittest.main()
