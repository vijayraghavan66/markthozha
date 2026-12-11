"""Generalization tests for the Accessibility-first desktop agent.

Every fixture is an invented application with invented labels: nothing here
appears in the production code, so a pass cannot come from a hardcoded handler.
"""
import unittest
from types import SimpleNamespace

from core import desktop_agent as agent, ui_observation as uio
from core.screenview import Element, View


def el(eid, role, name, x, y, w=120, h=24, depth=6, **kw):
    return Element(eid, role, name, kw.pop("value", ""), x, y, w, h, depth=depth, **kw)


def view(elements, title="Main", pid=7, app="Quillbook"):
    return View(source="ax", degraded=False, pid=pid, app=app, title=title, elements=elements)


class FakeApp:
    """A tiny state machine: pressing a navigation row swaps the detail pane."""

    def __init__(self, pages, start, offset=(0, 0)):
        self.pages, self.page, self.dx, self.dy = pages, start, *offset
        self.activated, self.guided, self.typed = [], [], []

    def observe(self):
        els = [Element(e.eid, e.role, e.name, e.value, e.left + self.dx, e.top + self.dy,
                       e.width, e.height, enabled=e.enabled, depth=e.depth,
                       protected=e.protected, checked=e.checked, identifier=e.identifier)
               for e in self.pages[self.page]]
        return view(els, title=self.page)

    def activate(self, element):
        self.activated.append(element.label)
        if element.label in self.pages:
            self.page = element.label
        return SimpleNamespace(ok=True)

    def type_text(self, text, element):
        self.typed.append(text)
        return SimpleNamespace(ok=True)

    def ctx(self, plan=None):
        return agent.Context(observe=self.observe, activate=self.activate, type_text=self.type_text,
                             guide=self.guided.append, plan=plan, pause=lambda _s: None)


SIDEBAR = [el(0, "window", "Prefs", 0, 0, 900, 700, depth=0),
           el(1, "tree", "Sidebar", 0, 40, 200, 600, depth=2),
           el(2, "button", "Typography", 10, 60, depth=3),
           el(3, "button", "Sync & Backup", 10, 90, depth=3),
           el(4, "button", "Danger Zone", 10, 120, depth=3)]
PAGES = {
    "Typography": SIDEBAR + [el(10, "text", "Line spacing", 260, 100, 90, 16),
                             el(11, "button", "1.5×", 600, 98, 80, 22),
                             el(12, "slider", "Ink contrast", 600, 140, 160, 16, value="40")],
    "Sync & Backup": SIDEBAR + [el(20, "text", "Back up every", 260, 100, 100, 16),
                                el(21, "button", "Hour", 600, 98, 80, 22),
                                el(22, "checkbox", "Encrypt archives", 260, 140, checked=False)],
    "Danger Zone": SIDEBAR + [el(30, "button", "Delete Library", 260, 100)],
}


def scripted(*steps):
    queue = list(steps)
    calls = []

    def plan(goal, state, history):
        calls.append(state)
        return queue.pop(0) if queue else agent.Step("fail", message="no more")
    plan.calls = calls
    return plan


class LocalResolution(unittest.TestCase):
    def test_static_label_redirects_to_its_row_control(self):
        obs = uio.build(FakeApp(PAGES, "Typography").observe())
        hit, _ = uio.resolve(obs, "where do I change the line spacing")
        self.assertIsNotNone(hit)
        self.assertEqual(obs.nodes[hit.eid].element.label, "1.5×")

    def test_paraphrase_and_plural_variants(self):
        obs = uio.build(FakeApp(PAGES, "Sync & Backup").observe())
        for q in ("encrypt archive", "the Encrypt Archives option", "encryption of archives"):
            hit, cands = uio.resolve(obs, q)
            if q == "encryption of archives":
                # no lexical stem match for "encryption"; must not invent one
                self.assertTrue(hit is None or obs.nodes[hit.eid].element.label == "Encrypt archives")
            else:
                self.assertEqual(obs.nodes[hit.eid].element.label, "Encrypt archives", q)

    def test_planner_payload_redacts_values_and_secure_fields(self):
        els = SIDEBAR + [el(40, "edit", "Notes", 260, 100, value="my private diary"),
                         el(41, "edit", "Password", 260, 140, protected=True)]
        payload = uio.planner_payload(uio.build(view(els)))
        blob = repr(payload)
        self.assertNotIn("private diary", blob)
        self.assertNotIn("Password", blob)


