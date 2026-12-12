"""5.5.1 bounded multi-step plans: one planner call, local execution with fresh
revalidation, replanning on deviation, native postcondition checks, profiling.
Apps, controls and menus are invented (see test_desktop_objectives_55)."""
import unittest

from core import app_menus, desktop_agent as agent
from tools.test_desktop_objectives_55 import MenuApp, scripted


def S(action, eid=None, menu_id=None, text="", then=(), evidence="", message=""):
    s = agent.Step(action, eid, text=text, message=message, menu_id=menu_id)
    s.then, s.evidence = list(then), evidence
    return s


class BoundedPlans(unittest.TestCase):
    def test_whole_plan_from_one_planner_call_and_native_postcondition(self):
        app = MenuApp()
        plan = scripted(S("menu", menu_id=0,
                          then=[S("type", 1, text="hello"), S("menu", menu_id=2)],
                          evidence="Show Folders"))
        ctx = app.ctx(plan)
        prof = agent.instrument(ctx)
        r = agent.run("new note, write hello, show folders", intent="do", target="",
                      app="Scribbly", ctx=ctx)
        self.assertIn("status=done", r, r)
        self.assertIn("postcondition observed", r)
        self.assertEqual((app.docs, app.text, app.sidebar), (2, "hello", True))
        self.assertEqual(prof.calls["plan"], 1)
        self.assertEqual(prof.planned_steps, 2)
        self.assertEqual(prof.summary()["actions"], 3)

    def test_unverified_step_drops_rest_of_plan_and_replans(self):
        app = MenuApp(effective=False)          # menus dispatch but change nothing
        plan = scripted(S("menu", menu_id=0, then=[S("menu", menu_id=2)]),
                        S("fail", message="stop"))
        r = agent.run("x", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertNotIn("status=done", r)
        self.assertEqual(app.pressed, [("File", "New Note")])   # queued step NOT executed
        self.assertTrue(any("PLAN interrupted" in h for h in plan.seen[1][1]))

    def test_queued_step_rebinds_semantically_and_stops_when_target_gone(self):
        app = MenuApp()
        orig = app.menus
        state = {"n": 0}

        def menus():                              # second scan: Show Folders vanished
            state["n"] += 1
            cmds = orig()
            return cmds if state["n"] <= 1 else [c for c in cmds if c.title != "Show Folders"]
        app.menus = menus
        plan = scripted(S("menu", menu_id=0, then=[S("menu", menu_id=2)]),
                        S("fail", message="stop"))
        agent.run("x", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertFalse(app.sidebar)
        self.assertIn(("File", "New Note"), app.pressed)
        self.assertNotIn(("View", "Show Folders"), app.pressed)

    def test_consequential_queued_step_is_still_refused(self):
        app = MenuApp()
        plan = scripted(S("menu", menu_id=0, then=[S("menu", menu_id=1)]),   # Delete Note…
                        S("fail", message="stop"))
        r = agent.run("x", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertNotIn(("File", "Delete Note…"), app.pressed)
        self.assertNotIn("status=done", r)

    def test_evidence_already_true_is_not_proof(self):
        app = MenuApp()
        app.sidebar = True                        # postcondition already holds
        plan = scripted(S("menu", menu_id=0, evidence="Show Folders"),
                        S("fail", message="cannot prove"))
        r = agent.run("x", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertNotIn("postcondition observed", r)
        self.assertEqual(len(plan.seen), 2)       # it asked again instead of claiming done

    def test_unselected_control_label_is_not_proof(self):
        from core.screenview import Element, View
        from core import ui_observation as uio
        mk = lambda sel: uio.build(View(source="ax", degraded=False, pid=1, app="A", title="w",
                                        elements=[Element(0, "window", "w", "", 0, 0, 500, 500, depth=0),
                                                  Element(1, "radio", "Month", "", 10, 10, 60, 20,
                                                          depth=3, selected=sel)]))
        before = agent._evidence_states(mk(False), [], "View > Month")
        self.assertEqual(agent._evidence_seen(mk(False), [], "Month", before), "")
        self.assertIn("selected", agent._evidence_seen(mk(True), [], "Month", before))

    def test_effort_is_raised_for_recovery_and_followups(self):
        self.assertEqual(agent.planner_effort("new doc", []), agent.PLANNER_EFFORT)
        self.assertEqual(agent.planner_effort("x\n(Follow-up. Previous objective: y", []), "")
        self.assertEqual(agent.planner_effort("x", ["PLAN interrupted: ..."]), "")

    def test_planner_repeating_completed_step_is_unverified_not_failed(self):
        app = MenuApp()
        plan = scripted(*[S("menu", menu_id=0) for _ in range(5)])
        r = agent.run("again", intent="do", target="", app="Scribbly", ctx=app.ctx(plan))
        self.assertTrue(r.startswith("status=unverified"), r)
        self.assertEqual(app.docs, 2)             # performed exactly once

    def test_parse_plan_bounds_steps(self):
        data = {"action": "menu", "id": None, "menu_id": 0, "text": "", "message": "",
                "evidence": "x", "then": [{"action": "menu", "id": None, "menu_id": 1,
                                           "text": ""}] * 20}
        s = agent.parse_plan(data)
        self.assertEqual(len(s.then), agent.MAX_PLAN_STEPS - 1)

    def test_profile_contains_no_labels(self):
        app = MenuApp()
        ctx = app.ctx(scripted(S("menu", menu_id=0, evidence="Untitled 2")))
        prof = agent.instrument(ctx)
        agent.run("x", intent="do", target="", app="Scribbly", ctx=ctx)
        self.assertNotIn("Untitled", str(prof.summary()))
        self.assertNotIn("New Note", str(prof.summary()))


if __name__ == "__main__":
    unittest.main()
