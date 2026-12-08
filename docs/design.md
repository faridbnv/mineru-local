# mineru-local: design

Status: draft for approval · 2026-12-04

## Intent

Anyone with a Windows PC that can run the MinerU2.5-Pro model on a GPU gets MinerU running locally with one pasted command. The command:

1. checks the machine first. If the machine can't run the model on a GPU, it refuses and explains exactly why and what to do;
2. picks the setup that fits this machine's GPU and memory (the recipe), and says which one it picked and why;
3. installs everything into one folder, downloads the models, and proves the setup works with a GPU test;
4. leaves a desktop UI and a command line ready to use.

The reference setup is the one already proven on the author's laptop (c:\temp\MinerU_OCR): MinerU 4.3.0, `mineru[full]`, MinerU2.5-Pro-2605-1.2B on LMDeploy, PyTorch 2.12.1+cu126, Python 3.12, tier `standard`.

## Goals

- One-line install from the README, no clone, no Python needed beforehand, no admin rights.
- Support every GPU that MinerU officially supports for MinerU2.5-Pro on Windows. The settings (engine, PyTorch build, model format) adapt to the hardware that was detected.
- Pre-flight checks run before anything large is downloaded. Every failed check is reported together, each with what was found, why it matters and how to fix it. Then the installer stops.
- **No fallback after the fact.** The recipe is chosen once, up front, from the hardware. If the chosen setup then fails to install or to pass the test, the installer reports the failure. It never switches to another setup on its own.
- Everything in one folder. Sensible default, changeable with `-Dir`, the `MINERU_LOCAL_DIR` variable, or at the confirmation prompt.
- Two ways to use it: the existing Tk UI (Start Menu shortcut) and the command line (`mineru-kit` on PATH, already pointed at the folder's models).
- A management command, `mineru-local`: `doctor`, `test`, `upgrade`, `uninstall`, `ui`, `version`.
- Clear explanations everywhere: the installer's output, the README and the docs.
- Built so that macOS (Apple Silicon, llama.cpp on Metal) and later MinerU versions or models are additions, not rewrites.

## Non-goals

- macOS now. The structure allows it (see "Adding macOS").
- CPU-only machines and ARM Windows. They are refused with an explanation. MinerU can run on a CPU, but a book would take far too long, and this tool is for GPU setups.
- The PaddleOCR-VL fallback in WSL2.
- Redistributing MinerU, PyTorch or the models. All are downloaded from their official sources.
- An installer `.exe` or MSI.

## Anti-goals (it has failed, even if it works, if...)

- it downloads gigabytes and then finds out that the machine can't run the setup;
- it quietly gives a weaker setup to a machine that only needed a driver update;
- an error leaves the user with a stack trace and no next step;
- it changes things outside its folder without saying so (the only outside changes are the user PATH entry and the Start Menu shortcut, both listed in the summary and both removed by `uninstall`);
- the same command installs different dependency versions next month (dependencies drift);
- it needs admin rights.

## Approaches considered

| | Approach | Trade-off | Verdict |
|---|---|---|---|
| A | Native starter script (`install.ps1`, later `install.sh`) does the pre-flight checks, the recipe choice and bootstrapping. A shared, stdlib-only Python core does install, config, models, test and management. Per-hardware recipe files (JSON) hold versions, requirements and settings. | The checks are written once per OS, but they are OS-specific anyway. Everything after the checks is shared. | **Chosen** |
| B | Everything in PowerShell. | Fastest for Windows only. The Mac would need a bash rewrite of everything, and every upgrade would be made twice. | Rejected |
| C | A pip/pipx package. | It needs Python first, so it doesn't solve the bootstrap. | Rejected |

You also asked that nobody has to clone the repo first. So the entry point is a release file fetched with `irm … | iex`, the pattern uv, Bun, Deno, Scoop and Ollama use.

## What MinerU2.5-Pro supports on Windows (researched 2026-12-04)

Sources: the MinerU README, `docs/en/usage/tiers.md`, `docs/en/quick_start/extension_modules.md` and `docs/en/faq/index.md` in opendatalab/MinerU (master), plus inspection of the installed packages on the reference machine.

**What the MinerU docs say:**
- `mineru[full]` (LMDeploy, 16-bit model) needs "a Volta-or-newer NVIDIA GPU with at least 8 GB available VRAM" and "at least 16 GB total memory". On Windows it requires `lmdeploy>=0.17,<0.19` and `torch>=2.7,<3`. LMDeploy 0.18 itself requires `torch<=2.12.1`.
- The base `mineru` package "already supports GPU acceleration on mainstream NVIDIA, AMD, and Intel GPUs on Windows, discrete and integrated". It uses ONNX (DirectML) for the small models and llama.cpp for MinerU2.5-Pro, with an 8-bit GGUF copy of the same model. In the README's table, the standard tier on ONNX + llama.cpp needs 8 GB RAM.
- ONNX uses a discrete GPU only if it has at least 6 GB, and otherwise runs the small models on the CPU. MinerU decides this itself at run time.

**What I found on the reference machine:**
- The LMDeploy 0.18.0 Windows TurboMind binary contains GPU kernels for sm_70, 75, 80, 86, 89 and 120: Volta, Turing, Ampere, Ada and consumer Blackwell (RTX 50). It has none for sm_90 (Hopper) or sm_100 (datacenter Blackwell).
- On GPUs without bfloat16 (Volta, Turing), TurboMind's `_resolve_dtype` switches to float16 by itself.
- PyTorch 2.12.1+cu126 has kernels for sm_50 to sm_90, so no Blackwell. PyTorch 2.12.1 has no cu128 Windows wheel.
- The newest PyTorch with a cu128 Windows wheel is 2.11.0, with torchvision 0.26.0. That build includes Blackwell and is inside LMDeploy's range. cu130 wheels exist, but LMDeploy on Windows needs CUDA 12 libraries.
- MinerU's llama.cpp on Windows runs through Vulkan (`ggml-vulkan.dll` ships in `mineru_llama_cpp`). It needs a GPU driver that provides `vulkan-1.dll`.
- The CUDA Toolkit is **not** needed: TurboMind works with `CUDA_PATH` unset, because PyTorch bundles `cudart64_12`.

## Recipes: settings that adapt to the hardware

The installer tries the recipes in order and takes the first one whose hardware requirements this PC meets. For each recipe it skips, it says why ("your GPU has 6 GB; the faster LMDeploy setup needs 8 GB").

| # | Recipe | Chosen when | Setup | Download / disk |
|---|---|---|---|---|
| 1 | `windows-nvidia` | NVIDIA, compute capability 7.0 / 7.5 / 8.0 / 8.6 / 8.9 (GTX 16, RTX 20/30/40, Titan V, T4, A-series), at least 7.5 GiB VRAM, at least 15 GiB RAM | `mineru[full]`, PyTorch 2.12.1+cu126, LMDeploy with the 16-bit model, small models on Torch. **Tested** (reference machine). | ~6 GB / ~9 GB |
| 2 | `windows-nvidia-blackwell` | NVIDIA, compute capability 12.0 (RTX 50 series), at least 7.5 GiB VRAM, at least 15 GiB RAM | Same as 1, but with PyTorch 2.11.0+cu128 and torchvision 0.26.0. Untested on a Blackwell card; tested to run on the reference card. | ~6 GB / ~9 GB |
| 3 | `windows-gpu` | Any other GPU with a Vulkan driver: AMD, Intel Arc, Intel/AMD integrated graphics, NVIDIA with less than 8 GB, Hopper and datacenter Blackwell, or any NVIDIA on a PC with 8 to 15 GB RAM. At least 7.5 GiB RAM. | Base `mineru`, llama.cpp on Vulkan with the 8-bit model, small models on ONNX/DirectML (on the GPU if it has 6 GB or more, otherwise the CPU, as MinerU decides). Slower than 1 and 2, and the same model. | ~2.5 GB / ~4 GB |
| – | none | No GPU with a Vulkan driver, or less than 7.5 GiB RAM | Refused. | – |

**Rule: adapt to hardware, but don't route around something the user can fix.** Hardware facts decide the recipe: GPU vendor and generation, VRAM, RAM. Things the user can fix don't lower the recipe; they make the installer refuse with the fix:
- an NVIDIA card that qualifies for 1 or 2 but whose driver is too old (needs CUDA 12.6 for 1, 12.8 for 2) is refused with "update your driver", not given recipe 3;
- the same goes for a missing Vulkan runtime when recipe 3 is the match.

`-Recipe <id>` forces a recipe, if this PC meets its requirements. It is for testing and for users who want a specific setup. The README lists the recipes in plain words.

**More than one GPU:** each GPU is evaluated, and the best recipe across all GPUs wins. Ties go to the GPU with the most VRAM. The chosen GPU's index is stored in `state.json`. For NVIDIA recipes, the shims and the UI set `CUDA_VISIBLE_DEVICES` to it. For recipe 3, MinerU's own device choice applies (it prefers discrete GPUs).

## User experience

### README install

```powershell
powershell -ExecutionPolicy ByPass -c "irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1 | iex"
```

Options are passed through a script block (the documented pattern of the projects above):

```powershell
& ([scriptblock]::Create((irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1))) -Dir D:\mineru-local
```

| Option | Meaning |
|---|---|
| `-Dir <path>` | Install folder. The `MINERU_LOCAL_DIR` environment variable does the same. |
| `-CheckOnly` | Run the pre-flight checks, show which recipe would be used, and exit. Downloads nothing. |
| `-Recipe <id>` | Use this recipe instead of the automatic choice, if the PC meets its requirements. |
| `-Yes` | Don't ask for confirmation (for scripted installs). |
| `-NoShortcut`, `-NoPath` | Skip the Start Menu shortcut or the PATH entry. |
| `-Source <folder or zip>` | Install from a local copy of the repo instead of the GitHub release. For development, for CI, and for testing before a release exists. |

### Default folder

`%LOCALAPPDATA%\Programs\mineru-local`. This is the per-user program folder VS Code, Ollama and the python.org installer use. It needs no admin rights. If the drive is short of space, the disk check names this folder and tells the user how to choose another drive.

### Installer output (shape)

```
MinerU Local installer 0.1.0
Sets up MinerU 4.3.0 with the MinerU2.5-Pro document model on your GPU.

Checking this PC
  [ OK ] Windows 11, 64-bit (build 26300)
  [ OK ] Memory: 16 GB RAM
  [ OK ] Disk: 212 GB free on C:, needs 15 GB
  [ OK ] GPU: NVIDIA GeForce RTX 3070 Ti Laptop GPU, 8.0 GB, compute capability 8.6
  [ OK ] NVIDIA driver 621.47 (supports CUDA 13.0, needs 12.6 or newer)
  [WARN] Running on battery. Plug in the charger before long jobs.

Setup for this PC: windows-nvidia
  MinerU2.5-Pro in full 16-bit precision on LMDeploy (CUDA). The fastest setup.
```

A refusal looks like this:

```
Checking this PC
  [ OK ] Windows 11, 64-bit (build 22631)
  [FAIL] Memory: 6 GB RAM, needs at least 8 GB
         MinerU holds the page images, the layout models and the reading model
         in memory at the same time. With less RAM it can't load them.
         There is no setting that works around this on this PC.
  [ OK ] GPU: Intel(R) UHD Graphics (integrated)

This PC can't run MinerU2.5-Pro (1 problem above). Nothing was installed.
```

When every check passes, a summary and a prompt follow:

```
Ready to install
  Folder     C:\Users\you\AppData\Local\Programs\mineru-local
  Downloads  about 6 GB (PyTorch with CUDA 2.5 GB, models 3 GB, the rest 0.5 GB)
  Disk use   about 9 GB after install
  Also       adds the folder's bin to your PATH, adds "MinerU Local" to the Start Menu
  Time       15-40 minutes, mostly downloads

Press Enter to install here, type another folder, or N to cancel:
```

The installer then runs numbered steps, each with one line on what it does and why, e.g. `[3/7] Installing the CUDA build of PyTorch (replaces the CPU build MinerU brings; the GPU needs this one)`. At the end it prints a "what now" block: open the UI, the first CLI command, and where the logs are.

If a step fails, the installer names the step, shows the last lines of the log, gives the log path and a likely fix, and says that running the same command again resumes the install.

## Pre-flight checks (Windows)

All of them run, and all failures are reported together. The numbers come from the recipes, not from the script.

| Check | Fails when | Explanation and fix shown |
|---|---|---|
| OS | not Windows 10 1809+ / 11 | Upgrade Windows. |
| Architecture | not x64 (e.g. ARM laptops) | MinerU's GPU engines have no Windows ARM builds. Not fixable on this PC. |
| GPU | no GPU matches any recipe | Lists the GPUs found (`Win32_VideoController`, plus `nvidia-smi` for NVIDIA details) and, for each recipe, what it needs and what this PC has. |
| NVIDIA driver | the matched NVIDIA recipe needs a newer CUDA version than the driver supports, or an NVIDIA GPU is present but `nvidia-smi` is missing | Update the driver from nvidia.com/drivers (link). |
| Vulkan | recipe 3 matched and `vulkan-1.dll` is missing from System32 | Install the GPU vendor's current driver (AMD, Intel or NVIDIA links). |
| RAM | below the smallest recipe minimum (7.5 GiB) | See the refusal example above. Recipes 1 and 2 need 15 GiB (16 GB installed). |
| Disk | below the matched recipe's need on the target drive | Free space, or use `-Dir` on another drive. |
| Install path | non-ASCII characters (common in user names) | Some native libraries fail on such paths. Use `-Dir C:\mineru-local`. |
| Path length | Windows long paths off and the folder path is longer than 100 characters | The deepest installed file is 153 characters below the venv folder, and Windows' limit is 260. Use a shorter `-Dir`, or enable long paths (command given). |
| VC++ runtime | `msvcp140.dll` / `vcruntime140_1.dll` missing from System32 | PyTorch and ONNX Runtime need it. Link to the Microsoft VC++ redistributable. |
| Network | a host the recipe downloads from (pypi.org, download.pytorch.org, huggingface.co, github.com) is unreachable over HTTPS | Names the host. Mentions a proxy or firewall. |
| Folder | contains something other than a mineru-local install | Choose an empty or new folder. An existing install is upgraded or resumed, not refused. |
| Power (warning only) | on battery | Plug in for long jobs. |
| Free video memory (warning only, NVIDIA) | under 6 GiB free right now | Other programs are using the GPU. Close them before running jobs. |

VRAM is compared at 7.5 GiB, not 8, because cards sold as 8 GB report about 7.9 to 8.0 GiB. Integrated GPUs have no VRAM of their own; they share system RAM, so RAM is what's checked for them.

**Reference-machine sizes:** the venv is 5.2 GB, the models are 3.0 GB, Python is 0.1 GB, and the longest path inside the venv is 153 characters.

## What the docs claim as supported

- The README's recipe table marks each recipe as **Tested** (recipe 1, on an RTX 3070 Ti Laptop GPU) or **Expected to work, per MinerU's support matrix** (2 and 3). Reports are welcome.
- Recipe 3 is installed and tested on the reference machine with `-Recipe windows-gpu`; llama.cpp on Vulkan runs on the NVIDIA card too. Recipe 2 is tested the same way for install and run; only its Blackwell kernels can't be tested here.
- Acceptance before the first release is a full run of each recipe on the reference machine into fresh folders, separate from c:\temp\MinerU_OCR, which is not touched.

## Architecture

### Repository

```
install.ps1                    starter: parameters, checks, recipe choice, download, bootstrap, hand off
recipes/
  windows-nvidia.json          requirements, versions, MinerU config, tier, verifications, sizes
  windows-nvidia.lock          full pinned dependency list
  windows-nvidia-blackwell.json / .lock
  windows-gpu.json / .lock
mineru_local/                  Python core, stdlib only
  __main__.py                  CLI: install (internal), doctor, test, upgrade, uninstall, ui, version
  core.py                      install steps, state file, config writer, verify functions
  platform_windows.py          PATH entry, Start Menu shortcut, shims, process-tree kill
  ui.pyw                       the existing Tk UI, adapted to the folder layout
tests/
  smoke.pdf                    2 pages: an equation and a small table (the existing test.pdf)
  test_*.py                    unit tests for the core
  install.Tests.ps1            Pester tests for checks and recipe choice (fed with fake hardware)
docs/
  usage.md                     tiers, options, long jobs, pilot advice (from the setup doc)
  troubleshooting.md           one section per check and per install step failure
  design.md                    this document, kept as the architecture reference
.github/workflows/
  ci.yml                       lint (PSScriptAnalyzer), Pester, Python unit tests, refusal run
  release.yml                  on tag v*: build app zip + SHA256, stamp version and hash into install.ps1, publish release
README.md  LICENSE (MIT)  CHANGELOG.md
```

### Install folder

```
<dir>\
  app\          the release's files (install.ps1, recipes, mineru_local)
  python\       the uv-managed CPython 3.12.16
  venv\         the MinerU environment
  data\mineru\  MINERU_HOME: config.yaml and models
  data\hf\      HF_HOME
  bin\          uv.exe, mineru-kit.cmd, mineru-local.cmd   (on the user PATH)
  logs\         one log per install, upgrade or test
  state.json    app version, recipe id and version, chosen GPU, step progress, install date
```

`app` and `venv` can be replaced. `data` survives upgrades. The uv cache is put in `<dir>\cache` during the install and deleted at the end, which saves about 3 GB.

### Flow

1. **install.ps1**:
   - reads its embedded version and the release's app-zip SHA256;
   - downloads and verifies the app zip, which is under 1 MB and holds the recipes (or uses `-Source`);
   - collects the hardware facts once;
   - runs the checks, chooses the recipe, and exits with code 2 if the PC is refused;
   - shows the summary and the prompt;
   - downloads a pinned `uv.exe` (SHA256 checked);
   - runs `uv python install` with the recipe's Python into `python\`, then `uv venv venv`;
   - hands off: `venv\Scripts\python.exe -m mineru_local install --recipe <id>`.
2. **Core install steps**, each recorded in `state.json` so that a rerun skips the finished ones:
   1. install the lock file with uv (with the recipe's indexes), then `uv pip check`;
   2. run the recipe's `verify` functions, e.g. `torch_cuda` and `lmdeploy_turbomind` for the NVIDIA recipes, and `llama_cpp_vulkan` for `windows-gpu`;
   3. write `data\mineru\config.yaml` from the recipe;
   4. `mineru-kit models download` and `models verify` for the tier;
   5. `mineru-kit hardware detect --json` allows the tier;
   6. smoke test: parse `tests/smoke.pdf` on the tier and check the output contains the table and an equation;
   7. integrate: create the shims, the PATH entry and the shortcut; clean the uv cache; mark the install complete.
3. **Exit codes:** 0 installed; 1 a step failed (resumable); 2 the machine was refused; 3 the user cancelled.

### Recipe (sketch)

```json
{
  "id": "windows-nvidia",
  "version": "2026.12.0",
  "order": 1,
  "title": "MinerU2.5-Pro, full precision, on LMDeploy (CUDA)",
  "summary": "The fastest setup. Needs an NVIDIA GPU with 8 GB or more.",
  "tested": true,
  "platform": { "os": "windows", "arch": "x64" },
  "requires": {
    "windows_build": 17763,
    "gpu_vendor": "nvidia",
    "compute_capability": [7.0, 7.5, 8.0, 8.6, 8.9],
    "vram_gib": 7.5,
    "ram_gib": 15,
    "nvidia_driver_cuda": "12.6",
    "disk_gb": 15
  },
  "python": "3.12.16",
  "lock": "windows-nvidia.lock",
  "indexes": ["https://pypi.org/simple", "https://download.pytorch.org/whl/cu126"],
  "hosts": ["pypi.org", "download.pytorch.org", "huggingface.co", "github.com"],
  "mineru_config": { "model": { "source": "huggingface", "small_backend": "torch",
                                "vlm": { "engine": "lmdeploy" } } },
  "tier": "standard",
  "verify": ["torch_cuda", "lmdeploy_turbomind"],
  "download_gb": 6, "installed_gb": 9
}
```

`windows-gpu` differs in these fields:
- `requires`: `gpu_vendor: "any"`, `vulkan: true`, `ram_gib: 7.5`, and no VRAM or compute-capability keys;
- the lock and indexes are for the base `mineru` package from PyPI only;
- `mineru_config`: `vlm.engine: llama-cpp` and `small_backend: auto`;
- `verify`: `llama_cpp_vulkan`.

`verify` names functions in the core. A new engine adds a function and names it in its recipe. A new kind of requirement adds one check to `install.ps1` (and later to `install.sh`).

**Where the locks come from:**
- Each lock is generated with `uv pip compile` from the recipe's top-level pins, for example `mineru[full]==4.3.0`, `torch==2.12.1+cu126` and `torchvision==0.27.1+cu126`, against the recipe's indexes.
- Recipe 1's lock is checked against the reference install's `uv pip freeze`.
- Every lock is proven by a full test install.
- The Python version is pinned to the exact patch (3.12.16).
- Models are not pinned separately: `mineru-kit models download` has no revision option, and MinerU chooses its model repos per release, so the pinned `mineru` version fixes them.

### Upgrades

`mineru-local upgrade` runs the latest release's `install.ps1` on the existing folder:
1. The starter sees `state.json`, runs the checks, and chooses the recipe again. If the hardware changed, the recipe can change too; the summary says so.
2. It replaces `app\`.
3. The core then:
   - syncs the venv to the new lock: `uv pip sync` adds, changes and removes packages exactly;
   - rewrites the config;
   - downloads models only if the tier or engine changed;
   - runs the smoke test.

A new MinerU or model version is a new recipe version: a new lock from a tested install, plus a CHANGELOG entry. New hardware support is a new recipe file. If a future version needs a one-off data change, the core gets a migration keyed on the recipe version found in `state.json`. There are none now.

### macOS (Apple Silicon)

- `install.sh` implements the same pre-flight checks, recipe selection, resumable bootstrap, upgrade, and uninstall flow using only built-in macOS tools (`/bin/bash` 3.2, `/usr/bin/plutil`, `sysctl`, `sw_vers`, `pmset`, `df`, `curl`, `shasum`, `tar`, `unzip`)—no Homebrew, Xcode Command Line Tools, or pre-installed Python required.
- Explicit Rosetta 2 detection (`sysctl.proc_translated == 1`) refuses with the `arch -arm64` fix rather than misreporting an Apple Silicon Mac as Intel.
- Two Apple Silicon recipes (`platform.os == "macos"`), both using PyTorch MPS for small models (`small_backend: torch`):
  - `macos-mlx` (`order: 1`, 16 GB+ unified memory, macOS 14+): full 16-bit `MinerU2.5-Pro` on Apple MLX (`mlx-vlm==0.7.12`), ~5.0 GB installed.
  - `macos-metal` (`order: 2`, 8–15 GB unified memory, macOS 14+): 8-bit Q8_0 GGUF `MinerU2.5-Pro` on `llama.cpp` (Metal), ~3.4 GB installed.
- `mineru_local/plat.py` dispatches cleanly to `platform_windows.py` or `platform_macos.py`.
- `platform_macos.py` writes relative-root POSIX shims in `bin/`, kills full process groups (`start_new_session=True` + `os.killpg`), opens folders via `open`, and launches the per-user `~/Applications/MinerU Local.app` bundle (created without admin rights, ownership-checked on uninstall).
- Default install directory on macOS: `~/Library/Application Support/mineru-local`. PATH integration appends `<root>/bin` at the end of `$PATH` via an idempotent `# mineru-local` marker line in `~/.zprofile` and `~/.zshrc` so our private `uv` never shadows Homebrew's `uv`.

### CLI

- `mineru-kit …`: MinerU's own CLI, unchanged. The shim sets `MINERU_HOME`, `HF_HOME` and, for NVIDIA recipes, `CUDA_VISIBLE_DEVICES`, so no activation is needed.
- `mineru-local`:
  - `ui`: open the UI;
  - `doctor`: rerun the pre-flight checks and environment checks, and report;
  - `test`: the smoke test;
  - `upgrade`;
  - `uninstall`: removes the PATH entry, the shortcut and the whole folder, models included, after a confirmation that shows the size;
  - `version`: app, recipe, MinerU and PyTorch versions.

### UI changes

- Paths and environment come from the install layout and `state.json`.
- The settings file moves to `data\ui_settings.json`.
- The "8 GB GPU" tip is worded generally.
- OS-specific calls go through `platform_*`.
- The rest is unchanged.

## Testing

- **CI** (windows-latest, no GPU):
  - PSScriptAnalyzer;
  - Pester tests that feed made-up hardware into the checks and the recipe choice: RTX 3070 8 GB, RTX 5080, RTX 2060 6 GB, GTX 1080 (compute capability 6.1), AMD RX 7600, Intel iGPU with 16 GB RAM, an NVIDIA card with an old driver, 6 GB RAM, ARM, a non-ASCII path, and two GPUs;
  - Python unit tests: the recipe loader, the config writer, state and resume;
  - a real `install.ps1 -CheckOnly` run on the runner, which has no usable GPU. It must refuse with exit code 2 and explain why. This is an end-to-end test of the refusal path.
- **Release check on the reference machine** (a manual checklist in CONTRIBUTING):
  - each recipe into a fresh folder, with `-Recipe` for 2 and 3;
  - `-CheckOnly`;
  - a resume after killing the install mid-step;
  - `doctor` and `test`;
  - the UI parsing smoke.pdf;
  - `uninstall`.

## Publishing

In scope:
1. Create the public repo `faridbnv/mineru-local`, push, and add the CI and release workflows.
2. Before the first tag, test the full install of each recipe on the reference machine with `-Source`, into fresh folders.
3. Tag `v0.1.0`, which publishes the release.
4. Run the real one-liner from the README once against that release.

## Decisions that were my calls (please check)

- The name `mineru-local`, for both the repo and the management command. The README states it is unofficial and not affiliated with OpenDataLab.
- MIT license for the wrapper. The README explains that MinerU itself is under the MinerU Open Source License (Apache 2.0 with extra terms) and that the MinerU2.5-Pro weights are Apache 2.0.
- CPU-only machines are refused, though MinerU can run the model on a CPU, because a book would take far too long. If you want them included, it would be one more recipe.
- A driver that is too old makes the installer refuse with "update the driver" rather than choose the slower setup.
- Exact pins through lock files, rather than `>=4.0,<5`.
- The PATH entry and the Start Menu shortcut are on by default, with `-NoPath` and `-NoShortcut` to skip them.
- No "keep models" option on uninstall.
- The existing test.pdf (synthetic, 2 pages) ships as the smoke test.
- Your current folder c:\temp\MinerU_OCR is not touched.

## Left to the builder

- Exact wording of every explanation, within the shape above.
- Whether `uv pip sync` handles the `+cu126` / `+cu128` local versions cleanly across two indexes. If not, use `uv pip install -r lock` with `--index-strategy unsafe-best-match`.
- How `llama_cpp_vulkan` verifies that llama.cpp found the GPU (MinerU's `hardware info --json`, or the engine's device log).
- How the uninstaller deletes the folder it runs from (a detached `cmd` that waits, then removes it).
- The exact network probe (HEAD requests with a short timeout, respecting the system proxy).
