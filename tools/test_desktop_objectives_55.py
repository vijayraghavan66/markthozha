"""5.5 objective-loop tests: menus, multi-step objectives, uncertainty, follow-ups.

All applications, controls and menu titles are invented; none appear in
production code, so a pass cannot come from a hardcoded handler.
"""
import unittest
from types import SimpleNamespace

from core import app_menus, desktop_agent as agent
from core.screenview import Element, View


def el(eid, role, name, x, y, w=120, h=24, depth=6, **kw):
    return Element(eid, role, name, kw.pop("value", ""), x, y, w, h, depth=depth, **kw)


class MenuApp:
    """A fake note app whose menu commands mutate visible window state."""

    def __init__(self, effective=True):
        self.docs = 1
        self.sidebar = False
        self.effective = effective
        self.text = ""
        self.pressed = []

    def observe(self):
        els = [el(0, "window", "Notes", 0, 0, 900, 700, depth=0),
               el(1, "edit", "Body", 200, 80, 600, 500, value=self.text)]
        for i in range(self.docs):
            els.append(el(10 + i, "tab", f"Untitled {i + 1}", 200 + 90 * i, 40, 80, 20))
        if self.sidebar:
            els.append(el(5, "list", "Folders", 0, 40, 180, 600, depth=2))
        return View(source="ax", degraded=False, pid=9, app="Scribbly",
                    title=f"Untitled {self.docs}", elements=els)

    def menus(self):
        return [app_menus.MenuCommand(("File", "New Note"), True, "⌘N"),
                app_menus.MenuCommand(("File", "Delete Note…"), True),
                app_menus.MenuCommand(("View", "Show Folders"), True, checked=self.sidebar),
                app_menus.MenuCommand(("Edit", "Paste"), False, "⌘V")]

    def press_menu(self, path):
        self.pressed.append(path)
        if not self.effective:
            return True, "dispatched"
        if path == ("File", "New Note"):
            self.docs += 1
        elif path == ("View", "Show Folders"):
            self.sidebar = not self.sidebar
        return True, "dispatched"

    def type_text(self, text, element):
        self.text += text
        return SimpleNamespace(ok=True)

    def ctx(self, plan):
        return agent.Context(observe=self.observe, activate=lambda e: SimpleNamespace(ok=True),
                             type_text=self.type_text, guide=lambda _e: None, plan=plan,
                             pause=lambda _s: None, menus=self.menus, press_menu=self.press_menu)


def scripted(*steps):
    queue, seen = list(steps), []

    def plan(goal, state, history):
        seen.append((state, list(history)))
        return queue.pop(0) if queue else agent.Step("fail", message="out of steps")
    plan.seen = seen
    return plan


