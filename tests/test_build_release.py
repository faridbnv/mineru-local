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
        for needed in ("install.ps1", "install.sh", "recipes/windows-nvidia.json", "recipes/windows-nvidia.lock",
                       "recipes/macos-mlx.json", "recipes/macos-mlx.lock", "recipes/macos-metal.json",
                       "recipes/macos-metal.lock", "mineru_local/core.py", "mineru_local/plat.py",
                       "mineru_local/platform_macos.py", "mineru_local/ui.pyw",
                       "mineru_local/assets/mineru-local.icns", "mineru_local/assets/mineru-local.ico",
                       "mineru_local/assets/mineru-local.png", "tests/smoke.pdf", "LICENSE"):
            self.assertIn(needed, names)
        self.assertFalse([n for n in names if "\\" in n or "__pycache__" in n])

    def test_released_installers_carry_the_version_and_the_zip_checksum(self):
        digest = hashlib.sha256(self.zip.read_bytes()).hexdigest()
        ps = (self.out / "install.ps1").read_text(encoding="utf-8")
        self.assertIn("$AppVersion = '1.2.3'", ps)
        self.assertIn(f"$AppSha256 = '{digest}'", ps)
        sh_bytes = (self.out / "install.sh").read_bytes()
        self.assertNotIn(b"\r\n", sh_bytes)  # LF line endings for macOS bash
        sh = sh_bytes.decode("utf-8")
        self.assertIn("APP_VERSION='1.2.3'", sh)
        self.assertIn(f"APP_SHA256='{digest}'", sh)

    def test_zipped_installers_carry_the_version(self):
        ps = zipfile.ZipFile(self.zip).read("install.ps1").decode("utf-8")
        sh = zipfile.ZipFile(self.zip).read("install.sh").decode("utf-8")
        self.assertIn("$AppVersion = '1.2.3'", ps)
        self.assertIn("APP_VERSION='1.2.3'", sh)

    def test_checksums_file_lists_all_assets(self):
        sums = (self.out / "SHA256SUMS").read_text()
        self.assertIn("mineru-local-app.zip", sums)
        self.assertIn("install.ps1", sums)
        self.assertIn("install.sh", sums)

    def test_release_notes_include_windows_and_macos_install_commands(self):
        notes = (self.out / "NOTES.md").read_text(encoding="utf-8")
        self.assertIn("install.ps1", notes)
        self.assertIn("install.sh", notes)


if __name__ == "__main__":
    unittest.main()
