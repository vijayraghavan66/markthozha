"""The macOS launcher keeps one stable, privacy-visible app identity."""
from __future__ import annotations

import plistlib
import sys
import unittest
from pathlib import Path


@unittest.skipUnless(sys.platform == "darwin", "macOS application bundle only")
class MacLauncherTests(unittest.TestCase):
    def test_bundle_has_stable_identity_and_privacy_usage_descriptions(self):
        root = Path(__file__).resolve().parents[1]
        bundle = root / "Thozha 3.0.app"
        info = plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())
        executable = bundle / "Contents" / "MacOS" / info["CFBundleExecutable"]

        self.assertEqual(info["CFBundleIdentifier"], "com.vijay.thozha3")
        self.assertNotIn("ThozhaProjectRoot", info)
        self.assertIn("microphone", info["NSMicrophoneUsageDescription"].lower())
        self.assertIn("screen", info["NSScreenCaptureUsageDescription"].lower())
        self.assertTrue(executable.is_file())
        self.assertEqual(executable.read_bytes()[:4], b"\xcf\xfa\xed\xfe")

    def test_normal_launcher_uses_bundle_and_console_mode_is_explicit(self):
        root = Path(__file__).resolve().parents[1]
        text = (root / "run.sh").read_text(encoding="utf-8")
        self.assertIn('open -a "$app_bundle" --args "$@"', text)
        self.assertIn('"${1:-}" == "--console"', text)
        self.assertIn("./tools/build_macos_app.sh", text)


if __name__ == "__main__":
    unittest.main()
