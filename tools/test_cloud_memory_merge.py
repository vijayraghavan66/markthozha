"""Cloud sync never replaces an owner clear with a stale full snapshot."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

from core.cloud import CloudState, Runtime
from memory import memory_manager


class CloudMemoryMergeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.path_patch = patch.object(memory_manager, "MEMORY_PATH", self.root / "memory.json")
        self.path_patch.start()
        memory_manager.save_memory(memory_manager._empty_memory())
        self.runtime = Runtime.__new__(Runtime)
        self.runtime.state = CloudState(self.root / "cloud-state")

    def tearDown(self):
        self.path_patch.stop()
        self.temp.cleanup()

    def _snapshot(self):
        return memory_manager.load_memory()

    def test_stale_full_snapshot_cannot_restore_facts_after_owner_clear(self):
        memory_manager.update_memory({"notes": {"old_fact": "erase this"}})
        stale = self._snapshot()
        memory_manager.clear_memory()
        token = memory_manager.memory_clear_token()

        self.runtime._merge_memory(stale, acked=0)

        current = memory_manager.load_memory()
        self.assertNotIn("old_fact", current["notes"])
        self.assertEqual(memory_manager.memory_clear_token(current), token)

    def test_post_clear_sequenced_delta_still_syncs_over_a_stale_snapshot(self):
        memory_manager.update_memory({"notes": {"old_fact": "erase this"}})
        stale = self._snapshot()
        memory_manager.clear_memory()
        token = memory_manager.memory_clear_token()
        self.runtime.state.add_memory_delta("set", "notes", "new_fact", "added after clear")

        self.runtime._merge_memory(stale, acked=0)

        current = memory_manager.load_memory()
        self.assertNotIn("old_fact", current["notes"])
        self.assertEqual(current["notes"]["new_fact"]["value"], "added after clear")
        self.assertEqual(memory_manager.memory_clear_token(current), token)

    def test_pre_clear_deltas_are_not_replayed_after_clear(self):
        self.runtime.state.add_memory_delta("set", "notes", "old_fact", "old value")
        stale = self._snapshot()
        memory_manager.clear_memory()

        self.runtime._merge_memory(stale, acked=0)

        current = memory_manager.load_memory()
        self.assertNotIn("old_fact", current["notes"])

    def test_snapshot_with_current_clear_token_can_sync_newer_state(self):
        memory_manager.clear_memory()
        token = memory_manager.memory_clear_token()
        fresh = memory_manager._empty_memory()
        fresh["_thozha_clear_generation"] = token
        fresh["notes"] = {"new_fact": {"value": "intentionally synced", "updated": "2026-12-08"}}

        self.runtime._merge_memory(fresh, acked=0)

        self.assertEqual(memory_manager.load_memory()["notes"]["new_fact"]["value"],
                         "intentionally synced")

    def test_snapshot_cannot_add_arbitrary_root_fields_or_categories(self):
        memory_manager.clear_memory()
        token = memory_manager.memory_clear_token()
        snapshot = memory_manager._empty_memory()
        snapshot["_thozha_clear_generation"] = token
        snapshot["notes"] = {"safe": {"value": "kept", "updated": "2026-12-08"}}
        snapshot["passwords"] = {"credential": "not a supported memory category"}
        snapshot["api_keys"] = {"gemini": "not persisted"}

        self.runtime._merge_memory(snapshot, acked=0)

        current = memory_manager.load_memory()
        self.assertEqual(current["notes"]["safe"]["value"], "kept")
        self.assertNotIn("passwords", current)
        self.assertNotIn("api_keys", current)

    def test_cloud_memory_deltas_carry_the_clear_token(self):
        memory_manager.clear_memory()
        token = memory_manager.memory_clear_token()
        self.runtime.state.add_memory_delta("set", "notes", "new_fact", "value")
        deltas, _top = self.runtime.state.memory_deltas_after(0)
        self.assertEqual(deltas[0]["clear_token"], token)


if __name__ == "__main__":
    unittest.main()
