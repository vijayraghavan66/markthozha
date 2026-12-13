import importlib.util
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[3]
SPEC = importlib.util.spec_from_file_location("provenance_check", ROOT / "commercial/tools/provenance_check.py")
provenance = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(provenance)


class PackageDependencyPolicyTests(unittest.TestCase):
    def test_repository_local_package_is_allowed(self):
        with tempfile.TemporaryDirectory() as temp:
            commercial = Path(temp) / "commercial"
            manifest = commercial / "pointer/Package.swift"
            target = commercial / "app"
            manifest.parent.mkdir(parents=True)
            target.mkdir()
            (target / "Package.swift").write_text("// local fixture")
            errors = provenance.package_dependency_problems(
                manifest, '.package(name: "Core", path: "../app")', commercial
            )
            self.assertEqual(errors, [])

    def test_remote_package_is_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            commercial = Path(temp) / "commercial"
            manifest = commercial / "app/Package.swift"
            manifest.parent.mkdir(parents=True)
            errors = provenance.package_dependency_problems(
                manifest, '.package(url: "https://example.invalid/dependency.git", from: "1.0.0")', commercial
            )
            self.assertEqual(len(errors), 1)
            self.assertIn("third-party", errors[0])

    def test_local_package_path_must_exist_and_stay_inside_commercial(self):
        with tempfile.TemporaryDirectory() as temp:
            commercial = Path(temp) / "commercial"
            manifest = commercial / "app/Package.swift"
            manifest.parent.mkdir(parents=True)
            missing = provenance.package_dependency_problems(manifest, '.package(path: "../missing")', commercial)
            escaping = provenance.package_dependency_problems(manifest, '.package(path: "../../../outside")', commercial)
            self.assertIn("no Package.swift", missing[0])
            self.assertIn("escapes commercial", escaping[0])


if __name__ == "__main__":
    unittest.main()