class AgentLoop(unittest.TestCase):
    def test_point_on_current_page_never_activates_target(self):
        app = FakeApp(PAGES, "Sync & Backup")
        result = agent.run("show me backup frequency", intent="point",
                           target="back up every", app="Quillbook", ctx=app.ctx())
        self.assertIn("status=done", result)
        self.assertIn("clicked=false", result)
        self.assertEqual(app.activated, [])
        self.assertEqual(app.guided[-1]["phase"], "point")
        self.assertTrue(app.guided[-1]["observed"])
        self.assertNotIn("delivered", app.guided[-1])

    def test_nested_navigation_via_planner_then_point(self):
        app = FakeApp(PAGES, "Typography")
        plan = scripted(agent.Step("activate", 3))
        result = agent.run("where can I make backups encrypted", intent="find",
                           target="encrypt archives", app="Quillbook", ctx=app.ctx(plan))
        self.assertIn("status=done", result, result)
        self.assertEqual(app.activated, ["Sync & Backup"])   # navigation only
        self.assertIn("settings_changed=false", result)

    def test_changed_window_position_still_binds(self):
        app = FakeApp(PAGES, "Typography", offset=(333, 120))
        result = agent.run("x", intent="highlight", target="ink contrast", app="Q", ctx=app.ctx())
        self.assertIn("status=done", result)
        self.assertEqual(app.guided[-1]["phase"], "highlight")
        self.assertEqual(app.guided[-1]["rect"][0], 600 + 333)

    def test_guidance_refuses_to_change_value_controls(self):
        app = FakeApp(PAGES, "Sync & Backup")
        plan = scripted(agent.Step("activate", 22), agent.Step("activate", 22))
        result = agent.run("find hourly", intent="find", target="nonexistent zzz", app="Q",
                           ctx=app.ctx(plan))
        self.assertIn("status=failed", result)
        self.assertEqual(app.activated, [])

    def test_consequential_navigation_is_refused(self):
        app = FakeApp(PAGES, "Danger Zone")
        result = agent.run("delete my library", intent="click", target="Delete Library",
                           app="Q", ctx=app.ctx())
        self.assertIn("status=ask", result)
        self.assertEqual(app.activated, [])

    def test_ambiguous_target_asks(self):
        els = SIDEBAR + [el(50, "button", "Export PDF", 300, 100),
                         el(51, "button", "Export PNG", 300, 140)]
        app = FakeApp({"Main": els}, "Main")
        result = agent.run("export", intent="point", target="export", app="Q", ctx=app.ctx())
        self.assertIn("status=ask", result)

    def test_missing_accessibility_reports_visual_fallback(self):
        ctx = agent.Context(observe=lambda: View(source="none", degraded=True, reason="no AX"),
                            activate=None, type_text=None, guide=lambda e: None)
        result = agent.run("x", intent="point", target="y", app="Canvasy", ctx=ctx)
        self.assertIn("status=failed", result)
        self.assertIn("visual_fallback", result)

    def test_planner_requesting_visual_is_reported_not_faked(self):
        app = FakeApp(PAGES, "Typography")
        result = agent.run("which colour is the logo", intent="explain", target="logo colour",
                           app="Q", ctx=app.ctx(scripted(agent.Step("need_visual", message="colour"))))
        self.assertIn("visual_fallback", result)

    def test_planner_hallucinated_id_refused(self):
        app = FakeApp(PAGES, "Typography")
        result = agent.run("x", intent="find", target="qqq", app="Q",
                           ctx=app.ctx(scripted(agent.Step("activate", 999), agent.Step("activate", 998))))
        self.assertIn("status=failed", result)
        self.assertEqual(app.activated, [])

    def test_cancellation_propagates(self):
        app = FakeApp(PAGES, "Typography")
        ctx = app.ctx()
        def stop():
            raise agent.Cancelled("user")
        ctx.check = stop
        with self.assertRaises(agent.Cancelled):
            agent.run("x", intent="point", target="ink", app="Q", ctx=ctx)

    def test_explain_window_without_target_is_local(self):
        app = FakeApp(PAGES, "Typography")
        result = agent.run("what is this window", intent="explain", target="", app="Q", ctx=app.ctx())
        self.assertIn("status=done", result)
        self.assertIn("Typography", result)

    def test_type_requires_edit_and_type_intent(self):
        els = SIDEBAR + [el(60, "edit", "Title", 300, 100, focused=True)]
        app = FakeApp({"Main": els}, "Main")
        result = agent.run("type hello in title", intent="type", target="title", app="Q",
                           ctx=app.ctx(), text="hello")
        self.assertEqual(app.typed, ["hello"])
        self.assertIn("characters=5", result)



class ObjectiveVerification(unittest.TestCase):
    """Intermediate successful steps are not proof the objective was achieved."""

    def test_done_without_evidence_is_unverified_even_after_steps(self):
        app = FakeApp(PAGES, "Typography")
        plan = scripted(agent.Step("activate", 3), agent.Step("done", None, message="all set"))
        result = agent.run("open sync settings and finish", intent="do", target="",
                           app="Quillbook", ctx=app.ctx(plan))
        self.assertIn("status=unverified", result, result)
        self.assertNotIn("status=done", result)

    def test_done_with_fresh_visible_evidence_is_verified(self):
        app = FakeApp(PAGES, "Typography")
        plan = scripted(agent.Step("activate", 3),
                        agent.Step("done", 21, message="backup frequency shows Hour"))
        result = agent.run("open sync settings", intent="do", target="",
                           app="Quillbook", ctx=app.ctx(plan))
        self.assertIn("status=done", result, result)
        self.assertIn("verified=true", result)
        self.assertIn("Hour", result)

    def test_done_citing_element_not_in_snapshot_is_unverified(self):
        app = FakeApp(PAGES, "Typography")
        plan = scripted(agent.Step("done", 999, message="done"))
        result = agent.run("x", intent="do", target="", app="Q", ctx=app.ctx(plan))
        self.assertIn("status=unverified", result, result)


if __name__ == "__main__":
    unittest.main()
