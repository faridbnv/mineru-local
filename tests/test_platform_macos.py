"""Runs the generated macOS POSIX shims and process-tree kill for real, from a folder with spaces."""
import os
import subprocess
import sys
import tempfile
import time
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(REPO))

from mineru_local import core  # noqa: E402


@unittest.skipUnless(sys.platform == "darwin", "macOS shims")
class MacShimTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name) / "My Tools" / "mineru local"
        self.layout = core.Layout(self.root)
        venv_bin = self.root / "venv" / "bin"
        venv_bin.mkdir(parents=True)
        # Stand-ins: symlinks to this Python play both mineru-kit and the venv's python.
        os.symlink(sys.executable, venv_bin / "mineru-kit")
        os.symlink(sys.executable, venv_bin / "python")
        self.layout.bin.mkdir(parents=True)

    def tearDown(self):
        self.tmp.cleanup()

    def run_shim(self, name, *args):
        from mineru_local import platform_macos
        platform_macos.write_shims(self.layout, None)
        env = {k: v for k, v in os.environ.items() if k not in ("MINERU_HOME", "HF_HOME", "PYTHONPATH")}
        return subprocess.run([str(self.layout.bin / name), *args], capture_output=True, text=True, env=env)

    def test_mineru_kit_shim_sets_the_folder_environment_and_passes_arguments(self):
        out = self.run_shim(
            "mineru-kit", "-c",
            "import os, sys; print(os.environ['MINERU_HOME']); print(os.environ['HF_HOME']); print(sys.argv[1:])",
            "two words",
        )
        self.assertEqual(out.returncode, 0, out.stderr)
        lines = out.stdout.splitlines()
        self.assertEqual(Path(lines[0]).resolve(), (self.root / "data" / "mineru").resolve())
        self.assertEqual(Path(lines[1]).resolve(), (self.root / "data" / "hf").resolve())
        self.assertEqual(lines[2], "['two words']")

    def test_mineru_kit_shim_returns_the_exit_code(self):
        self.assertEqual(self.run_shim("mineru-kit", "-c", "raise SystemExit(7)").returncode, 7)

    def test_mineru_local_shim_runs_the_app_package_with_the_arguments(self):
        pkg = self.root / "app" / "mineru_local"
        pkg.mkdir(parents=True)
        (pkg / "__main__.py").write_text("import sys; print(sys.argv[1:])", encoding="utf-8")
        out = self.run_shim("mineru-local", "version", "two words")
        self.assertEqual(out.returncode, 0, out.stderr)
        self.assertEqual(out.stdout.strip(), "['version', 'two words']")

    def test_mineru_local_shim_routes_update_and_upgrade_to_install_sh(self):
        app = self.root / "app"
        app.mkdir(parents=True)
        (app / "install.sh").write_text("#!/bin/bash\nprintf '%s\\n' \"$*\"\n", encoding="utf-8")
        out1 = self.run_shim("mineru-local", "update", "--check")
        out2 = self.run_shim("mineru-local", "upgrade", "--force")
        self.assertEqual(out1.returncode, 0, out1.stderr)
        self.assertEqual(out2.returncode, 0, out2.stderr)
        self.assertIn("--update --check", out1.stdout)
        self.assertIn("--update --force", out2.stdout)

    def test_kill_tree_terminates_process_group_including_child(self):
        from mineru_local import platform_macos
        child_pid_file = Path(self.tmp.name) / "child.pid"
        script = (
            "import subprocess, sys, time\n"
            f"p = subprocess.Popen([sys.executable, '-c', 'import time; time.sleep(60)'])\n"
            f"open({str(child_pid_file)!r}, 'w').write(str(p.pid))\n"
            "time.sleep(60)\n"
        )
        proc = subprocess.Popen([sys.executable, "-c", script], **platform_macos.popen_kwargs())
        deadline = time.monotonic() + 5.0
        while not child_pid_file.exists() and time.monotonic() < deadline:
            time.sleep(0.05)
        child_pid = int(child_pid_file.read_text())
        platform_macos.kill_tree(proc.pid)
        proc.wait(timeout=5)
        # Child in the same process group must also be gone.
        with self.assertRaises(ProcessLookupError):
            os.kill(child_pid, 0)


if __name__ == "__main__":
    unittest.main()
