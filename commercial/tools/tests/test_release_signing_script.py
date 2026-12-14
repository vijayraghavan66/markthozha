import os
import subprocess
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


class ReleaseSigningPreparationTests(unittest.TestCase):
    def test_preview_build_enables_secure_timestamp_only_for_developer_id(self):
        script = (ROOT / "tools/build_preview.sh").read_text()
        self.assertIn('IDENTITY="${THOZHA_SIGN_IDENTITY:-Thozha 3.0 Local Code Signing}"', script)
        self.assertIn('if [[ "$IDENTITY" == "Developer ID Application:"* ]]; then SIGN_TIMESTAMP=(--timestamp); fi', script)
        self.assertIn('SIGN_TIMESTAMP=(--timestamp=none)', script)

    def test_notarization_refuses_local_identity_before_touching_output(self):
        script = ROOT / "tools/notarize_preview_dmg.sh"
        with tempfile.TemporaryDirectory() as temp:
            app = Path(temp) / "Thozha Preview.app"
            app.mkdir()
            dmg = Path(temp) / "candidate.dmg"
            dmg.write_bytes(b"fixture")
            env = dict(os.environ, THOZHA_SIGN_IDENTITY="Thozha 3.0 Local Code Signing", THOZHA_NOTARY_PROFILE="fixture")
            result = subprocess.run([str(script), str(app), str(dmg)], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn("must name a Developer ID Application identity", result.stderr)
            self.assertFalse((Path(temp) / "candidate-notarized.dmg").exists())

    def test_notarization_requires_explicit_keychain_profile(self):
        script = ROOT / "tools/notarize_preview_dmg.sh"
        env = dict(os.environ, THOZHA_SIGN_IDENTITY="Developer ID Application: Test (TEAMID)")
        result = subprocess.run([str(script), "/missing/Thozha.app", "/missing/test.dmg"], env=env, capture_output=True, text=True)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("THOZHA_NOTARY_PROFILE", result.stderr)

    def test_notarization_pipeline_checks_artifact_identity_before_stapling(self):
        script = (ROOT / "tools/notarize_preview_dmg.sh").read_text()
        self.assertLess(script.index("notarytool submit"), script.index("stapler staple"))
        self.assertIn("audit_preview_bundle.py", script)
        self.assertIn('[ "$AUTHORITY" != "$IDENTITY" ]', script)
        self.assertIn('"$APP_HASH" != "$DMG_APP_HASH"', script)
        self.assertIn('"$APP_POINTER_HASH" != "$DMG_POINTER_HASH"', script)
        self.assertIn('"$APP_BUILD" != "$DMG_BUILD"', script)
        self.assertIn('spctl --assess', script)
        self.assertIn('if [ "$MOUNTED" -eq 1 ]; then hdiutil detach "$MOUNT"; fi', script)
        self.assertIn('rmdir "$MOUNT"', script)


if __name__ == "__main__":
    unittest.main()
