"""Install steps and the folder layout. Standard library only: this runs before MinerU is installed."""
from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import time
import traceback
from dataclasses import dataclass
from pathlib import Path
from typing import Callable

WINDOWS = os.name == "nt"
RECIPE_KEYS = ("id", "version", "python", "lock", "indexes", "mineru_config", "tier", "verify")


class StepError(Exception):
    """A step failed in a way the user can act on: what happened, and what to do."""

    def __init__(self, message: str, fix: str = ""):
        super().__init__(message)
        self.fix = fix


class Layout:
    """Where everything lives inside the install folder."""

    def __init__(self, root: Path):
        self.root = Path(root)
        self.app = self.root / "app"
        self.venv = self.root / "venv"
        self.data_mineru = self.root / "data" / "mineru"
        self.data_hf = self.root / "data" / "hf"
        self.bin = self.root / "bin"
        self.logs = self.root / "logs"
        self.state_file = self.root / "state.json"

    @classmethod
    def here(cls) -> "Layout":
        return cls(Path(__file__).resolve().parents[2])  # <root>/app/mineru_local/core.py

    def exe(self, name: str) -> Path:
        return self.venv / ("Scripts" if WINDOWS else "bin") / (name + (".exe" if WINDOWS else ""))

    @property
    def uv(self) -> Path:
        return self.bin / ("uv.exe" if WINDOWS else "uv")

    def extra_env(self, gpu_index: int | None) -> dict[str, str]:
        """The variables MinerU needs; the shims set the same ones."""
        env = {"MINERU_HOME": str(self.data_mineru), "HF_HOME": str(self.data_hf),
               "MODELSCOPE_CACHE": str(self.root / "data" / "modelscope"),
               "PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8"}
        if gpu_index is not None:
            # CUDA numbers GPUs fastest-first by default; nvidia-smi (where the index came from) uses PCI order.
            env |= {"CUDA_DEVICE_ORDER": "PCI_BUS_ID", "CUDA_VISIBLE_DEVICES": str(gpu_index)}
        return env

    def env(self, gpu_index: int | None) -> dict[str, str]:
        return dict(os.environ) | self.extra_env(gpu_index)


def load_recipe(app: Path, rid: str) -> dict:
    recipe = json.loads((Path(app) / "recipes" / f"{rid}.json").read_text(encoding="utf-8"))
    missing = [k for k in RECIPE_KEYS if k not in recipe]
    if missing:
        raise ValueError(f"recipe {rid} is missing: {', '.join(missing)}")
    return recipe


def load_state(layout: Layout) -> dict:
    return json.loads(layout.state_file.read_text(encoding="utf-8-sig"))  # -sig: tolerate a BOM


def save_state(layout: Layout, state: dict) -> None:
    layout.state_file.write_text(json.dumps(state, indent=2), encoding="utf-8")


def to_yaml(d: dict, indent: int = 0) -> str:
    """YAML for a nested dict of plain values: all MinerU's config.yaml needs."""
    out = []
    for key, value in d.items():
        pad = "  " * indent
        if isinstance(value, dict):
            out.append(f"{pad}{key}:\n{to_yaml(value, indent + 1)}")
        else:
            text = str(value).lower() if isinstance(value, bool) else str(value)
            out.append(f"{pad}{key}: {text}\n")
    return "".join(out)


# ---------------------------------------------------------------- running programs

@dataclass
class Ctx:
    layout: Layout
    recipe: dict
    state: dict
    log: Path

    @property
    def env(self) -> dict[str, str]:
        return self.layout.env(self.state.get("gpu_index"))


def _plat():
    from . import plat
    return plat


