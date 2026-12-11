import os, time, unittest
os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")
from core.tasks.snapshot import island_snapshot


class FakeEngine:
    def __init__(self, tasks): self.t = tasks
    def list(self, n): return self.t
    def _workspace_artifacts(self, tid, n): return ["files/a.py"]


def T(i, status, parent="", agent="coder", **k):
    d = {"id": i, "status": status, "agent": agent, "title": i, "parent_task_id": parent,
         "started": time.time() - 5, "finished": 0, "events": [{"t": time.time(), "kind": "state", "text": "step"}],
         "children": []}
    d.update(k)
    return d


class Snapshot(unittest.TestCase):
    def test_statuses_distinct(self):
        rows = island_snapshot(FakeEngine([T("a", "running"), T("b", "queued"),
                                           T("c", "waiting_children"), T("d", "waiting_dependency")]))
        self.assertEqual({r["id"]: r["status"] for r in rows},
                         {"a": "running", "b": "queued", "c": "waiting", "d": "waiting"})

    def test_old_finished_dropped_and_detail_only_when_selected(self):
        old = T("o", "done", finished=time.time() - 99999, result="x")
        new = T("n", "running", result="secret-partial")
        rows = island_snapshot(FakeEngine([old, new]), detail_id="n")
        self.assertEqual([r["id"] for r in rows], ["n"])
        self.assertEqual(rows[0]["artifacts"], ["files/a.py"])


class Island(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        from PyQt6.QtWidgets import QApplication
        cls.app = QApplication.instance() or QApplication([])

    def make(self):
        from gui.island import ThozhaIsland
        i = ThozhaIsland(mode="top-centre"); i._reduce = True
        return i

    def rows(self, *specs):
        return island_snapshot(FakeEngine(list(specs)))

    def test_compact_never_grows_vertically(self):
        i = self.make(); rw, rh = i._rest_size()
        i.apply_snapshot(self.rows(T("p", "running", agent="general", children=["c"]),
                                   T("c", "running", parent="p")))
        i.set_state("THINKING")
        for _ in range(3):
            i._apply_state()
        w, h = i._compact_size()
        self.assertEqual(h, rh)
        self.assertGreater(w, rw)

    def test_only_running_counted_and_rest_restored(self):
        i = self.make(); rw, rh = i._rest_size()
        i.apply_snapshot(self.rows(T("a", "running"), T("b", "queued"), T("c", "waiting_children")))
        self.assertEqual(i._running_count(), 1)
        i.apply_snapshot([])
        i._done_until = 0; i._action_until = 0
        self.assertEqual(i._compact_size(), (rw, rh))

    def test_voice_glow_survives_agents(self):
        i = self.make()
        i.apply_snapshot(self.rows(T("a", "running")))
        i.set_state("SPEAKING")
        self.assertEqual(i.state, "speaking")
        self.assertEqual(i._running_count(), 1)

    def test_navigation_stays_inside_island(self):
        i = self.make()
        i.apply_snapshot(self.rows(T("p", "running", agent="general", children=["c"]),
                                   T("c", "running", parent="p", agent="researcher")))
        got = []
        i.open_workspace.connect(lambda: got.append(1))
        i._view = "activity"
        self.assertEqual([r["id"] for r in i._parents()], ["p"])
        i._open_detail("p"); self.assertEqual(i._view, "task")
        self.assertEqual([r["id"] for r in i._children("p")], ["c"])
        i._open_detail("c"); self.assertEqual(i._view, "agent")
        i._go_back(); self.assertEqual(i._view, "task")
        i._go_back(); self.assertEqual(i._view, "activity")
        self.assertEqual(got, [])

    def test_cancel_needs_two_taps(self):
        i = self.make(); sent = []
        i.cancel_task.connect(sent.append)
        i._arm_cancel("x"); self.assertEqual(sent, [])
        i._arm_cancel("x"); self.assertEqual(sent, ["x"])

    def test_action_caption_has_no_typed_text(self):
        i = self.make()
        i.on_action({"phase": "type", "delivered": True, "label": "Search"})
        self.assertNotIn("hunter2", i._action)

if __name__ == "__main__":
    unittest.main()
