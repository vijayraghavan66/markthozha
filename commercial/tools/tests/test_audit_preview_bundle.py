import importlib.util
import unittest
from pathlib import Path

path = Path(__file__).resolve().parents[1] / 'audit_preview_bundle.py'
spec = importlib.util.spec_from_file_location('audit_preview_bundle', path)
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

class MetadataTests(unittest.TestCase):
    def test_absolute_development_home_paths_are_detected_in_binaries(self):
        from tempfile import TemporaryDirectory
        with TemporaryDirectory() as tmp:
            path = Path(tmp) / 'binary'
            path.write_bytes(b'prefix\0/Users/developer/Projects/Thozha-3.0/source.swift\0suffix')
            self.assertTrue(audit.has_embedded_development_home_path(path))
            path.write_bytes(b'prefix\0/System/Library/Frameworks/AppKit.framework\0suffix')
            self.assertFalse(audit.has_embedded_development_home_path(path))

    def test_valid_preview_and_missing_entitlement(self):
        plist = {'CFBundleIdentifier': audit.EXPECTED_ID, 'CFBundleExecutable': 'Thozha Preview', 'CFBundleVersion': 'test-dirty', 'ThozhaEdition': 'preview', 'CFBundleIconFile': 'Thozha', 'LSMultipleInstancesProhibited': True}
        ent = {k: True for k in audit.REQUIRED_ENTITLEMENTS}
        self.assertEqual(audit.validate_metadata(plist, ent), [])
        ent.pop('com.apple.security.device.audio-input')
        self.assertTrue(any('audio-input' in x for x in audit.validate_metadata(plist, ent)))
    def test_wrong_edition_and_identity(self):
        errors = audit.validate_metadata({'CFBundleIdentifier': 'wrong', 'CFBundleExecutable': '../evil', 'ThozhaEdition': 'commercial'}, {})
        self.assertGreaterEqual(len(errors), 5)
    def test_icon_and_single_instance_policy_are_required(self):
        plist = {'CFBundleIdentifier': audit.EXPECTED_ID, 'CFBundleExecutable': 'Thozha Preview', 'CFBundleVersion': 'test', 'ThozhaEdition': 'preview'}
        errors = audit.validate_metadata(plist, {k: True for k in audit.REQUIRED_ENTITLEMENTS})
        self.assertTrue(any('official Thozha icon' in x for x in errors))
        self.assertTrue(any('duplicate app instances' in x for x in errors))
    def test_missing_bundle_fails_without_side_effects(self):
        report = audit.audit(Path('/this/path/does/not/exist/Thozha Preview.app'))
        self.assertTrue(report['failures'])

if __name__ == '__main__':
    unittest.main()
