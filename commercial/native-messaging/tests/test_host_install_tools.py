import os
import pathlib
import stat
import subprocess
import tempfile
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[3]
INSTALLER = ROOT / "commercial/native-messaging/install_chrome_host.sh"
UNINSTALLER = ROOT / "commercial/native-messaging/uninstall_chrome_host.sh"
DIA_INSTALLER = ROOT / "commercial/native-messaging/install_dia_host.sh"
DIA_UNINSTALLER = ROOT / "commercial/native-messaging/uninstall_dia_host.sh"
EXTENSION_ID = "a" * 32
DIA_EXTENSION_ID = "pninhcnbaeplbfoojjgdbhhcjbgpafpe"


class NativeHostInstallToolTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="thozha-host-install-")
        self.root = pathlib.Path(self.temp.name)
        self.host = self.root / "fake native host"
        self.host.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        self.host.chmod(0o700)
        self.destination = self.root / "isolated Chrome profile"
        self.manifest = self.destination / "com.vijayraghavan.thozha.json"

    def tearDown(self):
        self.temp.cleanup()

    def run_tool(self, tool, *args):
        return subprocess.run([str(tool), *map(str, args)], capture_output=True, text=True)

    def test_install_and_exact_uninstall(self):
        installed = self.run_tool(INSTALLER, EXTENSION_ID, self.host, self.destination)
        self.assertEqual(installed.returncode, 0, installed.stderr)
        contents = self.manifest.read_text(encoding="utf-8")
        self.assertIn(f"chrome-extension://{EXTENSION_ID}/", contents)
        self.assertIn(str(self.host), contents)
        self.assertEqual(stat.S_IMODE(self.manifest.stat().st_mode), 0o600)

        removed = self.run_tool(UNINSTALLER, EXTENSION_ID, self.host, self.destination)
        self.assertEqual(removed.returncode, 0, removed.stderr)
        self.assertFalse(self.manifest.exists())

    def test_existing_manifest_is_never_overwritten(self):
        self.destination.mkdir()
        self.manifest.write_text("preserve me", encoding="utf-8")
        result = self.run_tool(INSTALLER, EXTENSION_ID, self.host, self.destination)
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.manifest.read_text(encoding="utf-8"), "preserve me")

    def test_uninstall_refuses_manifest_identity_mismatch(self):
        self.run_tool(INSTALLER, EXTENSION_ID, self.host, self.destination)
        result = self.run_tool(UNINSTALLER, EXTENSION_ID, self.root / "other-host", self.destination)
        self.assertNotEqual(result.returncode, 0)
        self.assertTrue(self.manifest.exists())

    def test_invalid_extension_id_and_host_symlink_are_refused(self):
        invalid = self.run_tool(INSTALLER, "not-an-extension-id", self.host, self.destination)
        self.assertNotEqual(invalid.returncode, 0)
        link = self.root / "host-link"
        link.symlink_to(self.host)
        symlink = self.run_tool(INSTALLER, EXTENSION_ID, link, self.destination)
        self.assertNotEqual(symlink.returncode, 0)
        self.assertFalse(self.manifest.exists())

    def test_dia_wrapper_requires_and_uses_explicit_host_directory(self):
        missing = self.run_tool(DIA_INSTALLER, DIA_EXTENSION_ID, self.host)
        self.assertEqual(missing.returncode, 2)
        self.assertFalse(self.manifest.exists())

        installed = self.run_tool(DIA_INSTALLER, DIA_EXTENSION_ID, self.host, self.destination)
        self.assertEqual(installed.returncode, 0, installed.stderr)
        self.assertIn(f"chrome-extension://{DIA_EXTENSION_ID}/", self.manifest.read_text(encoding="utf-8"))
        removed = self.run_tool(DIA_UNINSTALLER, DIA_EXTENSION_ID, self.host, self.destination)
        self.assertEqual(removed.returncode, 0, removed.stderr)
        self.assertFalse(self.manifest.exists())


if __name__ == "__main__":
    unittest.main()
