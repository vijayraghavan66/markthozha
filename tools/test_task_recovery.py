"""Exercise durable background-task recovery without provider calls."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from core.tasks.engine import TaskEngine


class _NoopTools:
    has_web = False

    def declarations(self):
        return []

    def execute(self, name, args):
        raise AssertionError("the recovery fixture should not call tools")


class TaskRecoveryTests(unittest.TestCase):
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
