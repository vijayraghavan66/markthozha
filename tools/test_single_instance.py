"""Per-user Thozha 3.0 single-instance guard; does not launch a window."""
from __future__ import annotations

import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import main


class SingleInstanceTests(unittest.TestCase):
    def test_lock_paths_are_per_user_and_do_not_reuse_mark_identity(self):
        home = Path("/Users/example")
        mac = main._instance_lock_path(home=home, platform="darwin", env={})
        linux = main._instance_lock_path(home=home, platform="linux", env={})
        windows = main._instance_lock_path(
            home=home, platform="win32", env={"LOCALAPPDATA": "C:/Users/example/AppData/Local"})
        self.assertEqual(mac, home / "Library/Application Support/Thozha 3.0/instance.lock")
        self.assertEqual(linux, home / ".local/state/Thozha 3.0/instance.lock")
        self.assertIn("Thozha 3.0", str(windows))
        self.assertNotIn("Mark LVIII", str(mac))

    def test_second_instance_is_refused_and_lock_releases_normally(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "Thozha 3.0" / "instance.lock"
            first = main._acquire_instance_lock(path)
            self.assertIsNotNone(first)
            self.assertIsNone(main._acquire_instance_lock(path))
            first.unlock()
            third = main._acquire_instance_lock(path)
            self.assertIsNotNone(third)
            third.unlock()

    def test_duplicate_launch_exits_before_creating_ui(self):
        with patch.object(main, "_acquire_instance_lock", return_value=None), \
                patch.object(main, "ThozhaUI", side_effect=AssertionError("duplicate UI created")):
            self.assertIsNone(main.main())


if __name__ == "__main__":
    unittest.main()
