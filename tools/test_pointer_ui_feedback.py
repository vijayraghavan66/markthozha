"""Visible UI feedback for passive ghost-cursor mapping failures."""
from __future__ import annotations

import inspect
import unittest
from types import SimpleNamespace

from gui.window import MainWindow
from gui.ghost_cursor import (
    _CURSOR_HOLD_SECONDS, map_screen_local_to_widget_local,
)


class _Log:
    def __init__(self):
        self.messages = []

    def append_log(self, message):
        self.messages.append(message)


class PointerUiFeedbackTests(unittest.TestCase):
    def test_mapping_failure_is_written_as_a_visible_system_message(self):
        log = _Log()
        window = SimpleNamespace(_log=log)
        MainWindow._on_pointer_mapping_failed(
            window, "Ghost cursor hidden: this desktop point could not be mapped safely."
        )
        self.assertEqual(log.messages, [
            "SYS: Ghost cursor hidden: this desktop point could not be mapped safely."
        ])

    def test_overlay_signal_is_connected_to_the_visible_handler(self):
        source = inspect.getsource(MainWindow.__init__)
        self.assertIn(
            "self._ghost_cursor.mapping_failed.connect(self._on_pointer_mapping_failed)",
            source,
        )

    def test_dispatched_cursor_highlight_remains_visible_long_enough_to_observe(self):
        self.assertGreaterEqual(_CURSOR_HOLD_SECONDS, 2.0)

    def test_screen_point_maps_through_actual_overlay_window_origin(self):
        # A displaced native overlay origin must not shift the painted point.
        local = map_screen_local_to_widget_local(
            (388, 664), (0, 0, 1512, 982), (0, -162))
        self.assertEqual(local, (388, 826))
        self.assertEqual((0 + local[0], -162 + local[1]), (388, 664))


if __name__ == "__main__":
    unittest.main()
