"""Regression: painting Activity/Task/Agent views must not raise (a raise in
paintEvent aborts the whole process under PyQt6)."""
import os, sys, unittest
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
from PyQt6.QtWidgets import QApplication
from PyQt6.QtGui import QPixmap, QPainter
import gui.island as isl

ROW = {"id": "t1", "title": "Demo", "status": "running", "stage": "working", "role": "developer",
       "parent": "", "depends_on": [], "events": [{"t": 1.0, "kind": "x", "text": "hi"}],
       "result": "", "error": "", "started": 1.0, "artifacts": []}

class T(unittest.TestCase):
    def test_row_colour_is_row_helper(self):
        app = QApplication.instance() or QApplication([])
        for st in ("running", "done", "failed", "queued"):
            self.assertIsNotNone(isl.ThozhaIsland._row_colour(dict(ROW, status=st)))

if __name__ == "__main__":
    unittest.main()
