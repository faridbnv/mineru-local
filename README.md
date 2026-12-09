<div align="center">

# mineru-local

**Turn PDFs into clean Markdown on your own GPU.**<br>
One command checks your Windows PC or Apple Silicon Mac, then sets up [MinerU](https://github.com/opendatalab/MinerU)
with the [MinerU2.5-Pro](https://huggingface.co/opendatalab/MinerU2.5-Pro-2605-1.2B) model, tuned to your hardware.

[![Release](https://img.shields.io/github/v/release/faridbnv/mineru-local)](https://github.com/faridbnv/mineru-local/releases)
[![CI](https://github.com/faridbnv/mineru-local/actions/workflows/ci.yml/badge.svg)](https://github.com/faridbnv/mineru-local/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
![Windows 10 | 11](https://img.shields.io/badge/Windows-10%20%7C%2011-0078D4)
![macOS 14+ Apple Silicon](https://img.shields.io/badge/macOS-14%2B%20Apple%20Silicon-000000)

</div>

MinerU reads books, papers and scans and writes them out as Markdown: equations as LaTeX, tables as HTML, in the
right reading order. Everything runs on your machine; no document leaves it.

> [!NOTE]
> This is an unofficial installer. It is not affiliated with OpenDataLab or the MinerU project. It downloads MinerU,
> PyTorch and the models from their official sources.

## Install

### Windows

Open **PowerShell** (no administrator rights needed) and paste:

```powershell
powershell -ExecutionPolicy ByPass -c "irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1 | iex"
```

### macOS (Apple Silicon)

Open **Terminal** (no administrator rights, Homebrew or Xcode needed) and paste:

```bash
curl -fsSL https://github.com/faridbnv/mineru-local/releases/latest/download/install.sh | bash
```

The installer:

1. **Checks your machine first.** If it can't run the model, it says exactly why and what you can do, and stops before
   anything large is downloaded.
2. **Picks the setup that fits your GPU and memory** (see [What you need](#what-you-need)) and tells you which one and
   why.
3. **Shows what it will do** (folder, download size, disk use) and waits for you to press Enter.
4. **Installs everything into one folder**, downloads the models, and converts a test document on your GPU to prove
   it works.

It takes 5 to 40 minutes, mostly downloading. If anything stops it, run the same command again: it continues where
it stopped.

<details>
<summary>What the check looks like</summary>

```text
Checking this PC
  [OK  ] Windows: Windows 11 Home, 64-bit (build 26300)
  [OK  ] Memory: 16 GB RAM
  [OK  ] GPU: NVIDIA GeForce RTX 3070 Ti Laptop GPU, 8 GB, compute capability 8.6
  [OK  ] NVIDIA driver: supports CUDA 13.5 (needs 12.6 or newer)
  [OK  ] Disk: 251 GB free on C:\ (needs 15 GB)
  [OK  ] Install folder: C:\Users\you\AppData\Local\Programs\mineru-local

Setup for this PC: windows-nvidia
  MinerU2.5-Pro in full precision on LMDeploy (CUDA)
  The fastest setup. For NVIDIA GTX 16, RTX 20/30/40 and similar cards with 8 GB or more.
```

And when a PC can't run it:

```text
  [FAIL] Memory: 6 GB RAM, needs at least 8 GB
         MinerU holds the page images, the layout models and the reading model in memory
         at the same time. With less RAM it can't load them.
         There is no setting that works around this on this PC.

This PC can't run MinerU2.5-Pro with this installer yet (1 problem(s) above). Nothing was installed.
```

</details>

### Choose the folder, or other options

By default everything goes into `%LOCALAPPDATA%\Programs\mineru-local` on Windows or
`~/Library/Application Support/mineru-local` on macOS. To put it somewhere else, for example on a drive with more
space, type another folder at the confirmation prompt, or pass options:

**Windows:**
```powershell
& ([scriptblock]::Create((irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1))) -Dir D:\mineru-local
```

**macOS:**
```bash
curl -fsSL https://github.com/faridbnv/mineru-local/releases/latest/download/install.sh | bash -s -- --dir ~/mineru-local
```

| Windows option | macOS option | What it does |
|---|---|---|
| `-Dir <folder>` | `--dir <folder>` | Install here. The `MINERU_LOCAL_DIR` environment variable does the same. |
| `-CheckOnly` | `--check-only` | Only check this machine and show which setup it would get. Downloads nothing. |
| `-Recipe <setup>` | `--recipe <setup>` | Use this setup instead of the automatic choice, if the machine meets its requirements. |
| `-Yes` | `--yes` | Don't ask for confirmation. |
| `-NoPath` | `--no-path` | Don't add the commands to your PATH. |
| `-NoShortcut` | `--no-shortcut` | Don't add the "MinerU Local" launcher (Start Menu on Windows, `~/Applications` on macOS). |

## What you need

- **Windows:** Windows 10 (version 1809 or later) or Windows 11, 64-bit (x64), with a GPU from the table below and a
  current driver.
- **macOS:** macOS 14 (Sonoma) or later on **Apple Silicon** (M1, M2, M3, M4 or newer) with at least 8 GB unified
  memory.
- Free disk space (6 to 15 GB depending on setup) and an internet connection for the install. The models come from
  Hugging Face; where it is blocked or fails, the installer gets the same files from ModelScope (modelscope.cn), the
  second official source for MinerU's models.
- No administrator rights, no Homebrew, and no Python: the installer brings its own.

The installer chooses the first setup for your OS that your machine qualifies for:

| Setup | OS | For | How it runs the model | Status |
|---|---|---|---|---|
| `windows-nvidia` | Windows | NVIDIA GTX 16, RTX 20, 30 and 40 series, and workstation cards of those generations, with **8 GB or more** of video memory, and **16 GB RAM** | Full 16-bit model on LMDeploy (CUDA), small models on PyTorch CUDA. Fastest. | Tested |
| `windows-nvidia-blackwell` | Windows | NVIDIA RTX 50 series with 8 GB or more, and 16 GB RAM | Same, with the PyTorch build for Blackwell | Expected to work |
| `windows-gpu` | Windows | Any other recent GPU: AMD Radeon, Intel Arc, Intel or AMD integrated graphics, NVIDIA cards under 8 GB, or any PC with 8 to 15 GB RAM | 8-bit copy of the same model on llama.cpp with Vulkan. Slower. | Expected to work |
| `macos-mlx` | macOS | Apple Silicon (M1 or newer) with **16 GB or more** of unified memory, macOS 14+ | Full 16-bit model on Apple MLX (Metal), small models on PyTorch MPS. | Tested (M4 24 GB) |
| `macos-metal` | macOS | Apple Silicon (M1 or newer) with **8 to 15 GB** of unified memory (or any Apple Silicon Mac via `--recipe macos-metal`), macOS 14+ | 8-bit copy of the same model on llama.cpp (Metal), small models on PyTorch MPS. Smaller disk and memory footprint. | Tested (M4 24 GB) |

PCs without a GPU, Windows on ARM, Intel Macs, and machines with less than 8 GB of memory are refused, with the reason.
If a problem can be fixed—such as an old NVIDIA driver, macOS older than 14, or Terminal running under Rosetta 2—the
installer tells you how instead of choosing a slower setup.

"Expected to work" means it follows MinerU's own hardware support and runs on the tested machine, but hasn't been
tried on that hardware yet. [Reports](https://github.com/faridbnv/mineru-local/issues) are very welcome.

## Use it

### The window

Open **MinerU Local** from the Start Menu (Windows) or Applications / Spotlight (macOS). Choose a document or a folder,
where to save, the quality, and press **Run**. Every option has a one-line explanation next to it.

<p align="center"><img src="docs/images/window.png" alt="The MinerU Local window: input, output folder, quality and Run" width="600"></p>

### The command line

Open a **new** terminal after installing, then use MinerU's own command, `mineru-kit`:

```powershell
# One book
mineru-kit parse "D:\Books\book.pdf" -o "D:\OCR\book.md"

# A long book in parts, so a crash loses one part, not the whole book
mineru-kit parse "D:\Books\book.pdf" -o "D:\OCR\book_p0001-0200.md" -p 1-200
mineru-kit parse "D:\Books\book.pdf" -o "D:\OCR\book_p0201-0400.md" -p 201-400

# Every document in a folder
mineru-kit parse "D:\Books" -o "D:\OCR"
```

The default quality tier is `standard`. Rerun pages that come out wrong with `--tier advanced`; for scans, add
`--ocr-mode ocr`. See [docs/usage.md](docs/usage.md) for tiers, options and tips for long runs.

### Looking after the install

| Command | What it does |
|---|---|
| `mineru-local doctor` | Checks the machine and the install again and says what is wrong, if anything. |
| `mineru-local test` | Converts a 2-page test document on the GPU. |
| `mineru-local version` | Shows the setup, GPU and versions. |
| `mineru-local ui` | Opens the window. |
| `mineru-local update` | Updates to the latest release (models and settings are kept). Use `--check` / `-Check` to only check, or `--force` / `-Force` to repair/reinstall. (`upgrade` is an alias.) |
| `mineru-local uninstall` | Removes everything (see below). |

## What gets installed, and where

Everything lives in the install folder:

```text
mineru-local\
  app\        this installer, the setups (recipes) and the mineru-local tools
  python\     a private copy of Python 3.12
  venv\       MinerU and its libraries
  data\       MinerU's settings and the models (about 3 GB)
  bin\        mineru-kit and mineru-local commands
  logs\       a log of every install, test and check
```

Outside the folder it changes two things, and only with your OK at the prompt: it adds `bin` to **your** PATH (User
PATH on Windows; `~/.zprofile` / `~/.zshrc` on macOS), and it adds a **MinerU Local** launcher (Start Menu shortcut on
Windows; `~/Applications/MinerU Local.app` on macOS). `mineru-local uninstall` removes the folder (models included),
the PATH entry and the launcher.

Versions are pinned: every package, down to the last dependency, is the exact version tested together, so installing
next month gives the same result as today.

## Troubleshooting

The installer explains every problem it finds. For more, including what to do when a step fails, see
[docs/troubleshooting.md](docs/troubleshooting.md). Common ones:

| Symptom | What to do |
|---|---|
| `mineru-kit` is not recognized | Open a new terminal: the PATH change only reaches terminals opened after the install. |
| "NVIDIA driver: supports CUDA 12.x, needs 12.6 or newer" | Update the driver from [nvidia.com/drivers](https://www.nvidia.com/Download/index.aspx), restart, run the install command again. |
| A download failed or timed out | Run the install command again. Finished downloads are kept. |
| CUDA out-of-memory during a job | Close games, browsers with video and other AI tools; they share the GPU's memory. |
| Running scripts is disabled | Use the install command exactly as shown: it starts PowerShell with `-ExecutionPolicy ByPass` for this one run. |

## How it works

`install.ps1` (Windows) and `install.sh` (macOS) collect facts about the machine using built-in OS tools, compare them
with the [recipes](recipes) (one JSON file per setup: requirements, pinned versions, MinerU settings), and refuse or
pick one. They then fetch [uv](https://github.com/astral-sh/uv), a private Python, and hand over to a shared,
stdlib-only Python package (`mineru_local`) that installs the pinned packages, checks the GPU engine, writes MinerU's
settings, downloads the models and runs the test. A new MinerU version, model or kind of hardware is a new recipe, not
a new installer. The design is in [docs/design.md](docs/design.md); [CONTRIBUTING.md](CONTRIBUTING.md) explains how to
add a recipe.

## License and credits

The installer and tools in this repository are under the [MIT license](LICENSE).

They install software under its own licenses: [MinerU](https://github.com/opendatalab/MinerU) under the MinerU Open
Source License (Apache 2.0 with additional terms), the [MinerU2.5-Pro model](https://huggingface.co/opendatalab/MinerU2.5-Pro-2605-1.2B)
under Apache 2.0, and PyTorch, LMDeploy, MLX, llama.cpp and uv under theirs. All credit for the document parsing goes to
the [MinerU team](https://github.com/opendatalab/MinerU).
