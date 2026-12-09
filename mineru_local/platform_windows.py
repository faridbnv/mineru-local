"""The Windows-specific pieces the core and the UI need. (PATH, Start Menu, upgrade and uninstall
are in install.ps1, which owns every change outside the install folder.)"""
from __future__ import annotations

import os
import subprocess
from pathlib import Path

from .core import Layout

NO_WINDOW = getattr(subprocess, "CREATE_NO_WINDOW", 0)

DRIVER_FIX = ("Update the GPU driver (nvidia.com/drivers, amd.com/support or intel.com/support), restart Windows, "
              "and run the install command again.")
UI_TIP = ("Before a long run: plug in the charger, set Windows to Best performance, close games, video apps and "
          "other AI tools (they share the GPU's memory) and run one job at a time.")
MONO_FONT = ("Consolas", 9)
DESCRIPTION = """Look after the MinerU install in this folder.
To convert documents, open "MinerU Local" from the Start Menu, or use MinerU's own command:
  mineru-kit parse "C:\\Books\\book.pdf" -o "C:\\Books\\out\\book.md"
"""
UNINSTALL_HELP = "remove this install, its PATH entry and its Start Menu shortcut"

_HEAD = '@echo off\nsetlocal\nfor %%I in ("%~dp0..") do set "ROOT=%%~fI"\n'


def _set_lines(layout: Layout, gpu_index: int | None) -> str:
    # Paths relative to %ROOT%, so the shims keep working if the folder is moved.
    root = str(layout.root)
    lines = []
    for key, value in layout.extra_env(gpu_index).items():
        if value.startswith(root):
            value = "%ROOT%" + value[len(root):]
        lines.append(f'set "{key}={value}"\n')
    return "".join(lines)


def _write_cmd(path: Path, text: str) -> None:
    path.write_text(text, encoding="ascii", newline="\r\n")  # cmd.exe wants CRLF


def write_shims(layout: Layout, gpu_index: int | None) -> None:
    layout.bin.mkdir(parents=True, exist_ok=True)
    env = _set_lines(layout, gpu_index)
    _write_cmd(layout.bin / "mineru-kit.cmd",
               _HEAD + env + '"%ROOT%\\venv\\Scripts\\mineru-kit.exe" %*\nexit /b %ERRORLEVEL%\n')
    ps = 'powershell -NoProfile -ExecutionPolicy Bypass -File "%ROOT%\\app\\install.ps1" -Dir "%ROOT%"'
    # Update and uninstall replace or delete the venv, so they run in PowerShell with no Python from it
    # running. They also rewrite this file, so each is one parsed line: "call exit /b %%ERRORLEVEL%%"
    # reads the exit code after PowerShell returns without reading the file again.
    done = "& call exit /b %%ERRORLEVEL%%)"
    _write_cmd(layout.bin / "mineru-local.cmd",
               _HEAD
               + f'if /i "%~1"=="update" ({ps} -Update %2 %3 %4 %5 {done}\n'
               + f'if /i "%~1"=="upgrade" ({ps} -Upgrade %2 %3 %4 %5 {done}\n'
               + f'if /i "%~1"=="uninstall" ({ps} -Uninstall %2 %3 %4 %5 {done}\n'
               + env
               + 'set "PYTHONPATH=%ROOT%\\app"\n'
               + '"%ROOT%\\venv\\Scripts\\python.exe" -P -m mineru_local %*\nexit /b %ERRORLEVEL%\n')


def popen_kwargs() -> dict:
    return {"creationflags": NO_WINDOW}


def kill_tree(pid: int) -> None:
    # MinerU starts worker processes; kill the whole tree so the GPU memory is freed.
    subprocess.run(["taskkill", "/T", "/F", "/PID", str(pid)], capture_output=True, creationflags=NO_WINDOW)


def open_folder(path: Path) -> None:
    os.startfile(path)


def start_detached(args: list[str], env: dict[str, str]) -> None:
    subprocess.Popen(args, env=env, creationflags=subprocess.DETACHED_PROCESS | NO_WINDOW, close_fds=True)


def launch_ui(layout: Layout) -> None:
    pythonw = layout.exe("pythonw")
    start_detached([str(pythonw), str(layout.app / "mineru_local" / "ui.pyw")], dict(os.environ))


def check_command(layout: Layout, recipe_id: str) -> list[str]:
    return ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(layout.app / "install.ps1"),
            "-CheckOnly", "-Dir", str(layout.root), "-Recipe", recipe_id]


def format_cmd(args: list) -> str:
    return subprocess.list2cmdline([str(a) for a in args])
