"""Click verification must look at the clicked control, not the whole window.

Regression for VS Code "Accept changes" (2026-12-11): the chat panel kept
streaming, so a whole-window diff reported success when nothing happened.
"""
import unittest

from core import ui_observation as uio
from core.screenview import Element


def el(eid, label, rect, role="button", **kw):
    x, y, w, h = rect
    return Element(eid=eid, role=role, name=label, value="", left=x, top=y,
                   width=w, height=h, **kw)


def obs(elements, title="Editor"):
    o = uio.Observation(app="Code", title=title, pid=1, window_id=1,
                        window_rect=(0, 0, 1000, 800), nodes={}, usable=True)
    for e in elements:
        o.nodes[e.eid] = uio.Node(element=e)
    return o


class TargetEffect(unittest.TestCase):
    def test_unrelated_streaming_text_is_not_evidence(self):
        btn = el(1, "Keep edits", (500, 100, 120, 20))
        before = obs([btn, el(2, "partial reply", (0, 300, 400, 20), role="text")])
        after = obs([btn, el(2, "partial reply that keeps growing", (0, 300, 400, 40), role="text")])
        self.assertEqual(uio.target_effect(before, after, btn), "")

    def test_control_disappearing_is_evidence(self):
        btn = el(1, "Keep edits", (500, 100, 120, 20))
        self.assertTrue(uio.target_effect(obs([btn]), obs([]), btn))

    def test_toggle_state_is_evidence(self):
        off = el(1, "Wrap", (10, 10, 30, 20), role="checkbox", checked=False)
        on = el(1, "Wrap", (10, 10, 30, 20), role="checkbox", checked=True)
        self.assertEqual(uio.target_effect(obs([off]), obs([on]), off), "its on/off state changed")

    def test_fewer_twins_is_evidence(self):
        a, b = el(1, "Approve", (500, 100, 120, 20)), el(2, "Approve", (300, 200, 20, 16))
        self.assertTrue(uio.target_effect(obs([a, b]), obs([a]), a))


class DuplicateNames(unittest.TestCase):
    def test_primary_copy_is_chosen(self):
        big = el(5, "Approve all", (500, 100, 120, 22))
        small = [el(i, "Approve all", (200, 100 + 25 * i, 22, 16)) for i in range(1, 4)]
        hit, _ = uio.resolve(obs(small + [big]), "approve all")
        self.assertIsNotNone(hit)
        self.assertEqual(hit.eid, 5)

    def test_equal_copies_are_ambiguous(self):
        twins = [el(i, "Approve all", (200, 100 + 25 * i, 22, 16)) for i in range(1, 4)]
        hit, cands = uio.resolve(obs(twins), "approve all")
        self.assertIsNone(hit)
        self.assertGreater(len(cands), 1)


if __name__ == "__main__":
    unittest.main()
