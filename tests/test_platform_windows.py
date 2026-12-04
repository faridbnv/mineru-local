"""Runs the generated command shims for real, from a folder whose path has spaces."""
import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))

from mineru_local import core  # noqa: E402


@unittest.skipUnless(os.name == "nt", "Windows shims")
class ShimTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "My Tools" / "mineru local"
        self.layout = core.Layout(self.root)
        scripts = self.root / "venv" / "Scripts"
        scripts.mkdir(parents=True)
        # Stand-ins: a copy of this Python plays both mineru-kit.exe and the venv's python.exe.
        shutil.copy(sys.executable, scripts / "mineru-kit.exe")
        shutil.copy(sys.executable, scripts / "python.exe")
        for dll in Path(sys.executable).parent.glob("python3*.dll"):
            shutil.copy(dll, scripts)
        self.layout.bin.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def run_shim(self, name, *args):
        from mineru_local import platform_windows
        platform_windows.write_shims(self.layout, 0)
        env = {k: v for k, v in os.environ.items() if k not in ("MINERU_HOME", "PYTHONPATH")}
        env["PYTHONHOME"] = sys.base_prefix  # the copied python.exe stand-ins need to find the standard library
        return subprocess.run([str(self.layout.bin / f"{name}.cmd"), *args], capture_output=True, text=True, env=env)

    def test_mineru_kit_shim_sets_the_folder_environment_and_passes_arguments(self):
        out = self.run_shim("mineru-kit", "-c", "import os; print(os.environ['MINERU_HOME']); "
                                               "print(os.environ['CUDA_VISIBLE_DEVICES'])")
        self.assertEqual(out.returncode, 0, out.stderr)
        lines = out.stdout.split()
        self.assertEqual(Path(" ".join(lines[:-1])), self.root / "data" / "mineru")
        self.assertEqual(lines[-1], "0")

    def test_mineru_kit_shim_returns_the_exit_code(self):
        self.assertEqual(self.run_shim("mineru-kit", "-c", "raise SystemExit(7)").returncode, 7)

    def test_mineru_local_shim_runs_the_app_package_with_the_arguments(self):
        pkg = self.root / "app" / "mineru_local"
        pkg.mkdir(parents=True)
        (pkg / "__main__.py").write_text("import sys; print(sys.argv[1:])", encoding="utf-8")
        out = self.run_shim("mineru-local", "version", "two words")
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.strip(), "['version', 'two words']")


if __name__ == "__main__":
    unittest.main()
