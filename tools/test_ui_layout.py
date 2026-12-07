"""Responsive side-rail layout policy checks without launching Mark or audio."""
from __future__ import annotations

import unittest
from types import SimpleNamespace
from unittest.mock import patch

from PyQt6.QtCore import Qt
from PyQt6.QtWidgets import QApplication, QHBoxLayout, QMainWindow, QWidget

from gui.window import MainWindow
from gui.widgets import TaskRow


class ResponsiveLayoutTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])

    def _window(self, width, height, hud=False):
        window = MainWindow.__new__(MainWindow)
        QMainWindow.__init__(window)
        window.resize(width, height)
        root = QWidget()
        body = QHBoxLayout(root)
        left, center, right = QWidget(), QWidget(), QWidget()
        body.addWidget(left)
        body.addWidget(center, stretch=1)
        body.addWidget(right)
        window.setCentralWidget(root)
        window._left_panel = left
        window._right_panel = right
        window._body_layout = body
        with patch("gui.window.LOOK", SimpleNamespace(
                hud=hud, module_on=lambda _key: False)):
            window._fit_side_columns()
        return window, left, center, right

    def test_compact_rail_uses_available_height_and_keeps_center_at_narrow_size(self):
        window, left, center, right = self._window(820, 620)
        self.assertEqual(left.width(), 172)
        self.assertEqual(right.width(), 248)
        self.assertEqual(left.sizePolicy().verticalPolicy(),
                         left.sizePolicy().Policy.Expanding)
        self.assertEqual(left.maximumHeight(), int(window.height() * 0.56))
        self.assertGreaterEqual(820 - left.width() - right.width(), 400)

    def test_side_rails_scale_up_with_a_wide_window(self):
        _window, left, _center, right = self._window(1400, 900)
        self.assertEqual(left.width(), 250)
        self.assertEqual(right.width(), 378)

    def test_hud_appearance_keeps_tall_module_rail_available(self):
        _window, left, _center, right = self._window(1000, 760, hud=True)
        self.assertEqual(left.maximumHeight(), 16777215)
        self.assertEqual(right.width(), 290)

    def test_agent_wait_state_is_visibly_distinct_in_task_row(self):
        row = TaskRow()
        task = {"status": "waiting_children", "used": {"seconds": 0},
                "budget": {"minutes": 5}}
        self.assertEqual(row._state_text(task), "AGENTS")
        self.assertIn("waiting_children", row._COLOURS)


if __name__ == "__main__":
    unittest.main()
