"""Durable task event feed used to return background work to live sessions."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from core.tasks.engine import TaskEngine


class TaskEventBridgeTests(unittest.TestCase):
    def _engine(self, root: Path) -> TaskEngine:
        agents = root / "agents"
        agents.mkdir(exist_ok=True)
        shipped_agents = Path(__file__).resolve().parents[1] / "agents"
        return TaskEngine(root / "tasks", root / "reports", [agents, shipped_agents],
                          autostart=False)

    def test_feed_pages_real_events_and_returns_persisted_terminal_result(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._engine(Path(tmp))
            task = engine.start("Build a small sample", deliver="silent")
            engine._event(task["id"], "progress", "Coder wrote the application files")
            engine.store.update(task["id"], status="done", result="Build passed.",
                                report="/tmp/report.md")
            engine._event(task["id"], "state", "done")

            cursor = {}
            page1 = engine.events_since(cursor, limit=1)
            self.assertEqual(len(page1["events"]), 1)
            self.assertEqual(page1["events"][0]["kind"], "state")
            cursor = page1["cursor"]

            page2 = engine.events_since(cursor, limit=10)
            self.assertEqual([e["kind"] for e in page2["events"]], ["progress", "state"])
            final = page2["events"][-1]
            self.assertEqual(page2["events"][0]["result"], "")
            self.assertEqual(final["status"], "done")
            self.assertEqual(final["result"], "Build passed.")
            self.assertEqual(final["report"], "/tmp/report.md")

            resumed = self._engine(Path(tmp))
            self.assertEqual(resumed.events_since(page2["cursor"])["events"], [])

    def test_new_session_baseline_skips_old_events_but_keeps_future_updates(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._engine(Path(tmp))
            task = engine.start("Existing task", deliver="silent")
            baseline = engine.event_cursor()
            self.assertEqual(engine.events_since(baseline)["events"], [])

            engine._event(task["id"], "progress", "A new update")
            updates = engine.events_since(baseline)
            self.assertEqual([event["text"] for event in updates["events"]], ["A new update"])

    def test_child_events_include_parent_and_agent_for_hud_routing(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._engine(Path(tmp))
            child = engine.start("Inspect the source", agent="researcher", deliver="silent",
                                 origin="agent", extra={"parent_task_id": "parent-1"})
            update = engine.events_since({})["events"][0]
            self.assertEqual(update["task_id"], child["id"])
            self.assertEqual(update["parent_task_id"], "parent-1")
            self.assertEqual(update["agent"], "researcher")

    def test_history_gap_is_paged_before_retained_events_without_skipping(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._engine(Path(tmp))
            task = engine.start("Long running task", deliver="silent")
            engine.store.mutate(task["id"], lambda item: item.update(
                event_seq=4,
                events=[
                    {"seq": 3, "t": 30, "kind": "progress", "text": "third"},
                    {"seq": 4, "t": 40, "kind": "tool", "text": "fourth"},
                ]))

            page1 = engine.events_since({task["id"]: 1}, limit=1)
            self.assertEqual([e["kind"] for e in page1["events"]], ["history_gap"])
            self.assertEqual(page1["cursor"][task["id"]], 2)

            page2 = engine.events_since(page1["cursor"], limit=1)
            self.assertEqual([e["text"] for e in page2["events"]], ["third"])
            self.assertEqual(page2["cursor"][task["id"]], 3)

            page3 = engine.events_since(page2["cursor"], limit=1)
            self.assertEqual([e["text"] for e in page3["events"]], ["fourth"])
            self.assertEqual(page3["cursor"][task["id"]], 4)

    def test_legacy_unsequenced_events_are_migrated_before_appending(self):
        with tempfile.TemporaryDirectory() as tmp:
            engine = self._engine(Path(tmp))
            task = engine.start("Legacy task", deliver="silent")
            engine.store.mutate(task["id"], lambda item: item.update(
                event_seq=0,
                events=[{"t": 1, "kind": "state", "text": "old queued event"}]))
            engine._event(task["id"], "progress", "new real progress")

            events = engine.events_since({})["events"]
            self.assertEqual([event["text"] for event in events],
                             ["old queued event", "new real progress"])
            self.assertEqual([event["seq"] for event in events], [1, 2])


if __name__ == "__main__":
    unittest.main()
