"""dev_agent/Codex jobs are mirrored into the task store so the island sees real work."""
import sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from core.tasks.engine import TaskEngine
from core.tasks.snapshot import island_snapshot


class ExternalTaskTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.events = []
        self.eng = TaskEngine(root / "tasks", root / "reports", [Path(__file__).resolve().parents[1] / "agents"],
                              notify=lambda e, t, x: self.events.append((e, t and t.get("id"))))

    def tearDown(self):
        self.eng.shutdown()
        self.tmp.cleanup()

    def test_lifecycle_visible_and_owned(self):
        t = self.eng.track_external("build x", title="Build x", conversation_id="c1")
        rows = island_snapshot(self.eng)
        self.assertEqual(rows[0]["status"], "running")
        self.assertEqual(rows[0]["conversation_id"], "c1")
        self.eng.external_event(t["id"], "writing files")
        self.assertIn("writing files", island_snapshot(self.eng)[0]["stage"])
        self.eng.external_finish(t["id"], "done", result="[verified] ok")
        got = self.eng.get(t["id"])
        self.assertEqual(got["status"], "done")
        self.assertIn(("done", t["id"]), self.events)
        # Terminal: later events and finishes are ignored.
        self.eng.external_finish(t["id"], "failed", error="late")
        self.assertEqual(self.eng.get(t["id"])["status"], "done")

    def test_scheduler_never_runs_external(self):
        t = self.eng.track_external("x")
        self.eng._dispatch()
        self.assertNotIn(t["id"], self.eng._workers)

    def test_restart_fails_orphaned_external(self):
        t = self.eng.track_external("x")
        self.eng._recover()
        got = self.eng.get(t["id"])
        self.assertEqual(got["status"], "failed")
        self.assertIn("restart", got["error"])

    def test_external_api_cannot_touch_engine_tasks(self):
        t = self.eng.start("research something", agent="researcher")
        self.eng.external_finish(t["id"], "done", result="forged")
        self.assertNotEqual(self.eng.get(t["id"])["status"], "done")


if __name__ == "__main__":
    unittest.main()
