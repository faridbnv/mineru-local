"""mineru-local: look after the MinerU install in this folder."""
from __future__ import annotations

import argparse
import datetime
import os
import subprocess
import sys
from importlib import metadata

from . import core

DESCRIPTION = """Look after the MinerU install in this folder.
To convert documents, open "MinerU Local" from the Start Menu, or use MinerU's own command:
  mineru-kit parse "C:\\Books\\book.pdf" -o "C:\\Books\\out\\book.md"
"""


def _ctx(layout: core.Layout, name: str) -> core.Ctx:
    state = core.load_state(layout)
    log = layout.logs / f"{name}-{datetime.datetime.now():%Y%m%d-%H%M%S}.log"
    layout.logs.mkdir(exist_ok=True)
    return core.Ctx(layout, core.load_recipe(layout.app, state["recipe"]), state, log)


def cmd_install(layout: core.Layout, log: str) -> int:
    state = core.load_state(layout)
    return core.run_install(layout, core.load_recipe(layout.app, state["recipe"]), log)


def cmd_doctor(layout: core.Layout) -> int:
    ctx = _ctx(layout, "doctor")
    problems = 0
    if not ctx.state.get("complete"):
        core.say("The install is not finished. Run the install command again to complete it.")
        problems += 1
    # The same checks the installer ran before installing, for the setup that was installed.
    ps = ["powershell", "-NoProfile", "-ExecutionPolicy", "Bypass", "-File", str(layout.app / "install.ps1"),
          "-CheckOnly", "-Dir", str(layout.root), "-Recipe", ctx.state["recipe"]]
    problems += subprocess.run(ps).returncode != 0
    core.say("Checking the installed environment")
    for title, fn in [("GPU engine", core.step_verify), ("Quality tier", core.step_hardware),
                      ("Models", lambda c: core.run(c, [layout.exe("mineru-kit"), "models", "verify", "--tier",
                                                         c.recipe["tier"]], "Checking the models"))]:
        try:
            fn(ctx)
            core.say(f"  [OK  ] {title}")
        except core.StepError as e:
            problems += 1
            core.say(f"  [FAIL] {title}: {e}")
            if e.fix:
                core.say(f"         What to do: {e.fix}")
    core.say("")
    core.say("Everything looks right." if not problems else f"{problems} problem(s) found. Log: {ctx.log}")
    return 1 if problems else 0


def cmd_test(layout: core.Layout) -> int:
    ctx = _ctx(layout, "test")
    core.say("Converting a 2-page test document on the GPU (the first run loads the models: about a minute)")
    try:
        core.step_smoke(ctx)
    except core.StepError as e:
        core.say(f"The test failed: {e}")
        if e.fix:
            core.say(f"What to do: {e.fix}")
        core.say(f"Log: {ctx.log}")
        return 1
    core.say(f"Test passed. The result is in {layout.logs / 'smoke-test.md'}")
    return 0


def cmd_ui(layout: core.Layout) -> int:
    from . import platform_windows as plat
    pythonw = layout.exe("pythonw")
    plat.start_detached([str(pythonw), str(layout.app / "mineru_local" / "ui.pyw")], dict(os.environ))
    return 0


def cmd_version(layout: core.Layout) -> int:
    state = core.load_state(layout)
    core.say(f"mineru-local {state.get('app_version')}")
    core.say(f"setup        {state.get('recipe')} {state.get('recipe_version')}")
    core.say(f"GPU          {state.get('gpu_name')}")
    core.say(f"folder       {layout.root}")
    for pkg in ("mineru", "torch", "lmdeploy", "mineru-llama-cpp", "onnxruntime-directml"):
        try:
            core.say(f"{pkg:<12} {metadata.version(pkg)}")
        except metadata.PackageNotFoundError:
            pass
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="mineru-local", description=DESCRIPTION,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True, metavar="command")
    sub.add_parser("ui", help="open the MinerU Local window")
    sub.add_parser("doctor", help="check this PC and the install, and say what is wrong")
    sub.add_parser("test", help="convert a 2-page test document to check that everything works")
    sub.add_parser("version", help="show what is installed")
    sub.add_parser("upgrade", help="update to the latest release (your models and settings are kept)")
    sub.add_parser("uninstall", help="remove this install, its PATH entry and its Start Menu shortcut")
    install = sub.add_parser("install", help="(used by the installer)")
    install.add_argument("--log", required=True)
    args = parser.parse_args(argv)

    layout = core.Layout.here()
    if args.cmd == "install":
        return cmd_install(layout, args.log)
    if args.cmd in ("upgrade", "uninstall"):
        # These replace the environment this Python runs from, so bin\mineru-local.cmd hands them to PowerShell.
        core.say(f"Run it from a terminal as:  mineru-local {args.cmd}")
        return 2
    return {"doctor": cmd_doctor, "test": cmd_test, "ui": cmd_ui, "version": cmd_version}[args.cmd](layout)


if __name__ == "__main__":
    sys.exit(main())
