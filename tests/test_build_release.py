"""Tests for tools/build_release.py."""
import hashlib
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]


class BuildReleaseTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.tmp = tempfile.TemporaryDirectory()
        cls.out = Path(cls.tmp.name)
        subprocess.run([sys.executable, str(REPO / "tools" / "build_release.py"), "--version", "v1.2.3",
                        "--out", str(cls.out)], check=True, cwd=REPO)
        cls.zip = cls.out / "mineru-local-app.zip"

    @classmethod
    def tearDownClass(cls):
        cls.tmp.cleanup()

    def test_app_zip_holds_what_the_installer_copies_with_forward_slashes(self):
        names = zipfile.ZipFile(self.zip).namelist()
        for needed in ("install.ps1", "recipes/windows-nvidia.json", "recipes/windows-nvidia.lock",
                       "mineru_local/core.py", "mineru_local/ui.pyw", "tests/smoke.pdf", "LICENSE"):
            self.assertIn(needed, names)
        self.assertFalse([n for n in names if "\\" in n or "__pycache__" in n])

    def test_released_installer_carries_the_version_and_the_zip_checksum(self):
        text = (self.out / "install.ps1").read_text(encoding="utf-8")
        digest = hashlib.sha256(self.zip.read_bytes()).hexdigest()
        self.assertIn("$AppVersion = '1.2.3'", text)
        self.assertIn(f"$AppSha256 = '{digest}'", text)

    def test_zipped_installer_carries_the_version(self):
        text = zipfile.ZipFile(self.zip).read("install.ps1").decode("utf-8")
        self.assertIn("$AppVersion = '1.2.3'", text)

    def test_checksums_file_lists_both_assets(self):
        sums = (self.out / "SHA256SUMS").read_text()
        self.assertIn("mineru-local-app.zip", sums)
        self.assertIn("install.ps1", sums)


if __name__ == "__main__":
    unittest.main()
