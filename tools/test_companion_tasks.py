"""Tests for the authenticated-device task adapter (no HTTP or model calls)."""
from __future__ import annotations

import tempfile
import unittest
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

from core.tasks.companion import CompanionTaskAdapter, CompanionTaskError
from core.tasks.engine import TaskEngine


DEVICE_A = "a" * 32
DEVICE_B = "b" * 32


class CompanionTaskAdapterTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.root = root
        agent_dir = Path(__file__).resolve().parent.parent / "agents"
        self.engine = TaskEngine(
            root / "tasks", root / "reports", [agent_dir], autostart=False,
            context_fn=lambda: {"assistant_name": "Mark", "user_name": "", "language": ""},
            ask_fn=lambda *_args: {"text": "This test should not call a model."},
        )
        self.database = root / "private" / "requests.sqlite3"
        self.adapter = CompanionTaskAdapter(self.engine, self.database)

    def tearDown(self):
        self.tmp.cleanup()

    def test_retries_are_idempotent_and_survive_adapter_recreation(self):
        first = self.adapter.submit(DEVICE_A, "request-key-000001", "Research a public topic", "researcher")
        retry = self.adapter.submit(DEVICE_A, "request-key-000001", "Research a public topic", "researcher")
        self.assertEqual(first["id"], retry["id"])
        self.assertEqual(len(self.engine.store.all()), 1)
        self.assertEqual(first["state"], "queued")
        self.assertNotIn("companion_request", first)
        self.assertNotIn("report", first)
        self.assertNotIn(str(self.root), repr(first))
        with self.assertRaises(CompanionTaskError):
            self.adapter.submit(DEVICE_A, "request-key-000001", "Research a public topic", "general")

        # Recreate the engine over the same task files, simulating a desktop restart.
        agent_dir = Path(__file__).resolve().parent.parent / "agents"
        restarted_engine = TaskEngine(
            self.root / "tasks", self.root / "reports", [agent_dir], autostart=False,
            context_fn=lambda: {"assistant_name": "Mark", "user_name": "", "language": ""},
            ask_fn=lambda *_args: {"text": "This test should not call a model."},
        )
        reopened = CompanionTaskAdapter(restarted_engine, self.database)
        again = reopened.submit(DEVICE_A, "request-key-000001", "Research a public topic", "researcher")
        self.assertEqual(first["id"], again["id"])

    def test_concurrent_retries_create_one_task(self):
        with ThreadPoolExecutor(max_workers=6) as pool:
            rows = list(pool.map(
                lambda _n: self.adapter.submit(
                    DEVICE_A, "request-key-000008", "One concurrent request"),
                range(6),
            ))
        self.assertEqual(len({row["id"] for row in rows}), 1)
        self.assertEqual(len(self.engine.store.all()), 1)

    def test_device_ownership_and_request_hash_are_enforced(self):
        task = self.adapter.submit(DEVICE_A, "request-key-000002", "Prepare a short outline")
        self.assertIsNone(self.adapter.get(DEVICE_B, "request-key-000002"))
        self.assertIsNone(self.adapter.cancel(DEVICE_B, "request-key-000002"))
        self.assertEqual(self.adapter.get(DEVICE_A, "request-key-000002")["id"], task["id"])
        with self.assertRaises(CompanionTaskError):
            self.adapter.submit(DEVICE_A, "request-key-000002", "A different request")
        cancelled = self.adapter.cancel(DEVICE_A, "request-key-000002")
        self.assertEqual(cancelled["state"], "cancelled")

    def test_list_is_scoped_to_device_and_bounded(self):
        first = self.adapter.submit(DEVICE_A, "request-key-000003", "Task for device A")
        second = self.adapter.submit(DEVICE_B, "request-key-000004", "Task for device B")
        listed = self.adapter.list(DEVICE_A, state="all", limit=500)
        self.assertEqual([row["id"] for row in listed], [first["id"]])
        self.assertEqual(len(self.adapter.list(DEVICE_B, state="all")), 1)
        self.assertNotEqual(first["id"], second["id"])

    def test_rejects_invalid_profiles_and_oversized_requests(self):
        with self.assertRaises(CompanionTaskError):
            self.adapter.submit(DEVICE_A, "request-key-000005", "Run an app", "developer")
        with self.assertRaises(CompanionTaskError):
            self.adapter.submit(DEVICE_A, "request-key-000006", "x" * 4097)
        with self.assertRaises(CompanionTaskError):
            self.adapter.submit("not-a-device", "request-key-000007", "Research something")


if __name__ == "__main__":
    unittest.main()
