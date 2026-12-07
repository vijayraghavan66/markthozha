"""Persistent scheduling behavior without OS or desktop side effects."""
from __future__ import annotations

import os
import tempfile
import time
import unittest
from pathlib import Path

from core.routines.engine import RoutineEngine


class FakeHost:
    def __init__(self, *, ready=True, idle=60):
        self.is_ready = ready
        self.idle = idle
        self.said = []
        self.tasks = []
        self.logs = []

    def ready(self):
        return self.is_ready

    def idle_seconds(self):
        return self.idle

    def say(self, text):
        self.said.append(text)

    def prompt(self, _text):
        pass

    def builtin(self, _name, _options):
        pass

    def start_task(self, text, agent, minutes, deliver):
        self.tasks.append((text, agent, minutes, deliver))

    def log(self, text):
        self.logs.append(text)


class RoutineSchedulerTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.path = Path(self.temp.name) / "routines.json"
        self.now = time.time()
        self.host = FakeHost()

    def tearDown(self):
        self.temp.cleanup()

    def _engine(self, host=None):
        return RoutineEngine(self.path, host or self.host,
                             clock=lambda: self.now, autostart=False,
                             log=lambda _message: None)

    def _once(self, kind="say", *, offset=60, quiet=False):
        target = self.now + offset
        row = self._engine().add(
            name="Test reminder", kind=kind, text="Take a break",
            trigger={"type": "time", "rule": {"type": "once", "at_ts": target}},
            next_ts=target, quiet=quiet,
        )
        return row, target

    def test_routine_survives_restart_and_fires_due_task_without_live_session(self):
        _row, target = self._once("task")
        restarted = self._engine(FakeHost(ready=False))
        restarted.host.idle_seconds = lambda: 0
        self.now = target + 1

        restarted.tick()

        self.assertEqual(restarted.host.tasks, [("Take a break", "general", 10, "voice")])
        self.assertEqual(restarted.list(), [])

    def test_due_spoken_reminder_waits_for_idle_session_then_fires_once(self):
        _row, target = self._once("say")
        self.host.is_ready = False
        engine = self._engine()
        self.now = target + 1

        engine.tick()
        self.assertEqual(self.host.said, [])
        self.assertEqual(len(engine.list()), 1)

        self.host.is_ready = True
        engine.tick()
        engine.tick()
        self.assertEqual(self.host.said, ["Take a break"])
        self.assertEqual(engine.list(), [])

    def test_routine_file_is_private_and_recurring_schedule_persists_next_fire(self):
        target = self.now + 60
        engine = self._engine()
        row = engine.add(
            name="Daily note", kind="say", text="Check the calendar",
            trigger={"type": "time", "rule": {"type": "weekly", "time": "08:30",
                                                "days": [1, 2, 3, 4, 5, 6, 7]}},
            next_ts=target,
        )
        if os.name != "nt":
            self.assertEqual(os.stat(self.path).st_mode & 0o777, 0o600)

        self.now = target + 1
        engine.tick()
        loaded = self._engine().get(row["id"])
        self.assertGreater(loaded["next_ts"], self.now)
        self.assertEqual(loaded["runs"], 1)
        self.assertEqual(loaded["last_result"], "ran")

    def test_quiet_hours_can_wrap_midnight(self):
        engine = self._engine()
        self.assertEqual(engine.set_quiet_hours("22:00-07:00"), "22:00-07:00")
        local = engine.local_dt(self.now).replace(hour=23, minute=0)
        self.assertTrue(engine.in_quiet(local))
        local = local.replace(hour=8, minute=0)
        self.assertFalse(engine.in_quiet(local))


if __name__ == "__main__":
    unittest.main()
