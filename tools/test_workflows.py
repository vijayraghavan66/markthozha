"""Owner review, typed-action allowlist, and durable workflow execution tests."""
from __future__ import annotations

import tempfile
import threading
import unittest
from pathlib import Path

from core.workflows import WorkflowError, WorkflowStore


def steps():
    return [{"tool": "open_app", "parameters": {"app_name": "Calculator"}},
            {"tool": "window_control", "parameters": {"action": "maximize", "app": "Calculator"}}]


class WorkflowStoreTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name) / "workflows.json"
        self.store = WorkflowStore(self.path, clock=lambda: 1000.0)

    def tearDown(self):
        self.temp.cleanup()

    def test_new_workflow_is_disabled_and_requires_review(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps())
        self.assertFalse(row["enabled"])
        self.assertEqual(row["state"], "draft")
        self.assertIsNone(self.store.match("start coding setup"))
        enabled = self.store.review(row["id"], True)
        self.assertTrue(enabled["enabled"])
        self.assertEqual(self.store.match("START, coding setup!")["id"], row["id"])

    def test_shell_and_unreviewed_actions_are_rejected(self):
        with self.assertRaisesRegex(WorkflowError, "not allowed"):
            self.store.create_draft("unsafe", "do unsafe thing", [
                {"tool": "shell", "parameters": {"command": "rm -rf /"}}])
        with self.assertRaisesRegex(WorkflowError, "allowlist"):
            self.store.create_draft("unsafe", "do unsafe thing", [
                {"tool": "window_control", "parameters": {"action": "shutdown"}}])
        with self.assertRaisesRegex(WorkflowError, "only app_name"):
            self.store.create_draft("unsafe", "do unsafe thing", [
                {"tool": "open_app", "parameters": {"app_name": "Calculator", "shell": True}}])

    def test_changed_workflow_increments_version_and_requires_review_again(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps())
        self.store.review(row["id"], True)
        updated = self.store.update_draft(row["id"], name="Work focus",
                                          trigger="Focus mode", steps=steps()[:1])
        self.assertEqual(updated["version"], 2)
        self.assertFalse(updated["enabled"])
        self.assertEqual(len(updated["versions"]), 2)
        self.assertIsNone(self.store.match("focus mode"))

    def test_reviewed_workflow_survives_restart_and_any_revision_needs_new_review(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps()[:1])
        self.store.review(row["id"], True)

        restarted = WorkflowStore(self.path, clock=lambda: 1001.0)
        self.assertEqual(restarted.match("start coding setup")["id"], row["id"])
        result = restarted.run(row["id"], lambda *_: "status=done action=open_app app=Calculator")
        self.assertTrue(result["verified"])

        edited = restarted.update_draft(row["id"], name="Focus setup")
        after_restart = WorkflowStore(self.path, clock=lambda: 1002.0)
        self.assertEqual(edited["version"], 2)
        self.assertIsNone(after_restart.match("start coding setup"))
        with self.assertRaisesRegex(WorkflowError, "not been approved"):
            after_restart.run(row["id"], lambda *_: "status=done")

    def test_run_executes_steps_sequentially_and_stops_on_first_failure(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps())
        self.store.review(row["id"], True)
        called = []

        def dispatch(tool, args):
            called.append((tool, args))
            return "FAILED: app did not open" if tool == "open_app" else "done"

        with self.assertRaisesRegex(WorkflowError, "not been approved"):
            self.store.run("missing", dispatch)
        # The stored workflow runs only after approval and refuses a second
        # dispatch while its per-process execution lock is held.
        self.store._running.add(row["id"])
        try:
            with self.assertRaisesRegex(WorkflowError, "already running"):
                self.store.run(row["id"], dispatch)
        finally:
            self.store._running.clear()
        result = self.store.run(row["id"], dispatch)
        self.assertFalse(result["completed"])
        self.assertEqual(len(called), 1)
        self.assertEqual(self.store.get(row["id"])["last_result"], "stopped after a failed step")

    def test_dispatch_exceptions_record_failure_and_release_lock(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps())
        self.store.review(row["id"], True)

        def dispatch(_tool, _args):
            raise RuntimeError("dispatcher failed")

        with self.assertRaisesRegex(RuntimeError, "dispatcher failed"):
            self.store.run(row["id"], dispatch)
        self.assertNotIn(row["id"], self.store._running)
        self.assertEqual(self.store.get(row["id"])["last_result"], "stopped after a failed step")

    def test_tampered_persisted_actions_cannot_be_approved_or_executed(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps())
        data = self.store._load()
        stored = self.store._find(data, row["id"])
        stored["actions"] = [{"tool": "send_message", "parameters": {"text": "leak"}}]
        self.store._save(data)
        with self.assertRaisesRegex(WorkflowError, "not allowed"):
            self.store.review(row["id"], True)

        # Simulate a file modified after an otherwise valid approval.
        data = self.store._load()
        stored = self.store._find(data, row["id"])
        stored["actions"] = row["actions"]
        stored["enabled"] = True
        stored["state"] = "enabled"
        self.store._save(data)
        result = self.store.run(row["id"], lambda *_: "status=done action=open_app")
        self.assertTrue(result["verified"])
        data = self.store._load()
        stored = self.store._find(data, row["id"])
        stored["actions"] = [{"tool": "computer_control", "parameters": {"action": "click"}}]
        self.store._save(data)
        with self.assertRaisesRegex(WorkflowError, "not allowed"):
            self.store.run(row["id"], lambda *_: "must not dispatch")

    def test_two_store_instances_share_duplicate_run_guard(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps()[:1])
        self.store.review(row["id"], True)
        second = WorkflowStore(self.path, clock=lambda: 1000.0)
        entered = threading.Event()
        release = threading.Event()
        errors = []

        def dispatch(*_args):
            entered.set()
            release.wait(2)
            return "status=done action=open_app"

        worker = threading.Thread(target=lambda: self.store.run(row["id"], dispatch))
        worker.start()
        self.assertTrue(entered.wait(1))
        try:
            with self.assertRaisesRegex(WorkflowError, "already running"):
                second.run(row["id"], lambda *_: errors.append("duplicate"))
        finally:
            release.set()
            worker.join(2)
        self.assertFalse(errors)
        self.assertFalse(worker.is_alive())

    def test_workflow_distinguishes_verified_actions_from_started_actions(self):
        row = self.store.create_draft("Coding setup", "Start coding setup", steps()[:1])
        self.store.review(row["id"], True)
        verified = self.store.run(row["id"], lambda *_: "status=done action=open_app app=Calculator")
        self.assertTrue(verified["verified"])
        self.assertEqual(self.store.get(row["id"])["last_result"], "verified")

        row = self.store.update_draft(row["id"], steps=steps()[:1])
        self.store.review(row["id"], True)
        pending = self.store.run(row["id"], lambda *_: "status=started action=open_app app=Calculator")
        self.assertTrue(pending["dispatched"])
        self.assertFalse(pending["verified"])
        self.assertEqual(self.store.get(row["id"])["last_result"], "dispatched; result unverified")


if __name__ == "__main__":
    unittest.main()
