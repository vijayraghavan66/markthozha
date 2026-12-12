import importlib.util
import unittest
from pathlib import Path

path = Path(__file__).resolve().parents[1] / 'audit_preview_bundle.py'
spec = importlib.util.spec_from_file_location('audit_preview_bundle', path)
audit = importlib.util.module_from_spec(spec)
spec.loader.exec_module(audit)

class MetadataTests(unittest.TestCase):
    def test_valid_preview_and_missing_entitlement(self):
        plist = {'CFBundleIdentifier': audit.EXPECTED_ID, 'CFBundleExecutable': 'Thozha Preview', 'CFBundleVersion': 'test-dirty', 'ThozhaEdition': 'preview'}
        ent = {k: True for k in audit.REQUIRED_ENTITLEMENTS}
        self.assertEqual(audit.validate_metadata(plist, ent), [])
        ent.pop('com.apple.security.device.audio-input')
        self.assertTrue(any('audio-input' in x for x in audit.validate_metadata(plist, ent)))
    def test_wrong_edition_and_identity(self):
        errors = audit.validate_metadata({'CFBundleIdentifier': 'wrong', 'CFBundleExecutable': '../evil', 'ThozhaEdition': 'commercial'}, {})
        self.assertGreaterEqual(len(errors), 5)
    def test_missing_bundle_fails_without_side_effects(self):
        report = audit.audit(Path('/this/path/does/not/exist/Thozha Preview.app'))
        self.assertTrue(report['failures'])

if __name__ == '__main__':
    unittest.main()
