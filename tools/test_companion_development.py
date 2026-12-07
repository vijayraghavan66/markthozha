"""Tests for scoped, durable Codex workspace builds from a companion request."""
from __future__ import annotations

import tempfile
import sqlite3
import threading
import time
import unittest
from pathlib import Path

from core.codex_workspace import CodexWorkspaceCancelled, WorkspaceResult
from core.companion.development import CompanionDevelopmentAdapter, CompanionDevelopmentError


DEVICE = "d" * 32


class CompanionDevelopmentTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.projects = root / "JarvisProjects"
        self.started = threading.Event()
        self.build_calls = []
        self.development_granted = True

        def fake_builder(project_dir, instruction, **kwargs):
            self.build_calls.append((project_dir, instruction, kwargs))
            self.started.set()
            project_dir.joinpath("main.py").write_text("print('not run')\n", encoding="utf-8")
            progress = kwargs.get("progress")
            if progress:
                progress("Codex is working in the project workspace…")
            return WorkspaceResult(("main.py",), 0.01)

        self.adapter = CompanionDevelopmentAdapter(
            root / "private" / "jobs.sqlite3", self.projects,
            builder=fake_builder,
            model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: device == DEVICE and self.development_granted,
            timeout_seconds=30,
        )

    def tearDown(self):
        self.adapter.shutdown(wait=1.0)
        self.tmp.cleanup()

    def _wait(self, device, task_id, state="completed", timeout=3.0):
        deadline = time.monotonic() + timeout
        while time.monotonic() < deadline:
            task = self.adapter.get(device, task_id)
            if task and task["state"] == state:
                return task
            time.sleep(0.02)
        self.fail(f"development task did not reach {state}")

    def test_requires_development_scope_and_current_owner_grant(self):
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.submit(DEVICE, "dev-request-key-0001", "Create a toy project",
                                authorized_scopes=("assistant",))
        self.assertFalse(self.projects.exists())
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.submit("e" * 32, "dev-request-key-0002", "Create a toy project",
                                authorized_scopes=("development",))
        self.assertFalse(self.projects.exists())

    def test_uses_only_a_new_reserved_codex_workspace_and_is_idempotent(self):
        task = self.adapter.submit(
            DEVICE, "dev-request-key-0003", "Create a small Python calculator",
            authorized_scopes=("assistant", "development"),
        )
        self.assertRegex(task["task_id"], r"^[0-9a-f]{32}$")
        # A fast worker may finish before submit() returns its first snapshot.
        # Accept any observable nonterminal or successfully completed state;
        # failure still remains an error.
        self.assertIn(task["state"], {"queued", "running", "completed"})
        completed = self._wait(DEVICE, task["task_id"])
        replay = self.adapter.submit(
            DEVICE, "dev-request-key-0003", "Create a small Python calculator",
            authorized_scopes=("development",),
        )
        self.assertEqual(replay["task_id"], completed["task_id"])
        self.assertEqual(len(self.build_calls), 1)
        project = self.projects / completed["project_name"]
        self.assertEqual(completed["files"], ["main.py"])
        self.assertTrue((project / "main.py").is_file())
        self.assertEqual(self.build_calls[0][2]["approved"], True)
        self.assertEqual(self.build_calls[0][2]["approved_root"], self.projects.resolve())
        self.assertFalse((project / "main.pyc").exists())
        self.assertNotIn(str(self.projects), repr(completed))

    def test_existing_project_folder_is_never_overwritten(self):
        name = "user_project"
        existing = self.projects / name
        existing.mkdir(parents=True)
        original = existing / "main.py"
        original.write_text("keep this file", encoding="utf-8")
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.submit(
                DEVICE, "dev-request-key-0004", "Create a project",
                authorized_scopes=("development",), project_name=name,
            )
        self.assertEqual(original.read_text(encoding="utf-8"), "keep this file")
        self.assertEqual(self.build_calls, [])

    def test_request_hash_and_project_name_are_bound_to_idempotency_key(self):
        self.adapter.submit(DEVICE, "dev-request-key-0005", "Create a calculator",
                            authorized_scopes=("development",), project_name="calc")
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.submit(DEVICE, "dev-request-key-0005", "Create a different project",
                                authorized_scopes=("development",), project_name="other")
        self._wait(DEVICE, self.adapter.submit(
            DEVICE, "dev-request-key-0005", "Create a calculator",
            authorized_scopes=("development",), project_name="calc")["task_id"])
        self.assertEqual(len(self.build_calls), 1)

    def test_cancel_terminates_running_codex_build(self):
        allow_cancel = threading.Event()
        finished = threading.Event()

        def blocking_builder(project_dir, instruction, **kwargs):
            self.started.set()
            cancel = kwargs["cancel_event"]
            while not allow_cancel.wait(0.01):
                if cancel.is_set():
                    finished.set()
                    raise CodexWorkspaceCancelled("cancelled")
            return WorkspaceResult(("main.py",), 0.01)

        self.adapter.shutdown(wait=1.0)
        self.adapter = CompanionDevelopmentAdapter(
            Path(self.tmp.name) / "private" / "jobs.sqlite3", self.projects,
            builder=blocking_builder,
            model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: device == DEVICE,
        )
        task = self.adapter.submit(DEVICE, "dev-request-key-0006", "Build slowly",
                                   authorized_scopes=("development",))
        self.assertTrue(self.started.wait(2.0))
        cancelling = self.adapter.cancel(DEVICE, task["task_id"])
        self.assertEqual(cancelling["state"], "cancelling")
        cancelled = self._wait(DEVICE, task["task_id"], state="cancelled")
        self.assertEqual(cancelled["state"], "cancelled")
        self.assertTrue(finished.is_set())

    def test_restart_marks_inflight_job_interrupted_without_retrying(self):
        self.adapter.shutdown(wait=1.0)
        database = Path(self.tmp.name) / "private" / "jobs.sqlite3"
        partial = self.projects / "mobile_partial_project"
        partial.mkdir(parents=True)
        sentinel = partial / "already-created.txt"
        sentinel.write_text("leave this partial workspace untouched", encoding="utf-8")
        now = time.time()
        db = sqlite3.connect(database)
        try:
            db.execute(
                "INSERT INTO development_jobs(task_id, device_id, idempotency_key, request_sha256, "
                "objective, project_name, state, created_at, started_at, updated_at) "
                "VALUES (?, ?, ?, ?, ?, ?, 'running', ?, ?, ?)",
                ("a" * 32, DEVICE, "dev-request-key-0007", "0" * 64,
                 "Build a project", "mobile_partial_project", now, now, now),
            )
            db.commit()
        finally:
            db.close()
        restarted = CompanionDevelopmentAdapter(
            database, self.projects, builder=lambda *_a, **_k: self.fail("interrupted job must not rerun"),
            model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: device == DEVICE,
        )
        self.adapter = restarted
        self.assertEqual(restarted.get(DEVICE, "a" * 32)["state"], "interrupted")
        self.assertEqual(sentinel.read_text(encoding="utf-8"), "leave this partial workspace untouched")
        self.assertEqual(self.build_calls, [])

    def test_device_scoped_idempotency_status_cancel_and_bounded_list(self):
        key = "dev-request-key-0008"
        submitted = self.adapter.submit(
            DEVICE, key, "Build a small static page", authorized_scopes=("development",))
        completed = self._wait(DEVICE, submitted["task_id"])
        status = self.adapter.get_by_idempotency(
            DEVICE, key, authorized_scopes=("assistant", "development"))
        self.assertEqual(status["task_id"], completed["task_id"])
        listed = self.adapter.list_for_device(
            DEVICE, authorized_scopes=("assistant", "development"), state="completed", limit=1)
        self.assertEqual(len(listed), 1)
        self.assertEqual(listed[0]["task_id"], completed["task_id"])
        self.assertIsNone(self.adapter.get_by_idempotency(
            "e" * 32, key, authorized_scopes=("assistant", "development")))

    def test_status_list_and_cancel_remain_available_after_development_grant_revocation(self):
        self.adapter.shutdown(wait=1.0)
        entered = threading.Event()
        def blocking_builder(_project_dir, _instruction, **kwargs):
            entered.set()
            kwargs["cancel_event"].wait(2.0)
            raise CodexWorkspaceCancelled("cancelled")
        self.adapter = CompanionDevelopmentAdapter(
            Path(self.tmp.name) / "private" / "jobs.sqlite3", self.projects,
            builder=blocking_builder,
            model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: device == DEVICE and self.development_granted,
        )
        key = "dev-request-key-0009"
        task = self.adapter.submit(DEVICE, key, "Build a safe project",
                                   authorized_scopes=("development",))
        self.assertTrue(entered.wait(2.0))
        self.adapter.cancel_by_idempotency(
            DEVICE, key, authorized_scopes=("assistant", "development"))
        self._wait(DEVICE, task["task_id"], state="cancelled")
        self.assertEqual(self.adapter.get_by_idempotency(
            DEVICE, key, authorized_scopes=("assistant",))["state"], "cancelled")
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.get_by_idempotency(DEVICE, key, authorized_scopes=("development",))
        self.development_granted = False
        self.assertEqual(self.adapter.get_by_idempotency(
            DEVICE, key, authorized_scopes=("assistant",))["state"], "cancelled")
        self.assertEqual(len(self.adapter.list_for_device(
            DEVICE, authorized_scopes=("assistant",), state="completed")), 1)
        self.assertEqual(self.adapter.cancel_by_idempotency(
            DEVICE, key, authorized_scopes=("assistant",))["state"], "cancelled")
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.submit(DEVICE, "dev-request-key-0010", "New code request",
                                authorized_scopes=("assistant", "development"))
        with self.assertRaises(CompanionDevelopmentError):
            self.adapter.list_for_device(DEVICE, authorized_scopes=("development",))

    def test_queued_job_rechecks_development_grant_before_codex_starts(self):
        self.adapter.shutdown(wait=1.0)
        first_started = threading.Event()
        release_first = threading.Event()
        calls = []

        def serialized_builder(project_dir, _instruction, **kwargs):
            calls.append(project_dir.name)
            first_started.set()
            release_first.wait(2.0)
            if kwargs["cancel_event"].is_set():
                raise CodexWorkspaceCancelled("cancelled")
            return WorkspaceResult(("main.py",), 0.01)

        self.adapter = CompanionDevelopmentAdapter(
            Path(self.tmp.name) / "private" / "jobs.sqlite3", self.projects,
            builder=serialized_builder,
            model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: device == DEVICE and self.development_granted,
        )
        first = self.adapter.submit(DEVICE, "dev-request-key-0011", "First queued build",
                                    authorized_scopes=("development",))
        self.assertTrue(first_started.wait(2.0))
        second = self.adapter.submit(DEVICE, "dev-request-key-0012", "Second queued build",
                                     authorized_scopes=("development",))
        self.development_granted = False
        release_first.set()
        self._wait(DEVICE, first["task_id"], state="completed")
        revoked = self._wait(DEVICE, second["task_id"], state="revoked")
        self.assertEqual(len(calls), 1)
        self.assertEqual(revoked["state"], "revoked")

    def test_device_revocation_cancels_queued_and_running_but_preserves_history(self):
        self.adapter.shutdown(wait=1.0)
        running_started = threading.Event()
        builder_calls = []

        def builder(project_dir, objective, **kwargs):
            builder_calls.append(objective)
            if objective == "running build":
                running_started.set()
                kwargs["cancel_event"].wait(2.0)
                raise CodexWorkspaceCancelled("revoked")
            project_dir.joinpath("main.py").write_text("# generated\n", encoding="utf-8")
            return WorkspaceResult(("main.py",), 0.01)

        self.adapter = CompanionDevelopmentAdapter(
            Path(self.tmp.name) / "private" / "jobs.sqlite3", self.projects,
            builder=builder, model_selector=lambda: "gpt-6-luna",
            is_still_authorized=lambda device: device == DEVICE and self.development_granted,
        )
        completed = self.adapter.submit(DEVICE, "dev-request-key-0013", "completed build",
                                        authorized_scopes=("development",))
        self._wait(DEVICE, completed["task_id"], state="completed")
        running = self.adapter.submit(DEVICE, "dev-request-key-0014", "running build",
                                      authorized_scopes=("development",))
        self.assertTrue(running_started.wait(2.0))
        queued = self.adapter.submit(DEVICE, "dev-request-key-0015", "queued build",
                                     authorized_scopes=("development",))
        self.assertEqual(self.adapter.get(DEVICE, queued["task_id"])["state"], "queued")

        self.development_granted = False
        counts = self.adapter.revoke_device_jobs(DEVICE)
        self.assertEqual(counts, {"queued_cancelled": 1, "running_cancellation_requested": 1})
        self.assertEqual(self.adapter.get(DEVICE, queued["task_id"])["state"], "cancelled")
        self.assertEqual(self._wait(DEVICE, running["task_id"], state="cancelled")["state"], "cancelled")
        self.assertEqual(self.adapter.get(DEVICE, completed["task_id"])["state"], "completed")
        # The still-paired assistant scope can inspect its job history after the
        # development permission is removed.
        self.assertEqual(self.adapter.get_by_idempotency(
            DEVICE, "dev-request-key-0015", authorized_scopes=("assistant",))["state"], "cancelled")
        self.assertEqual(len(builder_calls), 2)


if __name__ == "__main__":
    unittest.main()
