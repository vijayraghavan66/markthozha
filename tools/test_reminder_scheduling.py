"""Scheduler registration serialization tests; OS commands are mocked."""
from __future__ import annotations

import plistlib
import subprocess
import tempfile
import unittest
from datetime import datetime
from pathlib import Path
from unittest.mock import patch

from actions import reminder


class ReminderRegistrationTests(unittest.TestCase):
    def test_macos_plist_round_trips_paths_with_xml_metacharacters(self):
        with tempfile.TemporaryDirectory(prefix="thozha & reminders ") as tmp:
            home = Path(tmp)
            script = home / "scripts & data" / "notify.py"
            script.parent.mkdir()
            script.write_text("pass\n")
            captured = {}

            def run(args, **kwargs):
                plist_path = Path(args[-1])
                captured["plist"] = plistlib.loads(plist_path.read_bytes())
                return subprocess.CompletedProcess(args, 0, "", "")

            with patch.object(Path, "home", return_value=home), \
                 patch("actions.reminder.subprocess.run", side_effect=run):
                result = reminder._schedule_mac(
                    datetime(2030, 4, 5, 6, 7), "JARVISReminder_20300405_060700", script)

            self.assertTrue(result.startswith("com.jarvis.reminder."))
            self.assertEqual(captured["plist"]["ProgramArguments"][1], str(script))
            self.assertEqual(captured["plist"]["StartCalendarInterval"]["Minute"], 7)
            logs = home / "Library" / "Logs" / "JarvisReminders"
            self.assertEqual(logs.stat().st_mode & 0o777, 0o700)
            self.assertEqual((logs / "JARVISReminder_20300405_060700.err.log").stat().st_mode & 0o777,
                             0o600)

    def test_windows_task_xml_escapes_paths(self):
        with tempfile.TemporaryDirectory(prefix="thozha & reminders ") as tmp:
            folder = Path(tmp)
            script = folder / "notify & <today>.py"
            script.write_text("pass\n")
            captured = {}

            def run(args, **kwargs):
                xml_path = Path(args[args.index("/XML") + 1])
                captured["xml"] = xml_path.read_text(encoding="utf-16")
                return subprocess.CompletedProcess(args, 0, "", "")

            with patch("actions.reminder._scripts_dir", return_value=folder), \
                 patch("actions.reminder.sys.executable", str(folder / "python.exe")), \
                 patch("actions.reminder.subprocess.run", side_effect=run):
                result = reminder._schedule_windows(
                    datetime(2030, 4, 5, 6, 7), "JARVISReminder_20300405_060700", script, "message")

            self.assertEqual(result, "JARVISReminder_20300405_060700")
            self.assertIn("&amp;", captured["xml"])
            self.assertIn("&lt;today&gt;", captured["xml"])

    def test_at_command_shell_quotes_paths_with_spaces(self):
        with tempfile.TemporaryDirectory(prefix="thozha reminders ") as tmp:
            script = Path(tmp) / "notify me.py"
            script.write_text("pass\n")
            captured = {}

            def run(args, **kwargs):
                captured["input"] = kwargs["input"]
                return subprocess.CompletedProcess(args, 0, "job 1", "")

            with patch("actions.reminder.shutil.which", side_effect=lambda name: "/usr/bin/at" if name == "at" else None), \
                 patch("actions.reminder.sys.executable", "/opt/python with spaces/python"), \
                 patch("actions.reminder.subprocess.run", side_effect=run):
                result = reminder._schedule_linux(
                    datetime(2030, 4, 5, 6, 7), "JARVISReminder_20300405_060700", script)

            self.assertEqual(result, "JARVISReminder_20300405_060700")
            self.assertEqual(captured["input"], "'/opt/python with spaces/python' '" + str(script) + "'\n")


if __name__ == "__main__":
    unittest.main()
