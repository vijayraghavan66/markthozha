"""PyAutoGUI's optional PyScreeze OpenCV probe stays off after PyAV loads."""
from __future__ import annotations

import os
import subprocess
import sys
import unittest
from importlib.util import find_spec
from pathlib import Path


class LazyPyAutoGuiMacTests(unittest.TestCase):
    @unittest.skipUnless(sys.platform == "darwin", "the duplicate classes are macOS-specific")
    def test_pyautogui_uses_pillow_path_when_pyav_is_loaded(self):
        if find_spec("av") is None or find_spec("pyautogui") is None:
            self.skipTest("PyAV and PyAutoGUI are needed for this import regression")
        root = Path(__file__).resolve().parents[1]
        code = r'''
import sys, av
from core.lazyimport import LazyModule
mouse = LazyModule("pyautogui")
assert mouse.FAILSAFE
assert "av" in sys.modules
assert "cv2" not in sys.modules
print("PYSCREEZE_USES_PIL")
'''
        result = subprocess.run([sys.executable, "-c", code], cwd=root,
                                env={**os.environ, "PYTHONPATH": str(root)},
                                capture_output=True, text=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stderr[-2000:])
        self.assertIn("PYSCREEZE_USES_PIL", result.stdout)
        self.assertNotIn("AVFFrameReceiver", result.stderr)
        self.assertNotIn("AVFAudioReceiver", result.stderr)


if __name__ == "__main__":
    unittest.main()
