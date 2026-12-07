"""Exercise durable background-task recovery without provider calls."""
from __future__ import annotations

import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from core.tasks.engine import TaskEngine
from core.tasks.store import TaskStore


class _NoopTools:
    has_web = False

    def declarations(self):
        return []

    def execute(self, name, args):
        raise AssertionError("the recovery fixture should not call tools")


class TaskRecoveryTests(unittest.TestCase):
    def test_concurrent_followup_survives_atomic_note_drain(self):
        with tempfile.TemporaryDirectory() as tmp:
            store = TaskStore(Path(tmp) / "tasks")
            store.create({"id": "followup-race", "notes_in": ["first update"]})
            entered_write = threading.Event()
            release_write = threading.Event()
            drained = []
            original_write = __import__("core.tasks.store", fromlist=["write_json"]).write_json
            paused = {"value": False}

            def pause_first_task_write(path, data):
                if path.name == "followup-race.json" and not paused["value"]:
                    paused["value"] = True
                    entered_write.set()
                    if not release_write.wait(2):
                        raise TimeoutError("test did not release the note drain")
                return original_write(path, data)

            def drain():
                drained.extend(store.take_notes("followup-race"))

            def append_concurrent_note():
                store.mutate("followup-race", lambda task: task["notes_in"].append("late update"))

            with patch("core.tasks.store.write_json", side_effect=pause_first_task_write):
                reader = threading.Thread(target=drain)
                reader.start()
                self.assertTrue(entered_write.wait(1))
                writer = threading.Thread(target=append_concurrent_note)
                writer.start()
                release_write.set()
                reader.join(2)
                writer.join(2)

            self.assertFalse(reader.is_alive())
            self.assertFalse(writer.is_alive())
            self.assertEqual(drained, ["first update"])
            self.assertEqual(store.take_notes("followup-race"), ["late update"])

    def test_cancel_during_inflight_model_call_cannot_become_done(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            task_id = ""
            cancel_results = []
            holder = {}

            def ask(_system, _turns, _decls):
                cancel_results.append(holder["engine"].cancel(task_id))
                # Simulate a provider returning prose after the user canceled
                # while the request was in flight.
                return {"text": "The task completed successfully.", "calls": []}

            engine = TaskEngine(root / "tasks", root / "reports", [],
                                tools_factory=lambda *_: _NoopTools(),
                                ask_fn=ask, autostart=False)
            holder["engine"] = engine
            task = engine.start("Cancel while the provider is responding", deliver="silent")
            task_id = task["id"]
            engine._flags[task_id] = {"cancel": False, "finish": False, "halt": False}

            engine._run(task_id)

            final = engine.get(task_id)
            self.assertEqual(cancel_results, [True])
            self.assertEqual(final["status"], "cancelled")
            self.assertFalse(final.get("result"))

    def test_cancel_and_complete_terminal_transition_is_serialized(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            engine = TaskEngine(root / "tasks", root / "reports", [], autostart=False)
            task = engine.start("Resolve a terminal race", deliver="silent")
            task_id = task["id"]
            engine._flags[task_id] = {"cancel": True, "finish": False, "halt": False}
            engine.store.update(task_id, status="running")

            engine._complete(task_id, "late success")

            self.assertEqual(engine.get(task_id)["status"], "cancelled")
            self.assertFalse(engine.cancel(task_id))

    def test_pruning_preserves_children_and_dependencies_of_active_tasks(self):
        with tempfile.TemporaryDirectory() as tmp, patch("core.tasks.store._KEEP_FINISHED", 1):
            root = Path(tmp) / "tasks"
            store = TaskStore(root)
            store.create({"id": "parent", "status": "waiting_children", "created": 1,
                          "children": ["old-child"]})
            child = {"id": "old-child", "status": "done", "created": 2,
                     "parent_task_id": "parent", "result": "Research result"}
            store.create(child)
            store.workdir("old-child").mkdir(parents=True)
            artifact = store.workdir("old-child") / "files" / "candidate.txt"
            artifact.parent.mkdir()
            artifact.write_text("preserved artifact", encoding="utf-8")
            store.save_turns("old-child", [{"role": "model", "text": "checkpoint"}])

            store.create({"id": "dependent", "status": "waiting_dependency", "created": 3,
                          "depends_on": ["old-dependency"]})
            store.create({"id": "old-dependency", "status": "done", "created": 4,
                          "result": "dependency result"})
            store.create({"id": "unrelated", "status": "done", "created": 5})
            store.create({"id": "newest", "status": "done", "created": 6})

            self.assertIsNotNone(store.get("old-child"))
            self.assertEqual(store.get("old-child")["result"], "Research result")
            self.assertEqual(store.load_turns("old-child")[0]["text"], "checkpoint")
            self.assertEqual(artifact.read_text(encoding="utf-8"), "preserved artifact")
            self.assertIsNotNone(store.get("old-dependency"))
            self.assertIsNone(store.get("unrelated"))

            reopened = TaskStore(root)
            self.assertEqual(reopened.get("old-child")["result"], "Research result")
            self.assertTrue((reopened.workdir("old-child") / "files" /
                             "candidate.txt").is_file())

    def test_interrupted_task_resumes_from_checkpoint_and_completes(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            tasks = root / "tasks"
            reports = root / "reports"
            agents = root / "agents"
            agents.mkdir()
            context = lambda: {"assistant_name": "Mark", "user_name": "", "language": ""}

            first = TaskEngine(tasks, reports, [agents], autostart=False,
                               context_fn=context, tools_factory=lambda *_: _NoopTools(),
                               ask_fn=lambda *_: {"text": "A test report was completed."})
            task = first.start("Resume this durable job", deliver="silent")
            checkpoint = [{"role": "user", "text": "saved checkpoint from before restart"}]
            first.store.save_turns(task["id"], checkpoint)
            first.store.update(task["id"], status="running", started=task["created"])

            resumed = TaskEngine(tasks, reports, [agents], autostart=False,
                                 context_fn=context, tools_factory=lambda *_: _NoopTools(),
                                 ask_fn=lambda _system, turns, _tools: {
                                     "text": "A test report was completed."})
            recovered = resumed.get(task["id"])
            self.assertEqual(recovered["status"], "queued")
            self.assertEqual(recovered["attempts"], 1)
            self.assertEqual(resumed.store.load_turns(task["id"]), checkpoint)

            resumed._flags[task["id"]] = {"cancel": False, "finish": False, "halt": False}
            resumed._run(task["id"])

            completed = resumed.get(task["id"])
            self.assertEqual(completed["status"], "done")
            self.assertEqual(completed["result"], "A test report was completed.")
            self.assertTrue(Path(completed["report"]).is_file())
            self.assertEqual(resumed.store.load_turns(task["id"])[0], checkpoint[0])


if __name__ == "__main__":
    unittest.main()
