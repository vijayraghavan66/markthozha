"""Teach mode: Thozha highlights, the USER clicks, progress only on observed change."""
import unittest

from core import desktop_agent as agent
from tools.test_desktop_agent_generalization import FakeApp, PAGES, scripted


class UserDrivenApp(FakeApp):
    """The user (not Thozha) navigates after N observations."""

    def __init__(self, *a, user_clicks_after=3, user_target="Sync & Backup", **kw):
        super().__init__(*a, **kw)
        self.n, self.after, self.user_target = 0, user_clicks_after, user_target

    def observe(self):
        self.n += 1
        if self.after is not None and self.n == self.after and self.user_target in self.pages:
            self.page = self.user_target
        return super().observe()


class TeachMode(unittest.TestCase):
    def test_waits_for_user_and_never_clicks(self):
        fake = UserDrivenApp(PAGES, "Typography", user_clicks_after=4)
        plan = scripted(agent.Step("activate", 3, message="open Sync"))
        r = agent.run("teach me to encrypt archives", intent="teach",
                      target="Encrypt archives", app="Quillbook", ctx=fake.ctx(plan))
        self.assertEqual(fake.activated, [])           # Thozha clicked nothing
        self.assertIn("clicked=false", r)
        steps = [g.get("step") for g in fake.guided if g.get("step")]
        self.assertTrue(steps and steps[0].startswith("Step 1"))
        self.assertIn("done", r.lower())

    def test_timeout_reports_honestly(self):
        fake = UserDrivenApp(PAGES, "Typography", user_clicks_after=None)
        plan = scripted(agent.Step("activate", 3))
        old = agent.TEACH_WAIT_SECONDS
        agent.TEACH_WAIT_SECONDS = 0.0
        try:
            r = agent.run("teach", intent="teach", target="Encrypt archives",
                          app="Quillbook", ctx=fake.ctx(plan))
        finally:
            agent.TEACH_WAIT_SECONDS = old
        self.assertEqual(fake.activated, [])
        self.assertIn("did not change", r)

    def test_intent_then_dispatched_order_for_real_clicks(self):
        fake = FakeApp(PAGES, "Typography")
        agent.run("open sync", intent="click", target="Sync & Backup", app="Q", ctx=fake.ctx())
        kinds = [g.get("kind") or g.get("phase") for g in fake.guided]
        self.assertEqual(kinds[0], "intent")           # proposed, not claimed
        self.assertEqual(fake.activated, ["Sync & Backup"])


if __name__ == "__main__":
    unittest.main()
