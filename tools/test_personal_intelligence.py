"""Thozha 5.0 personal-intelligence pass: self-config, voices, diagnostics,
island lifecycle. Unfamiliar phrasings, no provider calls."""
import json
import os
import sys
import tempfile
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))


class VoiceCatalogTests(unittest.TestCase):
    def test_registers_and_pick(self):
        from core import voice_catalog as vc
        self.assertGreaterEqual(len(vc.by_register("feminine")), 10)
        self.assertGreaterEqual(len(vc.by_register("masculine")), 10)
        self.assertEqual(vc.VOICES[vc.pick(register="lady")][0], "feminine")
        self.assertEqual(vc.VOICES[vc.pick(register="guy")][0], "masculine")
        self.assertEqual(vc.pick(style="warm"), "Sulafat")
        self.assertNotEqual(vc.pick(register="feminine", current="Aoede"), "Aoede")
        self.assertEqual(vc.normalise("kOrE"), "Kore")
        self.assertEqual(vc.normalise("Bogus"), "")


class SelfToolTests(unittest.TestCase):
    def setUp(self):
        self.cfg = {"voice_name": "Charon"}
        from memory import config_manager as cm
        self.p = [mock.patch.object(cm, "load_api_keys", lambda: dict(self.cfg)),
                  mock.patch.object(cm, "save_voice", self._save_voice),
                  mock.patch.object(cm, "update_config", lambda **f: self.cfg.update(f)),
                  mock.patch.object(cm, "save_language_pref",
                                    lambda v: self.cfg.update(language_pref=v))]
        for x in self.p:
            x.start()

    def tearDown(self):
        for x in self.p:
            x.stop()

    def _save_voice(self, v):
        if v != self.cfg.get("voice_name"):
            self.cfg["previous_voice_name"] = self.cfg.get("voice_name")
        self.cfg["voice_name"] = v

    def _run(self, **params):
        from actions.thozha_self import thozha_self

        class P:
            reconnects = 0
            muted = False

            def on_voice_change(self):
                P.reconnects += 1
        player = P()
        return thozha_self(params, player=player), player

    def test_feminine_request_changes_real_voice_and_reconnects(self):
        from core import voice_catalog as vc
        out, pl = self._run(operation="set_voice", value="a woman's voice please")
        self.assertIn("changed=true", out.replace(" ", "").lower())
        self.assertEqual(vc.VOICES[self.cfg["voice_name"]][0], "feminine")
        self.assertEqual(pl.reconnects, 1)

    def test_previous_voice_round_trip(self):
        self._run(operation="set_voice", value="Leda")
        self._run(operation="set_voice", value="previous")
        self.assertEqual(self.cfg["voice_name"], "Charon")

    def test_unknown_voice_asks(self):
        out, pl = self._run(operation="set_voice", value="robot pirate")
        self.assertIn("ask", out.lower())
        self.assertEqual(pl.reconnects, 0)

    def test_status_never_leaks_secrets(self):
        self.cfg["gemini_api_key"] = "AIzaSECRETSECRETSECRETSECRET123"
        out, _ = self._run(operation="status")
        self.assertNotIn("SECRET", out)
        self.assertIn("voice", out)

    def test_mute_uses_player(self):
        out, pl = self._run(operation="mute")
        self.assertTrue(pl.muted)

    def test_tool_description_steers_away_from_macos(self):
        from actions.thozha_self import TOOL
        self.assertIn("NEVER change macOS Spoken Content", TOOL["description"])


class DiagnosticsTests(unittest.TestCase):
    def test_trace_redacts_and_classifies(self):
        from core import diagnostics as d
        with tempfile.TemporaryDirectory() as t:
            with mock.patch.object(d, "LOG_DIR", Path(t)), \
                 mock.patch.object(d, "TRACE", Path(t) / "trace.jsonl"):
                tr = d.start("desktop", "desktop_agent", target="token=abc123")
                d.finish(tr, "status=unverified action=desktop_agent")
                rows = d.recent()
                self.assertEqual(rows[0]["status"], "unverified")
                self.assertNotIn("abc123", json.dumps(rows))
                self.assertTrue(d.export_report(Path(t) / "r.json").exists())

    def test_rotation_is_bounded(self):
        from core import diagnostics as d
        with tempfile.TemporaryDirectory() as t:
            with mock.patch.object(d, "LOG_DIR", Path(t)), \
                 mock.patch.object(d, "TRACE", Path(t) / "trace.jsonl"), \
                 mock.patch.object(d, "MAX_BYTES", 2000):
                for i in range(400):
                    d.event("ui", "x", n=i)
                self.assertLessEqual(len(list(Path(t).glob("trace.jsonl*"))), d.KEEP)


class FollowupTests(unittest.TestCase):
    def test_followup_detection(self):
        from actions.desktop_agent import _is_followup
        for g in ("now open that folder", "go back", "click the second one",
                  "try a different approach", "no, the other window"):
            self.assertTrue(_is_followup(g), g)
        self.assertFalse(_is_followup("open Safari and search for weather in Chennai tomorrow "
                                      "then save the page as pdf on my desktop please now ok"))


@unittest.skipUnless(sys.platform == "darwin", "Qt island")
class IslandLifecycleTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
        from PyQt6.QtWidgets import QApplication
        cls.app = QApplication.instance() or QApplication([])

    def make(self):
        from gui.island import ThozhaIsland
        isl = ThozhaIsland(mode="top-centre")
        isl._native_level = lambda: None
        return isl

    def test_mic_open_is_not_listening(self):
        isl = self.make()
        isl.set_state("LISTENING")
        self.assertEqual(isl.state, "collapsed")

    def test_room_noise_does_not_trigger_listening(self):
        isl = self.make()
        isl.set_state("LISTENING")
        for _ in range(200):
            isl.set_level(0.06)
        self.assertEqual(isl.state, "collapsed")

    def test_speech_then_silence_releases(self):
        from gui import island
        isl = self.make()
        isl.set_state("LISTENING")
        isl.set_level(0.6)
        self.assertEqual(isl.state, "listening")
        isl._voice_at -= island.VOICE_RELEASE_S + 0.1
        isl._tick()
        self.assertEqual(isl.state, "collapsed")

    def test_only_running_agents_counted_and_open_panel_not_resized(self):
        isl = self.make()
        isl.on_task_event("a", "running", "Research", "reading")
        isl.on_task_event("b", "queued", "Verify", "")
        self.assertEqual(isl._running_count(), 1)
        isl.hover.force_open()
        h = isl._open_h()
        isl.on_task_event("c", "running", "Build", "")
        self.assertEqual(isl._open_h(), h)
        isl.on_task_event("a", "done", "Research", "")
        self.assertEqual(isl._running_count(), 1)

    def test_voice_states_glow_instead_of_growing(self):
        isl = self.make()
        rw, rh = isl._rest_size()
        isl.set_state("SPEAKING")
        w, h = isl._compact_size()
        self.assertLess(w - rw, 40)
        self.assertEqual(h, rh)


if __name__ == "__main__":
    unittest.main()