class MenuPayload(unittest.TestCase):
    def test_payload_hides_disabled_and_consequential_and_document_names(self):
        cmds = [app_menus.MenuCommand(("File", "Close “salary.xlsx”"), True),
                app_menus.MenuCommand(("File", "Delete Note…"), True),
                app_menus.MenuCommand(("Edit", "Paste"), False)]
        out = app_menus.payload(cmds)
        self.assertEqual([o["path"] for o in out], ["File > Close “…”"])

    def test_move_to_trash_is_consequential(self):
        self.assertTrue(app_menus.is_consequential(
            app_menus.MenuCommand(("File", "Move to Trash"), True)))
        self.assertFalse(app_menus.is_consequential(
            app_menus.MenuCommand(("View", "as List"), True)))

    def test_planner_receives_menu_commands_for_act_intents_only(self):
        app = MenuApp()
        plan = scripted(agent.Step("fail", message="x"))
        agent.run("make a new note", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertIn("menu_commands", plan.seen[0][0]["window"])
        app2 = MenuApp()
        plan2 = scripted(agent.Step("fail", message="x"))
        agent.run("where is x", intent="find", target="zzz", app="Scribbly", ctx=app2.ctx(plan2))
        self.assertNotIn("menu_commands", plan2.seen[0][0]["window"])


class MultiStepObjective(unittest.TestCase):
    def test_does_not_stop_after_first_successful_step(self):
        app = MenuApp()
        plan = scripted(agent.Step("menu", menu_id=0),        # New Note
                        agent.Step("type", 1, text="hello"),   # type into body
                        agent.Step("menu", menu_id=2),         # Show Folders
                        agent.Step("done", 5, message="folders list visible"))
        result = agent.run("new note, write hello, show folders", intent="do", target="",
                           app="Scribbly", ctx=app.ctx(plan))
        self.assertIn("status=done", result, result)
        self.assertEqual(app.docs, 2)
        self.assertTrue(app.sidebar)
        self.assertEqual(app.text, "hello")
        self.assertIn("trace=", result)
        self.assertIn("verified", result)
        # Typed text never reaches planner history.
        self.assertFalse(any("hello" in h for _s, hist in plan.seen for h in hist))

    def test_consequential_menu_is_refused_and_not_pressed(self):
        app = MenuApp()
        plan = scripted(agent.Step("menu", menu_id=1), agent.Step("fail", message="stop"))
        agent.run("clean up", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertEqual(app.pressed, [])

    def test_disabled_menu_is_not_pressed(self):
        app = MenuApp()
        plan = scripted(agent.Step("menu", menu_id=3), agent.Step("fail", message="stop"))
        agent.run("paste", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertEqual(app.pressed, [])

    def test_uncertain_menu_is_never_repeated(self):
        app = MenuApp(effective=False)
        plan = scripted(*[agent.Step("menu", menu_id=0) for _ in range(5)])
        result = agent.run("new note", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertEqual(app.pressed.count(("File", "New Note")), 1, app.pressed)
        self.assertNotIn("status=done", result)

    def test_menu_not_allowed_for_guide_intent(self):
        app = MenuApp()
        plan = scripted(agent.Step("menu", menu_id=0), agent.Step("fail", message="stop"))
        agent.run("show me new note", intent="point", target="qqq", app="Scribbly",
                  ctx=app.ctx(plan))
        self.assertEqual(app.pressed, [])

    def test_exact_menu_target_runs_locally_and_verifies(self):
        app = MenuApp()
        result = agent.run("click show folders", intent="click", target="Show Folders",
                           app="Scribbly", ctx=app.ctx(None))
        self.assertIn("status=done", result, result)
        self.assertTrue(app.sidebar)

    def test_done_without_evidence_after_steps_is_unverified(self):
        app = MenuApp()
        plan = scripted(agent.Step("menu", menu_id=0), agent.Step("done", None, message="ok"))
        result = agent.run("new note", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertIn("status=unverified", result, result)


class Recovery(unittest.TestCase):
    def test_repeated_failing_type_is_not_retried(self):
        app = MenuApp()
        app.type_text = lambda text, element: SimpleNamespace(ok=False, error="refused")
        plan = scripted(*[agent.Step("type", 1, text="x") for _ in range(8)])
        result = agent.run("write", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertIn("status=failed", result)
        self.assertEqual(sum(1 for r in app_trace(result) if r.startswith("1:type")), 1)

    def test_identical_verified_step_is_not_looped(self):
        app = MenuApp()
        plan = scripted(*[agent.Step("menu", menu_id=0) for _ in range(9)])
        agent.run("make another note", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertEqual(app.pressed.count(("File", "New Note")), 1, app.pressed)

    def test_typed_field_value_never_appears_in_trace(self):
        app = MenuApp()
        app.text = "secret-draft"
        plan = scripted(agent.Step("type", 1, text="more"), agent.Step("fail", message="x"))
        result = agent.run("write", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertNotIn("secret-draft", result)
        self.assertNotIn("more", result.split("trace=", 1)[1].split("observations")[0])

    def test_done_without_any_action_reports_already_satisfied(self):
        app = MenuApp()
        plan = scripted(agent.Step("done", 1, message="body is present"))
        result = agent.run("open the body", intent="do", target="", app="Scribbly",
                           ctx=app.ctx(plan))
        self.assertIn("already_satisfied=true", result, result)


def app_trace(result):
    part = result.split("trace=", 1)[1]
    return part.strip('"').split('"')[0].split(" | ")


class FollowupScope(unittest.TestCase):
    def test_followup_context_is_per_conversation(self):
        from actions import desktop_agent as tool
        calls = []
        tool._LAST.clear()
        orig_conv, orig_impl = tool._conversation_id, tool._desktop_agent
        try:
            tool._desktop_agent = lambda goal, *a: calls.append(goal) or "status=done action=x"
            tool._conversation_id = lambda: "A"
            tool.desktop_agent({"goal": "open the Ledger window in Plumtree", "intent": "open",
                                "app": "Plumtree"})
            tool._conversation_id = lambda: "B"
            tool.desktop_agent({"goal": "do that again", "intent": "open"})
            self.assertNotIn("Previous objective", calls[-1])
            tool._conversation_id = lambda: "A"
            tool.desktop_agent({"goal": "do that again", "intent": "open"})
            self.assertIn("Ledger", calls[-1])
        finally:
            tool._conversation_id, tool._desktop_agent = orig_conv, orig_impl
            tool._LAST.clear()


class Background(unittest.TestCase):
    def test_do_objective_returns_started_and_reports_later(self):
        import threading
        from actions import desktop_agent as tool
        said, gate = [], threading.Event()
        orig = tool._desktop_agent
        try:
            tool._desktop_agent = lambda *a: (gate.wait(2), "status=done action=desktop_agent")[1]
            player = SimpleNamespace(request_say=said.append)
            r = tool.desktop_agent({"goal": "long objective", "intent": "do"}, player)
            self.assertTrue(r.startswith("status=started"), r)
            busy = tool.desktop_agent({"goal": "another", "intent": "do"}, player)
            self.assertTrue(busy.startswith("status=ask"), busy)
            gate.set()
            for _ in range(100):
                if said:
                    break
                threading.Event().wait(0.02)
            self.assertIn("status=done", said[0])
        finally:
            tool._desktop_agent = orig
            tool._LAST.clear()


if __name__ == "__main__":
    unittest.main()
