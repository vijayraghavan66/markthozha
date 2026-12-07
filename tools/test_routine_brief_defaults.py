"""Opening brief is opt-in by default and follows its saved preference."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path

from core.routines.desktop import seed_defaults
from core.routines.engine import RoutineEngine


class RoutineBriefDefaultsTests(unittest.TestCase):
    def _engine(self, folder):
        return RoutineEngine(Path(folder) / "routines.json", host=None, autostart=False)

    def test_new_install_does_not_enable_an_unsolicited_briefing(self):
        with tempfile.TemporaryDirectory() as folder:
            engine = self._engine(folder)
            seed_defaults(engine, False)
            self.assertFalse(engine.find_builtin("briefing")["enabled"])
            self.assertTrue(engine.seeded)

    def test_persisted_briefing_is_synchronized_to_saved_preference(self):
        with tempfile.TemporaryDirectory() as folder:
            engine = self._engine(folder)
            seed_defaults(engine, True)
            self.assertTrue(engine.find_builtin("briefing")["enabled"])

            restarted = self._engine(folder)
            seed_defaults(restarted, False)
            self.assertFalse(restarted.find_builtin("briefing")["enabled"])

    def test_explicitly_enabled_briefing_remains_enabled(self):
        with tempfile.TemporaryDirectory() as folder:
            engine = self._engine(folder)
            seed_defaults(engine, True)
            restarted = self._engine(folder)
            seed_defaults(restarted, True)
            self.assertTrue(restarted.find_builtin("briefing")["enabled"])


if __name__ == "__main__":
    unittest.main()
