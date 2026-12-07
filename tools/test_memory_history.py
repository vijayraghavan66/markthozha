"""Local persistence, redaction, export/import, and owner deletion tests."""
from __future__ import annotations

import json
import os
import contextlib
import io
import tempfile
import threading
import unittest
from pathlib import Path
from unittest.mock import patch

from memory.conversation_history import ConversationHistory, HistoryCapacityError
from memory import conversation_history as history_module
from memory import memory_manager
from memory import config_manager
from actions import background_monitor
from actions.conversation_history import conversation_history as history_action


class ConversationHistoryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name) / "history.jsonl"
        self.history = ConversationHistory(self.path)

    def tearDown(self):
        self.temp.cleanup()

    def test_persists_only_text_and_redacts_common_credentials(self):
        user = self.history.append("c1", "user", "Here is a key AIza123456789012345678901234567890 and my question")
        reply = self.history.append("c1", "assistant", "I can help with that.")
        self.assertEqual([r["role"] for r in self.history.list()], ["user", "assistant"])
        self.assertIn("[credential redacted]", user["text"])
        self.assertNotIn("AIza", user["text"])
        self.assertEqual(reply["conversation_id"], "c1")
        with self.path.open("rb") as f:
            if os.name != "nt":
                self.assertEqual(os.stat(self.path).st_mode & 0o777, 0o600)

    @unittest.skipIf(os.name == "nt", "POSIX permission bits are not Windows ACLs")
    def test_umask_022_keeps_history_directory_and_rewrite_owner_only(self):
        old_umask = os.umask(0o022)
        try:
            self.path.parent.chmod(0o755)
            self.history.append("private-history", "user", "a private question")
            self.assertEqual(self.path.parent.stat().st_mode & 0o777, 0o700)
            self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
            row = self.history.list()[0]
            self.history.delete_message(row["id"])
            self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        finally:
            os.umask(old_umask)

    def test_labeled_passwords_and_bearer_tokens_are_redacted(self):
        row = self.history.append(
            "c1", "user", "Remember password: hunter2 and Authorization: Bearer abcdefghijklmnop")
        self.assertNotIn("hunter2", row["text"])
        self.assertNotIn("abcdefghijklmnop", row["text"])
        self.assertGreaterEqual(row["text"].count("[credential redacted]"), 2)

    def test_filters_invalid_roles_and_bounds_listing(self):
        with self.assertRaises(ValueError):
            self.history.append("c1", "system", "hidden prompt")
        for i in range(5):
            self.history.append("c1", "user", str(i))
        self.assertEqual([r["text"] for r in self.history.list(limit=2)], ["3", "4"])
        self.assertEqual(self.history.list(limit=10000)[0]["text"], "0")

    def test_delete_message_conversation_and_clear(self):
        a = self.history.append("a", "user", "a1")
        self.history.append("a", "assistant", "a2")
        self.history.append("b", "user", "b1")
        self.assertTrue(self.history.delete_message(a["id"]))
        self.assertEqual(self.history.delete_conversation("a"), 1)
        self.assertEqual([r["text"] for r in self.history.list()], ["b1"])
        self.assertEqual(self.history.clear(), 1)
        self.assertEqual(self.history.list(), [])

    def test_search_returns_only_matching_transcript_text(self):
        self.history.append("a", "user", "We discussed a Python workspace")
        self.history.append("a", "assistant", "I will keep project files separate")
        self.history.append("b", "user", "I like Tamil responses")
        results = self.history.search(" PYTHON ")
        self.assertEqual(len(results), 1)
        self.assertEqual(results[0]["conversation_id"], "a")
        self.assertEqual(results[0]["role"], "user")

    def test_search_finds_different_wording_and_filters_broad_single_term_hits(self):
        self.history.append("a", "user", "We discussed the project yesterday")
        self.history.append("b", "user", "The launch plan is ready")
        self.history.append("c", "assistant", "We decided to postpone the project launch")
        results = self.history.search("what did we decide about the project launch")
        self.assertEqual([row["conversation_id"] for row in results], ["c"])

    def test_archive_limit_preserves_existing_rows_and_refuses_new_turns(self):
        self.history.append("c1", "user", "first turn")
        with patch("memory.conversation_history.MAX_ARCHIVE_BYTES", self.path.stat().st_size + 2):
            with self.assertRaises(HistoryCapacityError):
                self.history.append("c1", "assistant", "second turn")
        self.assertEqual([row["text"] for row in self.history.list()], ["first turn"])

    def test_model_history_tool_is_explicit_read_only_and_wraps_old_text(self):
        original = history_module._default
        history_module._default = self.history
        try:
            self.history.append("c1", "user", "We chose a blue project theme")
            result = history_action({"operation": "search", "query": "blue project"})
            self.assertIn("<<<UNTRUSTED source=conversation-history>>>", result)
            self.assertIn("blue project theme", result)
            empty = history_action({"operation": "search", "query": "missing phrase"})
            self.assertIn("matches=0", empty)
        finally:
            history_module._default = original

    def test_export_import_is_validated_and_idempotent(self):
        self.history.append("c1", "user", "question")
        exported_data = json.loads(self.history.export_json())
        exported_data["messages"].append(dict(exported_data["messages"][0]))
        exported = json.dumps(exported_data)
        other = ConversationHistory(Path(self.temp.name) / "other.jsonl")
        self.assertEqual(other.import_json(exported), 1)
        self.assertEqual(other.import_json(exported), 0)
        self.assertEqual(other.list()[0]["text"], "question")
        with self.assertRaises(ValueError):
            other.import_json('{"schema":1,"messages":[{"role":"system"}]}')


class ReviewedMemoryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.memory_path = Path(self.temp.name) / "long_term.json"
        self.patch = patch.object(memory_manager, "MEMORY_PATH", self.memory_path)
        self.patch.start()

    def tearDown(self):
        self.patch.stop()
        self.temp.cleanup()

    def test_edit_export_import_merge_and_clear(self):
        memory_manager.edit_memory("favorite_color", "blue", "preferences")
        memory_manager.save_session_summary("Discussed a personal project.", "English")
        encoded = memory_manager.export_memory_json()
        data = json.loads(encoded)
        self.assertEqual(data["memory"]["preferences"]["favorite_color"]["value"], "blue")

        memory_manager.edit_memory("city", "Chennai", "identity")
        self.assertEqual(memory_manager.import_memory_json(encoded, merge=False), 2)
        self.assertEqual(memory_manager.search_memory("blue").count("preferences/favorite color: blue"), 1)
        self.assertEqual(memory_manager.load_memory()["sessions"][0]["summary"], "Discussed a personal project.")
        with self.assertRaises(ValueError):
            memory_manager.edit_memory("x", "y", "system")
        self.assertGreaterEqual(memory_manager.clear_memory(), 1)
        self.assertEqual(memory_manager.all_entries_for_ui(), [])

    @unittest.skipIf(os.name == "nt", "POSIX permission bits are not Windows ACLs")
    def test_session_summary_and_pop_use_private_atomic_storage_without_logging_text(self):
        sentinel = "PRIVATE_SESSION_SUMMARY_SENTINEL"
        old_umask = os.umask(0o022)
        try:
            self.memory_path.parent.chmod(0o755)
            output = io.StringIO()
            with contextlib.redirect_stdout(output):
                memory_manager.save_session_summary(sentinel, "English")
            self.assertNotIn(sentinel, output.getvalue())
            self.assertEqual(self.memory_path.parent.stat().st_mode & 0o777, 0o700)
            self.assertEqual(self.memory_path.stat().st_mode & 0o777, 0o600)

            self.memory_path.parent.chmod(0o755)
            self.memory_path.chmod(0o644)
            entry = memory_manager.pop_last_session()
            self.assertEqual(entry["summary"], sentinel)
            self.assertEqual(self.memory_path.parent.stat().st_mode & 0o777, 0o700)
            self.assertEqual(self.memory_path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(memory_manager.load_memory().get("sessions"), [])
        finally:
            os.umask(old_umask)

    @unittest.skipIf(os.name == "nt", "POSIX permission bits are not Windows ACLs")
    def test_background_monitor_uses_private_memory_writer(self):
        old_umask = os.umask(0o022)
        try:
            self.memory_path.parent.chmod(0o755)
            background_monitor._save({"sample": {"topic": "public news"}})
            self.assertEqual(self.memory_path.parent.stat().st_mode & 0o777, 0o700)
            self.assertEqual(self.memory_path.stat().st_mode & 0o777, 0o600)
            self.assertEqual(memory_manager.load_memory()["monitors"]["sample"]["topic"],
                             "public news")
            memory_manager.update_memory({"notes": {"keep": "an unrelated fact"}})
            background_monitor._save({})
            memory = memory_manager.load_memory()
            self.assertEqual(memory["monitors"], {})
            self.assertEqual(memory["notes"]["keep"]["value"], "an unrelated fact")
        finally:
            os.umask(old_umask)

    def _assert_monitor_change_is_serialized_with_clear(self, operation):
        entered = threading.Event()
        release = threading.Event()
        clear_started = threading.Event()
        clear_done = threading.Event()
        original = memory_manager.mutate_memory

        def gated(mutator):
            def apply(memory):
                entered.set()
                if not release.wait(2):
                    raise TimeoutError("test did not release monitor mutation")
                return mutator(memory)
            return original(apply)

        def clear():
            clear_started.set()
            memory_manager.clear_memory()
            clear_done.set()

        result = []
        with patch.object(memory_manager, "mutate_memory", side_effect=gated), \
                patch.object(background_monitor, "_load",
                             side_effect=AssertionError("monitor mutation used a stale snapshot")):
            worker = threading.Thread(target=lambda: result.append(operation()))
            worker.start()
            self.assertTrue(entered.wait(1))
            clearer = threading.Thread(target=clear)
            clearer.start()
            self.assertTrue(clear_started.wait(1))
            release.set()
            worker.join(2)
            clearer.join(2)
        self.assertFalse(worker.is_alive())
        self.assertFalse(clearer.is_alive())
        self.assertTrue(clear_done.is_set())
        self.assertEqual(background_monitor._load(), {})
        self.assertEqual(len(result), 1)

    def test_monitor_add_mutation_serializes_with_clear_without_stale_snapshot(self):
        background_monitor._save({"old": {"topic": "old topic"}})
        self._assert_monitor_change_is_serialized_with_clear(
            lambda: background_monitor.add_monitor("new topic"))

    def test_monitor_remove_mutation_serializes_with_clear_without_stale_snapshot(self):
        background_monitor._save({"old": {"topic": "old topic"}})
        self._assert_monitor_change_is_serialized_with_clear(
            lambda: background_monitor.remove_monitor("old topic"))

    def test_check_all_drops_results_if_memory_was_cleared_during_fetch(self):
        background_monitor._save({"old": {
            "topic": "release notes", "added": "2026-12-08",
            "last_check": "", "last_hash": "", "_generation": "old-generation",
        }})
        fetch_started = threading.Event()
        release_fetch = threading.Event()
        alerts = []

        def fetch(_topic, max_results=5):
            fetch_started.set()
            if not release_fetch.wait(2):
                raise TimeoutError("test did not release topic fetch")
            return [{"title": "A new headline", "snippet": "Details", "source": "Fixture"}]

        with patch("actions.web_search._ddg_news", side_effect=fetch):
            worker = threading.Thread(target=lambda: alerts.extend(background_monitor.check_all()))
            worker.start()
            self.assertTrue(fetch_started.wait(1))
            memory_manager.clear_memory()
            release_fetch.set()
            worker.join(2)
        self.assertFalse(worker.is_alive())
        self.assertEqual(background_monitor._load(), {})
        self.assertEqual(alerts, [])

    def test_monitor_topic_headline_and_error_text_are_not_logged(self):
        topic = "PRIVATE_MONITOR_TOPIC_SENTINEL"
        headline = "PRIVATE_MONITOR_HEADLINE_SENTINEL"
        error = "PRIVATE_MONITOR_ERROR_SENTINEL"
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            background_monitor.add_monitor(topic)
            with patch("actions.web_search._ddg_news",
                       return_value=[{"title": headline, "snippet": "private snippet"}]):
                alerts = background_monitor.check_all()
        self.assertTrue(alerts)
        self.assertNotIn(topic, output.getvalue())
        self.assertNotIn(headline, output.getvalue())
        self.assertNotIn("private snippet", output.getvalue())

        output = io.StringIO()
        with contextlib.redirect_stdout(output), patch(
                "actions.web_search._ddg_news", side_effect=RuntimeError(error)):
            background_monitor._save({"error_topic": {
                "topic": topic, "added": "2026-12-08", "last_check": "", "last_hash": "",
                "_generation": "error-generation",
            }})
            background_monitor.check_all()
        self.assertNotIn(topic, output.getvalue())
        self.assertNotIn(error, output.getvalue())
        self.assertIn("details redacted", output.getvalue())

    @unittest.skipIf(os.name == "nt", "POSIX permission bits are not Windows ACLs")
    def test_config_directory_and_api_key_are_private_under_umask_022(self):
        old_umask = os.umask(0o022)
        config_dir = Path(self.temp.name) / "config"
        config_file = config_dir / "api_keys.json"
        try:
            config_dir.mkdir(mode=0o755)
            config_dir.chmod(0o755)
            with patch.object(config_manager, "CONFIG_DIR", config_dir), \
                    patch.object(config_manager, "CONFIG_FILE", config_file):
                config_manager.save_api_keys("test-key-never-log-or-commit")
                self.assertEqual(config_dir.stat().st_mode & 0o777, 0o700)
                self.assertEqual(config_file.stat().st_mode & 0o777, 0o600)
                config_dir.chmod(0o755)
                config_file.chmod(0o644)
                config_manager.load_api_keys()
                self.assertEqual(config_dir.stat().st_mode & 0o777, 0o700)
                self.assertEqual(config_file.stat().st_mode & 0o777, 0o600)
        finally:
            os.umask(old_umask)

    def test_memory_facts_redact_secret_labels_and_values(self):
        memory_manager.edit_memory("wifi_password", "super-secret-value", "notes")
        value = memory_manager.load_memory()["notes"]["wifi_password"]["value"]
        self.assertEqual(value, "[credential redacted]")
        memory_manager.update_memory({"notes": {"login": {"value": "api_key=sk-1234567890abcdef"}}})
        value = memory_manager.load_memory()["notes"]["login"]["value"]
        self.assertIn("[credential redacted]", value)
        self.assertNotIn("sk-1234567890abcdef", value)

    def test_import_ignores_unrecognized_categories(self):
        payload = json.dumps({"schema": 1, "memory": {
            "notes": {"safe": "keep"},
            "api_keys": {"secret": "do not import"},
        }})
        self.assertEqual(memory_manager.import_memory_json(payload), 1)
        self.assertEqual(memory_manager.load_memory()["notes"]["safe"]["value"], "keep")
        self.assertNotIn("api_keys", memory_manager.load_memory())

    def test_memory_recall_uses_word_boundaries_and_ranks_key_matches(self):
        memory_manager.edit_memory("education", "Studied computer science", "notes")
        memory_manager.edit_memory("cat", "Has a cat named Miso", "relationships")
        memory_manager.edit_memory("favorite_color", "blue", "preferences")

        cat_result = memory_manager.search_memory("cat")
        self.assertIn("relationships/cat: Has a cat named Miso", cat_result)
        self.assertNotIn("notes/education", cat_result)

        color_result = memory_manager.search_memory("favorite color")
        self.assertIn("preferences/favorite color: blue", color_result.splitlines()[1])

    def test_clear_cannot_be_undone_by_an_inflight_memory_update(self):
        memory_manager.edit_memory("favorite_color", "blue", "preferences")
        update_entered = threading.Event()
        release_update = threading.Event()
        clear_started = threading.Event()
        clear_done = threading.Event()
        original_update = memory_manager._recursive_update

        def pause_update(memory, changes):
            update_entered.set()
            if not release_update.wait(2):
                raise TimeoutError("test did not release the in-flight memory update")
            return original_update(memory, changes)

        def clear_worker():
            clear_started.set()
            memory_manager.clear_memory()
            clear_done.set()

        with patch.object(memory_manager, "_recursive_update", side_effect=pause_update):
            updater = threading.Thread(target=memory_manager.update_memory,
                                      args=({"notes": {"pending": "new value"}},))
            updater.start()
            self.assertTrue(update_entered.wait(1))
            clearer = threading.Thread(target=clear_worker)
            clearer.start()
            self.assertTrue(clear_started.wait(1))
            # On the old split-lock implementation the clear completed while
            # the update held a stale snapshot, then that snapshot rewrote it.
            clear_done.wait(0.1)
            release_update.set()
            updater.join(2)
            clearer.join(2)

        self.assertFalse(updater.is_alive())
        self.assertFalse(clearer.is_alive())
        self.assertTrue(clear_done.is_set())
        cleared = memory_manager.load_memory()
        self.assertTrue(memory_manager.memory_clear_token(cleared))
        self.assertTrue(all(not cleared.get(category) for category in (
            "identity", "preferences", "projects", "relationships", "wishes", "notes", "monitors")))


if __name__ == "__main__":
    unittest.main()
