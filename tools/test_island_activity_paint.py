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


class RenderViews(unittest.TestCase):
    """Actually paint every Activity view (paint exceptions abort the process)."""
    def test_all_views_paint(self):
        import time
        app = QApplication.instance() or QApplication([])
        i = isl.ThozhaIsland(mode="top-centre"); i._reduce = True
        now = time.time()
        base = {"stage": "working", "depends_on": [], "events": [{"t": now, "kind": "state", "text": "step"}],
                "result": "ok", "error": "", "started": now - 5, "artifacts": ["a.py"], "title": "x"}
        rows = [dict(base, id="p", status="running", role="supervisor", parent="", title="Parent"),
                dict(base, id="c1", status="running", role="developer", parent="p", title="Dev"),
                dict(base, id="c2", status="queued", role="verifier", parent="p", title="Ver")]
        i.apply_snapshot(rows)
        i.hover.state = i.hover.PINNED
        for view, d, a in (("chat", "", ""), ("activity", "", ""), ("task", "p", ""), ("agent", "p", "c1")):
            i._view, i._detail_id, i._agent_id = view, d, a
            for sub in ("events", "result"):
                i._sub = sub
                pm = QPixmap(i.size()); pm.fill()
                p = QPainter(pm); i.render(p); p.end()
        i._open_detail("c1"); i._go_back(); i._go_back()
        pm = i.grab()
        self.assertFalse(pm.isNull())
