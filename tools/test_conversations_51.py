"""Thozha 5.1: persistent conversations, isolation, task ownership, global
memory and instruction consistency. All stores use temp fixtures."""
import os
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

os.environ.setdefault("QT_QPA_PLATFORM", "offscreen")

from memory.conversation_history import ConversationHistory
from memory.conversations import ConversationStore


class _Fixture(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        self.hist = ConversationHistory(root / "history.jsonl")
        self.st = ConversationStore(root / "conversations.json", history=self.hist)

    def tearDown(self):
        self.tmp.cleanup()

    def reopen(self):
        root = Path(self.tmp.name)
        return ConversationStore(root / "conversations.json",
                                 history=ConversationHistory(root / "history.jsonl"))


class ConversationStoreTests(_Fixture):
    def test_create_switch_rename_archive_delete_restore(self):
        a = self.st.create()
        b = self.st.create()
        self.assertEqual(self.st.active(), b)
        self.assertTrue(self.st.switch(a))
        self.assertEqual(self.st.active(), a)
        self.assertTrue(self.st.rename(a, "Trip planning"))
        self.assertEqual(self.st.get(a)["title"], "Trip planning")
        self.st.archive(a)
        self.assertNotIn(a, [r["id"] for r in self.st.list()])
        self.assertIn(a, [r["id"] for r in self.st.list(archived=True)])
        self.assertEqual(self.st.active(), b)            # falls back to a live chat
        self.st.archive(a, False)
        self.assertIn(a, [r["id"] for r in self.st.list()])
        self.hist.append(b, "user", "delete me")
        self.assertEqual(self.st.delete(b), 1)
        self.assertIsNone(self.st.get(b))
        self.assertEqual(self.hist.list(conversation_id=b), [])

    def test_persists_across_restart(self):
        a = self.st.create("Groceries")
        self.hist.append(a, "user", "buy milk")
        self.st.touch(a, "user", "buy milk")
        again = self.reopen()
        self.assertEqual(again.active(), a)
        self.assertEqual(again.get(a)["title"], "Groceries")
        self.assertEqual([t["text"] for t in again.turns(a)], ["buy milk"])

    def test_auto_title_from_first_user_line_only(self):
        a = self.st.create()
        self.st.touch(a, "assistant", "Hello there")
        self.assertEqual(self.st.get(a)["title"], "New conversation")
        self.st.touch(a, "user", "Plan a weekend in Ooty")
        self.st.touch(a, "user", "and book a cab")
        self.assertEqual(self.st.get(a)["title"], "Plan a weekend in Ooty")

    def test_context_isolation_between_conversations(self):
        a = self.st.create()
        self.hist.append(a, "user", "secret project alpha")
        b = self.st.create()
        self.hist.append(b, "user", "hello b")
        self.assertEqual([t["text"] for t in self.st.turns(b)], ["hello b"])
        self.assertNotIn("alpha", " ".join(t["text"] for t in self.st.turns(b)))

    def test_migration_adopts_existing_history_without_loss(self):
        self.hist.append("legacy1", "user", "old question one")
        self.hist.append("legacy1", "assistant", "old answer")
        self.hist.append("legacy2", "user", "another old chat")
        st = self.reopen()
        ids = {r["id"]: r for r in st.list()}
        self.assertEqual(set(ids), {"legacy1", "legacy2"})
        self.assertEqual(ids["legacy1"]["title"], "old question one")
        self.assertEqual(len(st.turns("legacy1")), 2)

    def test_search_by_title_and_message(self):
        a = self.st.create("Budget")
        b = self.st.create()
        self.hist.append(b, "user", "the zebra crossing near office")
        self.assertEqual([r["id"] for r in self.st.list(query="budget")], [a])
        self.assertEqual([r["id"] for r in self.st.list(query="zebra crossing")], [b])

    def test_listeners_fire_on_switch_and_new(self):
        seen = []
        self.st.on_change(seen.append)
        a = self.st.create()
        b = self.st.create()
        self.st.switch(a)
        self.st.switch(a)                 # no-op does not fire
        self.assertEqual(seen, [a, b, a])

    def test_concurrent_writers_do_not_corrupt(self):
        a = self.st.create()

        def worker(i):
            for j in range(20):
                self.st.touch(a, "assistant", f"{i}-{j}")
        ts = [threading.Thread(target=worker, args=(i,)) for i in range(4)]
        for t in ts:
            t.start()
        for t in ts:
            t.join()
        self.assertIsNotNone(self.reopen().get(a))


class TaskOwnershipTests(_Fixture):
    def test_result_files_into_originating_conversation_while_other_is_active(self):
        from core.tasks import desktop
        a = self.st.create()
        b = self.st.create()                         # user moved on to B
        task = {"id": "t1", "title": "Research X", "result": "X is great",
                "conversation_id": a, "deliver": "silent"}
        with mock.patch("memory.conversations.store", return_value=self.st), \
                mock.patch("memory.conversation_history.append_turn",
                           side_effect=lambda c, r, t, source="": self.hist.append(c, r, t, source=source)):
            desktop._record_result(task, "done")
        self.assertIn("X is great", self.st.turns(a)[-1]["text"])
        self.assertEqual(self.st.turns(b), [])
        self.assertEqual(self.st.active(), b)        # no forced switch

    def test_child_tasks_do_not_post_into_conversation(self):
        from core.tasks import desktop
        a = self.st.create()
        with mock.patch("memory.conversation_history.append_turn") as ap:
            desktop._record_result({"id": "c", "conversation_id": a,
                                    "parent_task_id": "p", "result": "x"}, "done")
        ap.assert_not_called()

    def test_engine_keeps_conversation_on_task_and_children_inherit(self):
        from core.tasks.engine import TaskEngine
        agent_dir = Path(__file__).resolve().parent.parent / "agents"
        root = Path(self.tmp.name)
        eng = TaskEngine(root / "tasks", root / "reports", [agent_dir], autostart=False,
                         context_fn=lambda: {"assistant_name": "T", "user_name": "", "language": ""})
        t = eng.start("summarise a file", extra={"conversation_id": "convA"})
        self.assertEqual(eng.get(t["id"])["conversation_id"], "convA")
        # switching conversations never touches the task record
        self.st.create()
        self.assertEqual(eng.get(t["id"])["status"], "queued")


class GlobalContextTests(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        root = Path(self.tmp.name)
        from core.workflows import WorkflowStore
        self.wf = WorkflowStore(root / "workflows.json")
        self.mem = {"preferences": {}, "identity": {"city": {"value": "Chennai"}}}
        self.p1 = mock.patch("memory.memory_manager.load_memory", lambda: self.mem)
        self.p2 = mock.patch("memory.global_context.instructions",
                             lambda: self.wf.reviewed_instructions())
        self.p1.start()
        self.p2.start()

    def tearDown(self):
        self.p1.stop()
        self.p2.stop()
        self.tmp.cleanup()

    def _approve(self, text):
        row = self.wf.create_skill_draft(
            "Short answers", "any", "instructional", [],
            {"origin": "conversation", "source": "owner"},
            instructions=text, instruction_kind="behavioral_guideline")
        return self.wf.review(row["id"], True)

    def test_preference_saved_once_reaches_every_agent_prompt(self):
        from memory import global_context as gc
        self.mem["preferences"]["answer_style"] = {"value": "short bullet answers"}
        block = gc.worker_preferences_block(has_web=True)
        self.assertIn("short bullet answers", block)
        self.assertNotIn("Chennai", block)               # identity never shared with workers

    def test_revision_changes_on_approve_and_revoke(self):
        from memory import global_context as gc
        r0 = gc.revision()
        row = self._approve("Always answer in under three sentences.")
        r1 = gc.revision()
        self.assertNotEqual(r0, r1)
        self.wf.delete(row["id"])
        self.assertEqual(gc.revision(), r0)

    def test_worker_prompt_includes_instruction_and_preference_then_drops_revoked(self):
        from core.tasks.engine import TaskEngine
        agent_dir = Path(__file__).resolve().parent.parent / "agents"
        root = Path(self.tmp.name)
        wf = self.wf
        ctx = lambda: {"assistant_name": "T", "user_name": "", "language": "",
                       "reviewed_instructions": wf.reviewed_instructions()}
        eng = TaskEngine(root / "t", root / "r", [agent_dir], autostart=False, context_fn=ctx)
        self.mem["preferences"]["tone"] = {"value": "friendly Tanglish"}
        row = self._approve("Cite file paths in every answer.")
        t = eng.start("look into it", extra={"conversation_id": "B"})
        prof = eng.agents()[t["agent"]]
        prompt = eng._system_prompt(eng.get(t["id"]), prof, True)
        self.assertIn("Cite file paths", prompt)
        self.assertIn("friendly Tanglish", prompt)
        wf.delete(row["id"])
        prompt2 = eng._system_prompt(eng.get(t["id"]), prof, True)
        self.assertNotIn("Cite file paths", prompt2)

    def test_live_snapshot_carries_preferences_across_chats(self):
        import main
        self.mem["preferences"]["coffee"] = {"value": "filter coffee"}
        with mock.patch("core.workflows.WorkflowStore.reviewed_instructions",
                        lambda self_, **k: []):
            snap = main.JarvisLive._reviewed_instruction_snapshot()
        self.assertEqual(snap.get("preference: coffee"), "[preference] filter coffee")

    def test_forget_anywhere(self):
        from memory import memory_manager as mm
        store = {"preferences": {"tea": {"value": "masala"}}}
        with mock.patch.object(mm, "load_memory", lambda: store), \
                mock.patch.object(mm, "save_memory", lambda m: None):
            self.assertTrue(mm.forget_anywhere("tea").startswith("Forgotten"))
            self.assertNotIn("tea", store["preferences"])


class IslandConversationTests(unittest.TestCase):
    def test_island_switcher_paints_and_clicks_emit(self):
        from PyQt6.QtCore import QPointF, Qt
        from PyQt6.QtGui import QMouseEvent, QPainter, QPixmap
        from PyQt6.QtWidgets import QApplication
        app = QApplication.instance() or QApplication([])
        from gui.island import ThozhaIsland
        i = ThozhaIsland(mode="top-centre")
        i._reduce = True
        i.hover.state = i.hover.PINNED
        i._content.value = 1.0
        i.set_conversations([{"id": "a", "title": "Trip planning", "active": True},
                             {"id": "b", "title": "Budget", "active": False}], "Trip planning")
        got, new = [], []
        i.switch_conversation.connect(got.append)
        i.new_conversation.connect(lambda: new.append(1))

        def click(pt):
            ev = QMouseEvent(QMouseEvent.Type.MouseButtonPress, pt, pt,
                             Qt.MouseButton.LeftButton, Qt.MouseButton.LeftButton,
                             Qt.KeyboardModifier.NoModifier)
            i.mousePressEvent(ev)

        click(i._btn_rect("convos").center())
        self.assertEqual(i._view, "convos")
        pm = QPixmap(i.size()); pm.fill()
        p = QPainter(pm); i.render(p); p.end()
        rects = dict(i._convo_rects())
        click(rects["b"].center())
        self.assertEqual(got, ["b"])
        self.assertEqual(i._view, "chat")
        click(i._btn_rect("convos").center())
        click(dict(i._convo_rects())["__new__"].center())
        self.assertEqual(new, [1])



class InstructionConflictAndHistory(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        from core.workflows import WorkflowStore
        self.clock = [1000.0]
        self.wf = WorkflowStore(Path(self.tmp.name) / "workflows.json", clock=lambda: self.clock[0])

    def tearDown(self):
        self.tmp.cleanup()

    def _approve(self, trig, text):
        row = self.wf.create_skill_draft(trig, trig, "instructional", [],
                                         {"origin": "conversation", "source": "owner"},
                                         instructions=text, instruction_kind="behavioral_guideline")
        self.clock[0] += 10
        return self.wf.review(row["id"], True)

    def test_newer_instruction_listed_first_for_conflicts(self):
        self._approve("long", "Give detailed long answers.")
        self._approve("short", "Keep answers very short.")
        rows = self.wf.reviewed_instructions()
        self.assertEqual(rows[0]["instruction"], "Keep answers very short.")
        self.assertIn("version", rows[0])

    def test_edit_creates_version_history_and_reapproval(self):
        row = self._approve("tone", "Be formal.")
        self.wf.update_draft(row["id"], instructions="Be casual.")
        current = self.wf.get(row["id"])
        self.assertEqual(current["version"], 2)
        # An edited instruction is not active until re-reviewed.
        self.assertNotIn("Be casual.", [r["instruction"] for r in self.wf.reviewed_instructions()])
        self.wf.review(row["id"], True)
        self.assertIn("Be casual.", [r["instruction"] for r in self.wf.reviewed_instructions()])
        with mock.patch("core.paths.memory_dir", lambda: Path(self.tmp.name)):
            from memory import global_context as gc
            hist = gc.instruction_history(row["id"])
        self.assertEqual([h["instruction"] for h in hist][-2:], ["Be formal.", "Be casual."])


if __name__ == "__main__":
    unittest.main()
