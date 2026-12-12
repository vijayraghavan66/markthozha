"""Pure tests for Thozha Pointer 2.0 motion and choreography (no display)."""
import unittest

from gui.cursor_motion import (Beat, Choreographer, CursorSettings, Spring2D,
                               caption, normalize_event)


class SpringTests(unittest.TestCase):
    def test_frame_rate_independent(self):
        a, b = Spring2D(0, 0), Spring2D(0, 0)
        a.target(500, 200); b.target(500, 200)
        for _ in range(60):
            a.step(1 / 60)
        for _ in range(120):
            b.step(1 / 120)
        self.assertAlmostEqual(a.x, b.x, delta=0.5)
        self.assertAlmostEqual(a.y, b.y, delta=0.5)

    def test_accelerates_then_decelerates_without_overshoot(self):
        s = Spring2D(0, 0); s.target(400, 0)
        speeds, xs = [], []
        for _ in range(90):
            s.step(1 / 60); speeds.append(s.speed); xs.append(s.x)
        peak = speeds.index(max(speeds))
        self.assertGreater(peak, 0)
        self.assertLess(speeds[-1], speeds[peak])
        self.assertLessEqual(max(xs), 400.5)
        self.assertTrue(s.settled)

    def test_stall_is_stable(self):
        s = Spring2D(0, 0); s.target(1000, 1000)
        s.step(5.0)
        self.assertLessEqual(s.x, 1000.5)

    def test_retarget_keeps_velocity(self):
        s = Spring2D(0, 0); s.target(300, 0)
        for _ in range(10):
            s.step(1 / 60)
        v = s.vx; s.target(300, 300); s.step(1 / 60)
        self.assertGreater(s.vx, 0.3 * v)


class ChoreographyTests(unittest.TestCase):
    def test_rapid_events_each_get_dwell(self):
        c = Choreographer(CursorSettings(min_dwell=0.4))
        for i in range(3):
            c.push(Beat("dispatched", i * 100, 0, f"b{i}"), 0.0)
        self.assertEqual(c.advance(0.0).label, "b0")
        self.assertIsNone(c.advance(0.1))
        self.assertEqual(c.advance(0.45).label, "b1")

    def test_overflow_drops_movement_not_facts(self):
        c = Choreographer(CursorSettings(max_queue=3))
        c.push(Beat("point", 0, 0, "p1"), 0)
        for i in range(3):
            c.push(Beat("dispatched", 0, 0, f"c{i}"), 0)
        self.assertEqual([b.label for b in c.queue], ["c0", "c1", "c2"])

    def test_cancel_clears_immediately(self):
        c = Choreographer()
        c.push(Beat("point", 0, 0), 0); c.advance(0)
        c.push(Beat("cancel", 0, 0), 0.01)
        self.assertTrue(c.idle)

    def test_guidance_holds_longer(self):
        c = Choreographer(CursorSettings(hold=1, guidance_hold=5))
        c.push(Beat("highlight", 0, 0), 0); c.advance(0)
        self.assertFalse(c.expired(3))
        self.assertTrue(c.expired(6))

    def test_demo_mode_slower(self):
        self.assertGreater(CursorSettings(demo=True).dwell, CursorSettings().dwell)
        self.assertLess(CursorSettings(demo=True).stiffness, CursorSettings().stiffness)


class NormalizeTests(unittest.TestCase):
    def test_undelivered_click_never_rendered_as_done(self):
        self.assertIsNone(normalize_event({"phase": "click", "x": 1, "y": 1, "delivered": False}))

    def test_guidance_requires_observed(self):
        self.assertIsNone(normalize_event({"phase": "point", "x": 1, "y": 1}))
        self.assertEqual(normalize_event({"phase": "point", "x": 1, "y": 1, "observed": True}).kind, "point")
        self.assertIsNone(normalize_event({"phase": "point", "x": 1, "y": 1, "observed": True, "delivered": True}))

    def test_type_never_shows_contents(self):
        b = normalize_event({"phase": "type", "x": 1, "y": 1, "delivered": True, "label": "secret"})
        self.assertEqual(b.label, ""); self.assertEqual(caption(b), "Typing")

    def test_intent_and_failed_distinct_from_dispatched(self):
        i = normalize_event({"kind": "intent", "x": 1, "y": 1, "label": "OK"})
        f = normalize_event({"kind": "failed", "x": 1, "y": 1, "label": "OK"})
        d = normalize_event({"phase": "dispatched", "action": "click", "x": 1, "y": 1, "label": "OK"})
        self.assertEqual({caption(i), caption(f), caption(d)},
                         {"About to click · OK", "Couldn't reach · OK", "Clicked · OK"})

    def test_clear_is_cancel(self):
        self.assertEqual(normalize_event({"phase": "clear"}).kind, "cancel")

    def test_bad_coordinates_rejected(self):
        self.assertIsNone(normalize_event({"kind": "point", "x": float("nan"), "y": 1}))


if __name__ == "__main__":
    unittest.main()
