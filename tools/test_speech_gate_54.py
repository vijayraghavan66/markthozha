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


if __name__ == "__main__":
    unittest.main()