def run(ctx: Ctx, args: list, what: str, fix: str = "", heartbeat: int = 60) -> str:
    """Run a program with its output in the log. Long runs print a line every minute so the window
    never looks stuck. Returns the program's output; raises StepError with the log's tail on failure."""
    args = [str(a) for a in args]
    start = time.monotonic()
    with open(ctx.log, "a", encoding="utf-8", errors="replace") as log:
        log.write(f"\n> {_plat().format_cmd(args)}\n")
        log.flush()
        mark = log.tell()
        proc = subprocess.Popen(args, stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL,
                                env=ctx.env, cwd=ctx.layout.root)
        next_beat = heartbeat
        while proc.poll() is None:
            time.sleep(0.5)
            if time.monotonic() - start > next_beat:
                say(f"      still working ({int(time.monotonic() - start) // 60} min)")
                next_beat += heartbeat
    with open(ctx.log, encoding="utf-8", errors="replace") as log:
        log.seek(mark)
        output = log.read()
    if proc.returncode != 0:
        tail = "\n".join(output.strip().splitlines()[-12:])
        raise StepError(f"{what} failed (exit code {proc.returncode}). Last lines of the log:\n{tail}", fix)
    return output


def say(text: str) -> None:
    # The console may not hold every character (cp1252 under the installer's pipe): a ? beats a crash.
    enc = sys.stdout.encoding or "utf-8"
    print(text.encode(enc, "replace").decode(enc), flush=True)


def hardware_info(ctx: Ctx) -> dict:
    out = run(ctx, [ctx.layout.exe("mineru-kit"), "hardware", "info", "--json"], "Reading MinerU's hardware report")
    return json.loads(out[out.index("{"):])  # skip any log lines MinerU prints before the JSON


def _runtime(info: dict, name: str) -> dict:
    for r in info.get("runtimes", []):
        if r.get("name") == name and r.get("status") == "ok":
            return r.get("data") or {}
    return {}


def cuda_device_names(info: dict) -> list[str]:
    cuda = _runtime(info, "torch").get("backends", {}).get("cuda", {})
    return [d.get("name", "?") for d in cuda.get("devices", [])] if cuda.get("available") else []


def vulkan_device_names(info: dict) -> list[str]:
    return [d.get("description", d.get("name", "?")) for d in _runtime(info, "llama-cpp").get("devices", [])
            if d.get("backend") == "vulkan"]


def mps_available(info: dict) -> bool:
    return bool(_runtime(info, "torch").get("backends", {}).get("mps", {}).get("available"))


def mlx_vlm_version(info: dict) -> str | None:
    data = _runtime(info, "mlx-vlm")
    return (data.get("version") or "installed") if data else None


def llama_cpp_native_ok(info: dict) -> bool:
    return _runtime(info, "llama-cpp").get("backend") == "platform_native"


def check_smoke_output(md: str) -> None:
    # The test PDF has "E = mc2" and a table with "Apple"; both must come through.
    if "Apple" not in md or "mc" not in md:
        raise StepError("The test document was converted, but its table or equation is missing from the result.",
                        "Run 'mineru-local test' to try again; if it repeats, open an issue with the log.")


# ---------------------------------------------------------------- checks of the installed environment

def verify_torch_cuda(ctx: Ctx) -> None:
    names = cuda_device_names(hardware_info(ctx))
    if not names:
        raise StepError("PyTorch was installed but can't use the NVIDIA GPU.", _plat().DRIVER_FIX)
    say(f"      PyTorch sees {names[0]}")


def verify_lmdeploy_turbomind(ctx: Ctx) -> None:
    code = "import sys, lmdeploy.turbomind as t; sys.exit(0 if t.is_available() else 3)"
    run(ctx, [ctx.layout.exe("python"), "-c", code], "Loading LMDeploy's GPU engine (TurboMind)", _plat().DRIVER_FIX)
    say("      LMDeploy's GPU engine loads")


def verify_llama_cpp_vulkan(ctx: Ctx) -> None:
    names = vulkan_device_names(hardware_info(ctx))
    if not names:
        raise StepError("llama.cpp was installed but finds no GPU through Vulkan.", _plat().DRIVER_FIX)
    say(f"      llama.cpp sees {', '.join(names)} through Vulkan")


def verify_torch_mps(ctx: Ctx) -> None:
    if not mps_available(hardware_info(ctx)):
        raise StepError("PyTorch was installed but can't use the Apple Silicon GPU (MPS).", _plat().DRIVER_FIX)
    say("      PyTorch sees Apple Silicon GPU (MPS)")


