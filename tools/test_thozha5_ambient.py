"""Thozha 5.0 ambient layer: island truthfulness, capture lifecycle, clipboard
privacy. Unit tests only — they are not physical acceptance."""
import os
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from core import temp_capture
from core.clipboard_privacy import is_sensitive


class CaptureLifecycle(unittest.TestCase):
    def test_temporary_deleted_on_success_and_failure(self):
        with temp_capture.temporary() as p:
            p.write_bytes(b"x")
            self.assertTrue(p.exists())
        self.assertFalse(p.exists())
        try:
            with temp_capture.temporary() as q:
                q.write_bytes(b"x")
                raise RuntimeError("cancelled")
        except RuntimeError:
            pass
        self.assertFalse(q.exists())

    def test_never_deletes_files_it_did_not_create(self):
        with tempfile.NamedTemporaryFile(suffix=".png", delete=False) as f:
            user = Path(f.name)
        try:
            self.assertFalse(temp_capture.release(user))
            self.assertTrue(user.exists())
            # even a lookalike name outside the private dir survives
            look = Path(tempfile.gettempdir()) / (temp_capture.PREFIX + "user.png")
            look.write_bytes(b"x")
            self.assertFalse(temp_capture.release(look))
            self.assertTrue(look.exists())
            look.unlink()
        finally:
            user.unlink(missing_ok=True)

    def test_sweep_removes_stale_but_not_live(self):
        stale = temp_capture.new_path()
        live = temp_capture.new_path()
        with temp_capture._lock:
            temp_capture._live.discard(stale)   # simulate an interrupted session
        temp_capture.sweep_stale()
        self.assertFalse(stale.exists())
        self.assertTrue(live.exists())
        temp_capture.release(live)

    def test_private_dir_permissions(self):
        mode = temp_capture.capture_dir().stat().st_mode & 0o777
        self.assertEqual(mode, 0o700)


class ClipboardPrivacy(unittest.TestCase):
    def test_secrets_excluded(self):
        for s in ["sk-proj-abcdefghijklmnopqrstuvwx1234",
                  "password: hunter22", "-----BEGIN RSA PRIVATE KEY-----",
                  "4111 1111 1111 1111", "ghp_" + "a1B2" * 9,
                  "INTERNAL ONLY roadmap for Q3"]:
            self.assertTrue(is_sensitive(s), s)

    def test_ordinary_text_allowed(self):
        for s in ["Meeting moved to Thursday at 3pm",
                  "https://example.com/article/how-tides-work",
                  "def add(a, b): return a + b"]:
            self.assertFalse(is_sensitive(s), s)


class IslandTruthfulness(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from PyQt6.QtWidgets import QApplication
        cls.app = QApplication.instance() or QApplication([])

    def make(self):
        from gui.island import ThozhaIsland
        isl = ThozhaIsland(mode="top-centre")
        isl._reduce = True
        return isl

    def test_listening_without_audio_stays_collapsed(self):
        isl = self.make()
        isl.set_state("LISTENING")
        self.assertEqual(isl.state, "collapsed")   # no fake listening animation

    def test_real_level_expands_and_drives_bars(self):
        isl = self.make()
        isl.set_level(0.7)
        self.assertEqual(isl.state, "listening")
        for _ in range(20):
            isl._last -= 0.016
            isl._tick()
        self.assertGreater(max(isl._bars), 0.1)

    def test_bars_decay_without_audio(self):
        isl = self.make()
        isl.set_level(0.7)
        isl._level_at -= 5
        for _ in range(200):
            isl._last -= 0.016
            isl._tick()
        self.assertLess(max(isl._bars), 0.02)

    def test_task_lifecycle_from_real_events(self):
        isl = self.make()
        isl.on_task_event("t1", "running", "Research tides", "searching")
        self.assertEqual(isl.state, "working")
        self.assertIn("Research tides", isl._row_text())
        self.assertNotIn("%", isl._row_text())     # no invented percentages
        isl.on_task_event("t1", "done", "Research tides", "")
        self.assertEqual(isl.state, "done")
        self.assertEqual(isl._tasks, {})

    def test_approval_never_approves(self):
        isl = self.make()
        approvals = []
        isl.submit_text.connect(approvals.append)
        isl.show_approval("Share screen", "detail")
        self.assertEqual(isl.state, "approval")
        self.assertEqual(approvals, [])
        isl.hide_approval()
        self.assertNotEqual(isl.state, "approval")


if __name__ == "__main__":
    unittest.main()
