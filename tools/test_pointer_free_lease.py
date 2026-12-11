"""Regression: after typing, a follow-up click must not be cancelled by mouse motion.

Pointer-free Accessibility actions (AXPress / AXSelectedText) never use the
physical cursor, so the owner lease for them ignores pointer-motion counters
while still cancelling on human key presses, clicks and scrolls.
"""
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))

from core import native_desktop  # noqa: E402

# key, flags, ldown, rdown, odown, wheel | move, ldrag, rdrag, odrag
_BASE = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0)


class _Counters:
    def __init__(self):
        self.now = list(_BASE)

    def __call__(self, include_motion=True):
        return tuple(self.now if include_motion else self.now[:6])


class PointerFreeLeaseTest(unittest.TestCase):
    def _lease(self, counters, **kw):
        patches = [
            mock.patch.object(native_desktop.sys, "platform", "darwin"),
            mock.patch.object(native_desktop, "require_desktop", lambda **_: None),
            mock.patch("core.desktop_session.hardware_activity", counters),
        ]
        for p in patches:
            p.start()
            self.addCleanup(p.stop)
        return native_desktop.owner_lease(timeout=30, **kw)

    def test_mouse_motion_does_not_cancel_pointer_free_lease(self):
        c = _Counters()
        with self._lease(c, include_motion=False) as check:
            c.now[6] += 40          # user moves the mouse between type and click
            check()                 # must not raise

    def test_human_click_still_cancels_pointer_free_lease(self):
        c = _Counters()
        with self.assertRaises(native_desktop._Stop):
            with self._lease(c, include_motion=False) as check:
                c.now[2] += 1       # a real mouse-down
                check()

    def test_default_lease_still_cancels_on_motion(self):
        c = _Counters()
        with self.assertRaises(native_desktop._Stop):
            with self._lease(c) as check:
                c.now[6] += 1
                check()


class ToggleCountsAsChangeTest(unittest.TestCase):
    def test_checked_state_changes_signature(self):
        from core import desktop_agent
        from types import SimpleNamespace as NS

        def obs(checked):
            el = NS(role="checkbox", label="bold", rect=(0, 0, 10, 10), checked=checked)
            return NS(nodes={1: NS(element=el)})

        self.assertNotEqual(desktop_agent._signature(obs(False)),
                            desktop_agent._signature(obs(True)))


if __name__ == "__main__":
    unittest.main()
