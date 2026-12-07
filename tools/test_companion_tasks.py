"""Tests for the authenticated-device task adapter (no HTTP or model calls)."""
from __future__ import annotations

import tempfile
import unittest
import json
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
        with self.assertRaises(CompanionTaskError):
            self.adapter.submit(DEVICE_A, "request-key-000007", 42)

    def test_progress_sequences_remain_stable_after_event_pruning(self):
        task = {
            "id": "internal", "status": "running", "title": "Long research",
            "created": 1_800_000_000,
            "events": [
                {"seq": 198, "t": 1_800_000_001, "kind": "progress", "text": "step 198"},
                {"seq": 199, "t": 1_800_000_002, "kind": "tool", "text": "fetch"},
                {"seq": 200, "t": 1_800_000_003, "kind": "progress", "text": "step 200"},
                {"seq": 201, "t": 1_800_000_004, "kind": "state", "text": "running"},
            ],
            "companion_request": {"device_id": DEVICE_A, "idempotency_key": "request-key-000010"},
        }
        projected = self.adapter._public_task(task)
        self.assertEqual([event["seq"] for event in projected["events"]], [198, 200])
        self.assertEqual(projected["latest_event_seq"], 201)

    def test_task_lists_omit_large_results_and_bound_progress_payloads(self):
        for index in range(20):
            key = f"list-bound-{index:010d}"
            task = self.adapter.submit(DEVICE_A, key, f"Task {index}")
            internal = self.adapter._find_task(DEVICE_A, key)
            self.engine.store.update(
                internal["id"], result="R" * 8000, event_seq=200,
                events=[{"seq": i + 1, "t": 1_800_000_000 + i,
                         "kind": "progress", "text": "P" * 500}
                        for i in range(200)],
            )

        rows = self.adapter.list(DEVICE_A, state="all", limit=100)
        self.assertEqual(len(rows), 20)
        self.assertTrue(all(row["result"] == "" for row in rows))
        self.assertTrue(all(len(row["events"]) <= 5 for row in rows))
        self.assertTrue(all(len(event["message"]) <= 300
                            for row in rows for event in row["events"]))
        self.assertLess(len(json.dumps(rows)), 100_000)

    def test_progress_projection_matches_android_task_event_fields(self):
        task = {
            "id": "mark-internal-id",
            "status": "running",
            "title": "Research something",
            "created": 1_800_000_000,
            "events": [{"t": 1_800_000_001, "kind": "progress", "text": "Reading the source page."}],
            "companion_request": {"device_id": DEVICE_A, "idempotency_key": "request-key-000009"},
            "report": "/private/local/report.md",
        }
        projected = self.adapter._public_task(task)
        event = projected["events"][0]
        self.assertEqual(event["event_type"], "progress")
        self.assertIn("created_at", event)
        self.assertEqual(event["payload"]["step"], "Reading the source page.")
        self.assertEqual(event["message"], "Reading the source page.")
        self.assertRegex(projected["id"], r"^[0-9a-f]{32}$")
        self.assertNotIn("mark-internal-id", repr(projected))


if __name__ == "__main__":
    unittest.main()
