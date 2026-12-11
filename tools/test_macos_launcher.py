"""The macOS launcher keeps one stable, privacy-visible app identity."""
from __future__ import annotations

import plistlib
import subprocess
import sys
import unittest
from pathlib import Path


@unittest.skipUnless(sys.platform == "darwin", "macOS application bundle only")
class MacLauncherTests(unittest.TestCase):
    def test_bundle_has_stable_identity_and_privacy_usage_descriptions(self):
        root = Path(__file__).resolve().parents[1]
        bundle = root / "Thozha 4.0.app"
        info = plistlib.loads((bundle / "Contents" / "Info.plist").read_bytes())
        executable = bundle / "Contents" / "MacOS" / info["CFBundleExecutable"]
        requirement = subprocess.run(
            ["codesign", "-d", "-r-", str(bundle)],
            check=True, capture_output=True, text=True,
        )
        designated = requirement.stdout + requirement.stderr

        self.assertEqual(info["CFBundleIdentifier"], "com.vijay.thozha3")
        self.assertEqual(info["CFBundleName"], "Thozha 4.0")
        self.assertEqual(info["CFBundleShortVersionString"], "4.0")
        self.assertNotIn("ThozhaProjectRoot", info)
        self.assertIn("microphone", info["NSMicrophoneUsageDescription"].lower())
        self.assertIn("screen", info["NSScreenCaptureUsageDescription"].lower())
        self.assertTrue(executable.is_file())
        self.assertEqual(executable.read_bytes()[:4], b"\xcf\xfa\xed\xfe")
        self.assertIn('identifier "com.vijay.thozha3"', designated)
        self.assertNotIn("designated => cdhash", designated)

    def test_normal_launcher_uses_bundle_and_console_mode_is_explicit(self):
        root = Path(__file__).resolve().parents[1]
        text = (root / "run.sh").read_text(encoding="utf-8")
        self.assertIn('app_bundle="$HOME/Applications/Thozha.app"', text)
        self.assertIn('open -a "$app_bundle" --args "$@"', text)
        self.assertIn('"${1:-}" == "--console"', text)
        self.assertIn("./tools/install_thozha_app.sh", text)


if __name__ == "__main__":
    unittest.main()