def verify_mlx_metal(ctx: Ctx) -> None:
    ver = mlx_vlm_version(hardware_info(ctx))
    if not ver:
        raise StepError("MLX-VLM was installed but MinerU can't load it.", _plat().DRIVER_FIX)
    code = "import sys, mlx.core as mx; sys.exit(0 if mx.metal.is_available() else 3)"
    run(ctx, [ctx.layout.exe("python"), "-c", code], "Checking Apple MLX Metal GPU access", _plat().DRIVER_FIX)
    say(f"      MLX sees Apple Silicon GPU (Metal, mlx-vlm {ver})")


def verify_llama_cpp_metal(ctx: Ctx) -> None:
    if not llama_cpp_native_ok(hardware_info(ctx)):
        raise StepError("llama.cpp was installed but MinerU can't load its native Metal backend.", _plat().DRIVER_FIX)
    code = "import mineru_llama_cpp"
    run(ctx, [ctx.layout.exe("python"), "-c", code], "Loading llama.cpp Metal engine", _plat().DRIVER_FIX)
    say("      llama.cpp loads with native Metal support")


VERIFY: dict[str, Callable[[Ctx], None]] = {
    "torch_cuda": verify_torch_cuda,
    "lmdeploy_turbomind": verify_lmdeploy_turbomind,
    "llama_cpp_vulkan": verify_llama_cpp_vulkan,
    "torch_mps": verify_torch_mps,
    "mlx_metal": verify_mlx_metal,
    "llama_cpp_metal": verify_llama_cpp_metal,
}


# ---------------------------------------------------------------- the steps

def step_packages(ctx: Ctx) -> None:
    r, lay = ctx.recipe, ctx.layout
    args = [lay.uv, "pip", "sync", lay.app / "recipes" / r["lock"], "--python", lay.exe("python"),
            "--index-url", r["indexes"][0], "--index-strategy", "unsafe-best-match"]
    for extra in r["indexes"][1:]:
        args += ["--extra-index-url", extra]
    net_fix = "Check the internet connection and run the install command again; finished downloads are kept."
    run(ctx, args, "Installing the packages", net_fix)
    run(ctx, [lay.uv, "pip", "check", "--python", lay.exe("python")], "Checking the installed packages")


def step_verify(ctx: Ctx) -> None:
    for name in ctx.recipe["verify"]:
        VERIFY[name](ctx)


def step_config(ctx: Ctx) -> None:
    ctx.layout.data_mineru.mkdir(parents=True, exist_ok=True)
    path = ctx.layout.data_mineru / "config.yaml"
    config = json.loads(json.dumps(ctx.recipe["mineru_config"]))  # a copy
    # The setup decides the engines; where models come from is the user's (modelscope where Hugging Face is blocked).
    old = re.search(r"^\s+source:\s*(\S+)", path.read_text(encoding="utf-8"), re.M) if path.exists() else None
    if ctx.state.get("model_source") == "modelscope":  # the installer couldn't reach Hugging Face
        config["model"]["source"] = "modelscope"
    elif old:
        config["model"]["source"] = old.group(1)
    path.write_text(to_yaml(config), encoding="utf-8")


def _model_source(ctx: Ctx) -> str:
    m = re.search(r"^\s+source:\s*(\S+)", (ctx.layout.data_mineru / "config.yaml").read_text(encoding="utf-8"), re.M)
    return m.group(1) if m else ""


def _use_modelscope(ctx: Ctx) -> None:
    path = ctx.layout.data_mineru / "config.yaml"
    text = re.sub(r"^(\s+source:\s*)\S+", r"\g<1>modelscope", path.read_text(encoding="utf-8"), count=1, flags=re.M)
    path.write_text(text, encoding="utf-8")
    ctx.state["model_source"] = "modelscope"


