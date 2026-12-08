# Contributing

Thanks for helping. Hardware reports are the most useful contribution: if you installed on a GPU the README lists as
"Expected to work", please [open an issue](https://github.com/faridbnv/mineru-local/issues) with the output of
`mineru-local version` and whether `mineru-local test` passed.

## How the code is laid out

| Path | What it is |
|---|---|
| `install.ps1` | The Windows installer: hardware facts, checks, setup choice, download of uv and Python, hand-off, and Windows integration (PATH, Start Menu shortcut, upgrade, uninstall). Windows PowerShell 5.1 syntax, ASCII only. |
| `install.sh` | The macOS installer: same checks and flow for Apple Silicon Macs, using only built-in tools (`/bin/bash` 3.2, `plutil`, `sysctl`, `sw_vers`, `curl`, `shasum`) plus macOS integration (shell PATH, `~/Applications/MinerU Local.app`, upgrade, uninstall). |
| `recipes/*.json` | One file per setup: `platform.os`, requirements, pinned versions, MinerU settings. |
| `recipes/*.lock` | The full pinned package list of each setup. |
| `mineru_local/core.py` | Install steps, environment checks, folder layout. Standard library only: it runs before MinerU is installed. |
| `mineru_local/__main__.py` | The `mineru-local` command. |
| `mineru_local/plat.py` | OS dispatcher re-exporting `platform_windows` or `platform_macos`. |
| `mineru_local/platform_windows.py` | Windows shims, process-tree kill, open folder, CLI/UI constants. |
| `mineru_local/platform_macos.py` | macOS POSIX shims, process-group kill, Finder open, `.app` launch, CLI/UI constants. |
| `mineru_local/ui.pyw` | The Tk window (cross-platform via `plat`). |
| `docs/design.md` | Why it is built this way. Read it before larger changes. |

## Running the tests

**Windows:**
```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_install.ps1   # checks and setup choice
python -m unittest discover -s tests                                         # Python 3.11 or newer
```

**macOS:**
```bash
/bin/bash tests/test_install.sh          # checks, setup choice, PATH and .app helpers (stock bash 3.2)
python3 -m unittest discover -s tests    # Python 3.11 or newer (includes macOS shim & process-group tests)
```

Without a Python on your PATH: `uv run --python 3.12 python -m unittest discover -s tests`.

To try the installer from a checkout, run it directly: it uses the checkout's files instead of a release.

```powershell
# Windows
.\install.ps1 -CheckOnly
.\install.ps1 -Dir C:\temp\mineru-test
```

```bash
# macOS
/bin/bash install.sh --check-only
/bin/bash install.sh --dir "/tmp/mineru test"
```

## Recipes

A recipe is the complete description of one setup. The installer tries recipes in `order` and picks the first whose
hardware requirements the PC meets.

| Key | Meaning |
|---|---|
| `id`, `version` | Name, and the version of this recipe (`YYYY.MM.N`). Bump the version on any change. |
| `order` | Preference: lower is tried first. |
| `title`, `summary` | What the user sees when this setup is chosen. |
| `tested` | `true` only after the release checklist below passed on real hardware for this setup. |
| `requires.windows_build` | Windows only: minimum Windows build. |
| `requires.macos_major` | macOS only: minimum macOS major version (e.g. `14` for Sonoma). |
| `requires.gpu_vendor` | GPU makers this setup accepts: `nvidia`, `amd`, `intel`. |
| `requires.compute_capability` | NVIDIA only: the exact list of compute capabilities the engine has GPU code for. |
| `requires.vram_gib`, `requires.ram_gib` | Minimums in GiB. Use 7.5 for "8 GB" and 15 for "16 GB": that is what such hardware reports. |
| `requires.nvidia_driver_cuda` | The CUDA version the driver must support. A fixable requirement: failing it refuses the PC with a fix instead of moving it to another recipe. |
| `requires.vulkan` | Needs `vulkan-1.dll`. Also fixable. |
| `requires.disk_gb` | Free space needed during the install. |
| `python` | Exact Python version. |
| `lock`, `lock_inputs` | The lock file, and the top-level pins it was compiled from. |
| `indexes` | Package indexes; the first is the main one. |
| `hosts` | Sites the install downloads from; all must be reachable, checked before installing. |
| `model_hosts` | Where the models come from, in order of preference: `huggingface.co`, then `modelscope.cn`. One must be reachable; the first that is becomes MinerU's `model.source`, and a failed Hugging Face download switches to ModelScope. |
| `mineru_config` | Written to MinerU's `config.yaml`. |
| `tier` | The quality tier whose models are downloaded and tested. |
| `verify` | Environment checks to run after installing: names of functions in `core.VERIFY`. |
| `download_gb`, `download_note`, `installed_gb` | Shown in the summary before installing. |

**Hardware decides the recipe; fixable things refuse.** Requirements about the hardware itself (GPU maker and
generation, video memory, RAM) move a PC to the next recipe. Requirements the user can fix (driver, Vulkan runtime,
disk space) never do: the PC is refused with the fix, so nobody gets a slower setup because of an old driver.

### Adding or updating a recipe

1. Write or edit the JSON. Bump `version`.
2. Compile the lock from `lock_inputs`:

   **Windows:**
   ```powershell
   uv pip compile requirements.in --python-version 3.12.16 --python-platform x86_64-pc-windows-msvc `
     --index-url https://pypi.org/simple --extra-index-url <second index, if any> `
     --index-strategy unsafe-best-match --no-header --no-annotate -o recipes\<id>.lock
   ```

   **macOS (run on an Apple Silicon Mac with macOS 14+):**
   ```bash
   uv pip compile requirements.in --python 3.12.16 \
     --index-url https://pypi.org/simple --no-header --no-annotate -o recipes/<id>.lock
   ```
   *(Omit `--python-platform` on macOS 14+ so `uv` uses the host `macosx_14_0_arm64`+ wheel tags required by `docvortex` and `mineru-llama-cpp`.)*

   where `requirements.in` holds the `lock_inputs`, one per line.
3. If it needs a new environment check, add a function to `core.VERIFY` and name it in `verify`.
4. If it needs a new kind of requirement, add it to `install.ps1` (Windows) or `install.sh` (macOS), with a test in
   `tests/test_install.ps1` or `tests/test_install.sh`.
5. Run the release checklist for that recipe.
6. Add a CHANGELOG entry.

## Release checklist

On a real machine with a supported GPU (Windows and/or Apple Silicon Mac), from a checkout:

- [ ] `tests/test_install.ps1` (Windows) or `/bin/bash tests/test_install.sh` (macOS) and the Python tests pass.
- [ ] `.\install.ps1 -CheckOnly` / `/bin/bash install.sh --check-only` names the expected setup.
- [ ] A fresh install into a folder whose path has a space ends with "MinerU is installed and passed its test".
- [ ] Each other recipe this machine can run (`-Recipe` / `--recipe`) into its own fresh folder.
- [ ] Stop an install mid-way and run it again: it continues from where it stopped and keeps saved options.
- [ ] In a new terminal: `mineru-local doctor`, `mineru-local test`, `mineru-local version`.
- [ ] The Start Menu shortcut (Windows) or `~/Applications/MinerU Local.app` (macOS) opens the window, and it converts `app/tests/smoke.pdf`.
- [ ] `mineru-local uninstall`: the folder, PATH entry and launcher are gone.

Then tag and push: `git tag v<version>` and `git push origin v<version>`. The release workflow runs both Windows and
macOS tests, builds `mineru-local-app.zip`, stamps its version and checksum into `install.ps1` and `install.sh`, and
publishes all release assets. Last, run the README's one-line install once against the new release.
