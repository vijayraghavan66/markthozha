"""Ctrl-C must leave Qt through its event loop, not raise inside a callback."""
from __future__ import annotations

import os
import signal
import subprocess
import sys
import unittest
from pathlib import Path


class QtSigintShutdownTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "reproduces a macOS Qt signal failure")
    def test_sigint_quits_qt_cleanly(self):
        root = Path(__file__).resolve().parents[1]
        code = r'''
import os, signal
from PyQt6.QtCore import QTimer
from PyQt6.QtWidgets import QWidget
import ui
class DummyWindow(QWidget):
    def __init__(self, _face_path):
        super().__init__()
    def show_workspace(self):
        pass
ui.MainWindow = DummyWindow
instance = ui.ThozhaUI("unused")
QTimer.singleShot(100, lambda: os.kill(os.getpid(), signal.SIGINT))
instance.root.mainloop()
print("QT_EXITED_CLEANLY")
'''
        result = subprocess.run(
            [sys.executable, "-c", code], cwd=root,
            env={**os.environ, "QT_QPA_PLATFORM": "offscreen", "PYTHONPATH": str(root),
                 "THOZHA_INSTANCE_SOCKET": f"thozha-test-sigint-{os.getpid()}"},
            capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr[-2000:])
        self.assertIn("QT_EXITED_CLEANLY", result.stdout)
        self.assertNotIn("KeyboardInterrupt", result.stderr)


if __name__ == "__main__":
    unittest.main()