def step_models(ctx: Ctx) -> None:
    kit, tier = ctx.layout.exe("mineru-kit"), ctx.recipe["tier"]
    fix = ("Check the internet connection and run the install command again; finished files are kept. The models come "
           "from Hugging Face (huggingface.co) or ModelScope (modelscope.cn): a work network must allow one of them.")
    try:
        run(ctx, [kit, "models", "download", "--tier", tier], "Downloading the models", fix)
    except StepError:
        if _model_source(ctx) != "huggingface":
            raise
        # Blocked, cut off or throttled: the same files come from ModelScope, MinerU's second official source.
        say("      Hugging Face failed; downloading from ModelScope (modelscope.cn) instead")
        _use_modelscope(ctx)
        run(ctx, [kit, "models", "download", "--tier", tier], "Downloading the models from ModelScope", fix)
    run(ctx, [kit, "models", "verify", "--tier", tier], "Checking the downloaded models", fix)


def step_hardware(ctx: Ctx) -> None:
    out = run(ctx, [ctx.layout.exe("mineru-kit"), "hardware", "detect", "--json"], "Asking MinerU what this machine can run")
    detect = json.loads(out[out.index("{"):])
    tier, engine = ctx.recipe["tier"], ctx.recipe["mineru_config"]["model"]["vlm"]["engine"]
    if tier not in detect.get("pdf_image_tiers", []) or detect.get("vlm_engine") != engine:
        raise StepError(f"MinerU reports it can't run the {tier} tier with {engine} here "
                        f"(it offers {detect.get('pdf_image_tiers')} with {detect.get('vlm_engine')}).",
                        _plat().DRIVER_FIX)
    say(f"      MinerU allows the {tier} tier with {engine} on {detect.get('device', '?')}")


def step_smoke(ctx: Ctx) -> None:
    out = ctx.layout.logs / "smoke-test.md"
    out.unlink(missing_ok=True)
    run(ctx, [ctx.layout.exe("mineru-kit"), "parse", ctx.layout.app / "tests" / "smoke.pdf", "-o", out,
              "--tier", ctx.recipe["tier"]], "Converting the test document", _plat().DRIVER_FIX)
    if not out.exists():
        raise StepError("The test conversion finished but wrote no result.", _plat().DRIVER_FIX)
    check_smoke_output(out.read_text(encoding="utf-8", errors="replace"))
    say("      The test document came out right")


def step_shims(ctx: Ctx) -> None:
    _plat().write_shims(ctx.layout, ctx.state.get("gpu_index"))


@dataclass
class Step:
    id: str
    title: str
    fn: Callable[[Ctx], None]


STEPS = [
    Step("packages", "Installing MinerU and its libraries (exact versions tested together; the largest download)",
         step_packages),
    Step("verify", "Checking that the GPU engine works", step_verify),
    Step("config", "Writing MinerU's settings for this setup", step_config),
    Step("models", "Downloading the MinerU2.5-Pro model and the layout models", step_models),
    Step("hardware", "Asking MinerU to confirm the quality tier on this machine", step_hardware),
    Step("smoke", "Converting a 2-page test document on the GPU", step_smoke),
    Step("shims", "Adding the mineru-kit and mineru-local commands", step_shims),
]


def run_install(layout: Layout, recipe: dict, log: Path, steps: list[Step] = STEPS) -> int:
    state = load_state(layout)
    ctx = Ctx(layout, recipe, state, Path(log))
    say("")
    say("Installing")
    for n, step in enumerate(steps, 1):
        prefix = f"  [{n}/{len(steps)}]"
        if step.id in state["done"]:
            say(f"{prefix} {step.title}: already done")
            continue
        say(f"{prefix} {step.title}")
        started = time.monotonic()
        try:
            step.fn(ctx)
        except StepError as e:
            _report_failure(step, str(e), e.fix, log)
            return 1
        except Exception:  # an unexpected failure still gets a readable report; the details go in the log
            with open(log, "a", encoding="utf-8") as f:
                f.write(traceback.format_exc())
            _report_failure(step, f"Unexpected error: {sys.exc_info()[1]}", "", log)
            return 1
        state["done"].append(step.id)
        save_state(layout, state)
        took = int(time.monotonic() - started)
        if took >= 60:
            say(f"      done in {took // 60} min {took % 60} s")
    return 0


def _report_failure(step: Step, message: str, fix: str, log: Path) -> None:
    say("")
    say(f"  This step failed: {step.title}")
    for line in message.splitlines():
        say(f"    {line}")
    if fix:
        say(f"  What to do: {fix}")
    say(f"  Full log: {log}")
