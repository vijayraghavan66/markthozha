"""Island lifecycle + hover state machine + motion invariants."""
import os
import sys
import unittest

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from gui.island_motion import Spring, HoverMachine, display_state  # noqa: E402


class HoverMachineTests(unittest.TestCase):
    def test_delay_then_open(self):
        m = HoverMachine(delay=0.12, grace=0.4)
        self.assertFalse(m.update(0.00, True))
        self.assertFalse(m.update(0.10, True))
        self.assertTrue(m.update(0.13, True))

    def test_brush_past_does_not_open(self):
        m = HoverMachine(delay=0.12)
        m.update(0.0, True)
        m.update(0.05, False)
        self.assertFalse(m.update(0.5, False))

    def test_grace_survives_brief_exit_and_reentry(self):
        m = HoverMachine(delay=0.0, grace=0.4)
        m.update(0.0, True)
        self.assertTrue(m.update(1.0, False))   # closing, still open
        self.assertTrue(m.update(1.2, True))    # back inside: no collapse
        self.assertEqual(m.state, "open")

    def test_closes_after_grace(self):
        m = HoverMachine(delay=0.0, grace=0.4)
        m.update(0.0, True)
        m.update(1.0, False)
        self.assertFalse(m.update(1.45, False))

    def test_focused_typing_never_collapses(self):
        m = HoverMachine(delay=0.0, grace=0.1)
        m.update(0.0, True)
        for t in range(1, 50):
            self.assertTrue(m.update(t * 0.1, False, focused=True))

    def test_pin_ignores_pointer_and_unpins(self):
        m = HoverMachine(delay=0.0, grace=0.1)
        m.click()
        self.assertTrue(m.pinned)
        self.assertTrue(m.update(5.0, False))
        m.click(inside=False)
        self.assertFalse(m.update(5.0, False) and m.update(6.0, False))

    def test_escape_suppresses_reopen_until_pointer_leaves(self):
        m = HoverMachine(delay=0.0)
        m.update(0.0, True)
        m.escape()
        self.assertFalse(m.update(0.1, True))
        m.update(0.2, False)
        self.assertTrue(m.update(0.3, True))

    def test_rapid_flapping_has_no_flicker(self):
        """Pointer jitters across the edge every 30 ms for 3 s: once open, the
        island must stay open the whole time (no close/open toggles)."""
        m = HoverMachine(delay=0.12, grace=0.38)
        t, flips, last = 0.0, 0, None
        for i in range(100):
            o = m.update(t, i % 2 == 0)
            if last is not None and o != last:
                flips += 1
            last, t = o, t + 0.03
        self.assertLessEqual(flips, 1)


class SpringTests(unittest.TestCase):
    def run_to(self, s, hz, secs):
        for _ in range(int(secs * hz)):
            s.step(1.0 / hz)
        return s.value

    def test_frame_rate_independent(self):
        a, b = Spring(0, 380), Spring(0, 380)
        a.set(100)
        b.set(100)
        self.assertAlmostEqual(self.run_to(a, 60, 0.15), self.run_to(b, 120, 0.15), delta=0.5)

    def test_retarget_keeps_velocity(self):
        s = Spring(0, 380)
        s.set(100)
        for _ in range(6):
            s.step(1 / 120)
        v = s.vel
        s.set(0)       # reversal mid-flight
        self.assertEqual(s.vel, v)

    def test_settles_and_stops(self):
        s = Spring(0, 380)
        s.set(50)
        self.run_to(s, 120, 2)
        self.assertTrue(s.settled)
        self.assertFalse(s.step(1 / 120))

    def test_stall_does_not_explode(self):
        s = Spring(0, 380, 0.82)
        s.set(100)
        s.step(2.0)
        self.assertLess(abs(s.value), 200)


class PrecedenceTests(unittest.TestCase):
    def test_conversation_beats_tasks(self):
        self.assertEqual(display_state(approval=False, conversation="speaking",
                                       done=False, tasks=3, offline=False), "speaking")

    def test_approval_beats_everything(self):
        self.assertEqual(display_state(approval=True, conversation="listening",
                                       done=True, tasks=1, offline=True), "approval")

    def test_done_then_working_then_rest(self):
        f = dict(approval=False, conversation=None, offline=False)
        self.assertEqual(display_state(done=True, tasks=1, **f), "done")
        self.assertEqual(display_state(done=False, tasks=1, **f), "working")
        self.assertEqual(display_state(done=False, tasks=0, **f), "collapsed")


class IslandWidgetLifecycle(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from PyQt6.QtWidgets import QApplication
        cls.app = QApplication.instance() or QApplication([])

    def make(self):
        from gui.island import ThozhaIsland
        isl = ThozhaIsland(mode="top-centre")
        isl._reduce = True
        return isl

    def test_window_never_reflagged_on_state_changes(self):
        isl = self.make()
        flags = isl.windowFlags()
        isl.hover.click()
        isl._retarget()
        isl.on_task_event("t", "running", "Index notes", "reading")
        isl.set_state("OFFLINE")
        isl.collapse()
        self.assertEqual(isl.windowFlags(), flags)

    def test_disconnect_changes_state_not_presence(self):
        isl = self.make()
        isl.set_state("OFFLINE")
        self.assertEqual(isl.state, "offline")
        isl.set_state("LISTENING")
        self.assertEqual(isl.state, "collapsed")

    def test_rest_shape_is_visible_not_zero(self):
        isl = self.make()
        self.assertGreater(isl._w.value, 100)
        self.assertGreater(isl._h.value, 10)

    def test_task_events_do_not_resize_open_panel_width(self):
        isl = self.make()
        isl.hover.click()
        isl._retarget()
        w = isl._w.target
        isl.on_task_event("t", "running", "Build", "compiling")
        isl.on_task_event("t", "done", "Build", "")
        self.assertEqual(isl._w.target, w)
        self.assertTrue(isl.hover.is_open)

    def test_conversation_with_task_keeps_badge_state(self):
        isl = self.make()
        isl.on_task_event("t", "running", "Research", "search")
        isl.set_state("SPEAKING")
        self.assertEqual(isl.state, "speaking")
        isl.set_state("IDLE")
        self.assertEqual(isl.state, "working")


if __name__ == "__main__":
    unittest.main()
