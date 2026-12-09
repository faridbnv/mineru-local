"""The macOS-specific pieces the core and the UI need. (PATH, Applications launcher,
upgrade and uninstall are in install.sh, which owns every change outside the install folder.)"""
from __future__ import annotations

import os
import shlex
import signal
import subprocess
import time
from pathlib import Path

from .core import Layout

DRIVER_FIX = "Update macOS in System Settings > General > Software Update, and run the install command again."
UI_TIP = ("Before a long run: plug in the charger, close other AI tools and heavy graphics apps "
          "(they share unified memory) and run one job at a time.")
MONO_FONT = ("Menlo", 11)
DESCRIPTION = """Look after the MinerU install in this folder.
To convert documents, open "MinerU Local" from Applications / Spotlight, or use MinerU's own command:
  mineru-kit parse ~/Books/book.pdf -o ~/Books/out/book.md
"""
UNINSTALL_HELP = "remove this install, its PATH entry and its Applications launcher"


def _export_lines(layout: Layout, gpu_index: int | None) -> str:
    # Paths relative to $ROOT, so the shims keep working if the folder is moved.
    root = str(layout.root)
    lines = []
    for key, value in layout.extra_env(gpu_index).items():
        if value.startswith(root):
            suffix = value[len(root):]
            lines.append(f'export {key}="$ROOT{suffix}"\n')
        else:
            lines.append(f"export {key}={shlex.quote(value)}\n")
    return "".join(lines)


def _write_sh(path: Path, text: str) -> None:
    path.write_text(text, encoding="utf-8", newline="\n")
    path.chmod(0o755)


_HEAD = '#!/bin/sh\nROOT=$(cd "$(dirname "$0")/.." && pwd -P)\n'


def write_shims(layout: Layout, gpu_index: int | None) -> None:
    layout.bin.mkdir(parents=True, exist_ok=True)
    env = _export_lines(layout, gpu_index)
    _write_sh(
        layout.bin / "mineru-kit",
        _HEAD + env + 'exec "$ROOT/venv/bin/mineru-kit" "$@"\n',
    )
    # Update and uninstall replace or delete the venv, so they run in install.sh with no Python from it running.
    _write_sh(
        layout.bin / "mineru-local",
        _HEAD
        + 'case "${1:-}" in\n'
        + '  update|upgrade) shift; exec /bin/bash "$ROOT/app/install.sh" --dir "$ROOT" --update "$@" ;;\n'
        + '  uninstall)      shift; exec /bin/bash "$ROOT/app/install.sh" --dir "$ROOT" --uninstall "$@" ;;\n'
        + 'esac\n'
        + env
        + 'export PYTHONPATH="$ROOT/app"\n'
        + 'exec "$ROOT/venv/bin/python" -P -m mineru_local "$@"\n',
    )


def popen_kwargs() -> dict:
    # Put the child in its own process group so kill_tree stops MinerU and all of its workers together.
    return {"start_new_session": True}


def kill_tree(pid: int) -> None:
    try:
        pgid = os.getpgid(pid)
    except OSError:
        return
    try:
        os.killpg(pgid, signal.SIGTERM)
    except OSError:
        return
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            os.killpg(pgid, 0)
        except OSError:
            return
        time.sleep(0.05)
    try:
        os.killpg(pgid, signal.SIGKILL)
    except OSError:
        pass


def open_folder(path: Path) -> None:
    subprocess.Popen(["open", str(path)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def start_detached(args: list[str], env: dict[str, str]) -> None:
    subprocess.Popen(
        args, env=env, start_new_session=True,
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True,
    )


def _app_bundle_owns(bundle: Path, root: Path) -> bool:
    launcher = bundle / "Contents" / "MacOS" / "MinerU Local"
    try:
        return str(root) in launcher.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return False


def launch_ui(layout: Layout) -> None:
    bundle = Path.home() / "Applications" / "MinerU Local.app"
    if bundle.is_dir() and _app_bundle_owns(bundle, layout.root):
        subprocess.Popen(["open", "-a", str(bundle)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                         stderr=subprocess.DEVNULL)
        return
    start_detached([str(layout.exe("python")), "-P", str(layout.app / "mineru_local" / "ui.pyw")], dict(os.environ))


def check_command(layout: Layout, recipe_id: str) -> list[str]:
    return ["/bin/bash", str(layout.app / "install.sh"), "--check-only", "--dir", str(layout.root), "--recipe",
            recipe_id]


def format_cmd(args: list) -> str:
    return shlex.join(str(a) for a in args)
