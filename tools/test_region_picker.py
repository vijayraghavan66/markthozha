"""Opt-in GUI regressions; Qt events go only to in-process test widgets."""
import unittest

from PyQt6.QtCore import QPoint, Qt
from PyQt6.QtTest import QTest
from PyQt6.QtWidgets import QApplication

from gui.region_picker import RegionPicker, selected_region


class RegionGeometryTests(unittest.TestCase):
    def test_reverse_drag_in_negative_display_points(self):
        self.assertEqual(selected_region((100, 76), (8, 4), (-1440, -200, 1440, 900)),
                         (-1432, -196, 92, 72))

    def test_clamp_to_one_display_and_reject_tiny_drags(self):
        self.assertEqual(selected_region((-15, 3), (128, 110), (80, 100, 120, 100)),
                         (80, 103, 120, 97))
        self.assertIsNone(selected_region((5, 5), (8, 20), (0, 0, 100, 100)))


class RegionPickerTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.app = QApplication.instance() or QApplication([])
        if cls.app.platformName() != "offscreen":
            raise unittest.SkipTest("Set QT_QPA_PLATFORM=offscreen; these tests must not take desktop focus.")

    def setUp(self):
        self.picker = RegionPicker(None, self.app.primaryScreen())
        self.selections = []
        self.picker.selected.connect(lambda display, region: self.selections.append((display, region, self.picker.isVisible())))
        self.picker.show()
        self.app.processEvents()

    def test_drag_hides_before_emitting_exact_selection(self):
        QTest.mousePress(self.picker, Qt.MouseButton.LeftButton, pos=QPoint(40, 45))
        QTest.mouseMove(self.picker, pos=QPoint(20, 15))
        self.picker.repaint()
        QTest.mouseRelease(self.picker, Qt.MouseButton.LeftButton, pos=QPoint(20, 15))
        x, y, w, h = self.app.primaryScreen().geometry().getRect()
        self.assertEqual(self.selections, [((x, y, w, h), (x + 20, y + 15, 20, 30), False)])

    def test_escape_hides_without_authorizing_capture(self):
        QTest.keyClick(self.picker, Qt.Key.Key_Escape)
        self.assertFalse(self.picker.isVisible())
        self.assertEqual(self.selections, [])
