# Contributing

Thanks for helping. Hardware reports are the most useful contribution: if you installed on a GPU the README lists as
"Expected to work", please [open an issue](https://github.com/faridbnv/mineru-local/issues) with the output of
`mineru-local version` and whether `mineru-local test` passed.

## How the code is laid out

| Path | What it is |
|---|---|
| `install.ps1` | The installer: hardware facts, checks, setup choice, download of uv and Python, hand-off, and everything that changes Windows outside the folder (PATH, shortcut, upgrade, uninstall). Windows PowerShell 5.1 syntax, ASCII only. |
| `recipes/*.json` | One file per setup: requirements, pinned versions, MinerU settings. |
| `recipes/*.lock` | The full pinned package list of each setup. |
| `mineru_local/core.py` | Install steps, environment checks, folder layout. Standard library only: it runs before MinerU is installed. |
| `mineru_local/__main__.py` | The `mineru-local` command. |
| `mineru_local/platform_windows.py` | Command shims, process-tree kill, open folder. A future `platform_macos.py` provides the same functions. |
| `mineru_local/ui.pyw` | The Tk window. |
| `docs/design.md` | Why it is built this way. Read it before larger changes. |

## Running the tests

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File tests\test_install.ps1   # checks and setup choice
python -m unittest discover -s tests                                         # Python 3.11 or newer
```

Without a Python on your PATH: `uv run --python 3.12 python -m unittest discover -s tests`.

To try the installer from a checkout, run it directly: it uses the checkout's files instead of a release.

```powershell
.\install.ps1 -CheckOnly
.\install.ps1 -Dir C:\temp\mineru-test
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
| `requires.windows_build` | Minimum Windows build. |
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

   ```powershell
   uv pip compile requirements.in --python-version 3.12.16 --python-platform x86_64-pc-windows-msvc `
     --index-url https://pypi.org/simple --extra-index-url <second index, if any> `
     --index-strategy unsafe-best-match --no-header --no-annotate -o recipes\<id>.lock
   ```

   where `requirements.in` holds the `lock_inputs`, one per line.
3. If it needs a new environment check, add a function to `core.VERIFY` and name it in `verify`.
4. If it needs a new kind of requirement, add it to `Get-MismatchReason` (hardware) or `Test-Machine` (fixable) in
   `install.ps1`, with a test in `tests\test_install.ps1`.
5. Run the release checklist for that recipe.
6. Add a CHANGELOG entry.

## Release checklist

On a real machine with a supported GPU, from a checkout:

- [ ] `tests\test_install.ps1` and the Python tests pass.
- [ ] `.\install.ps1 -CheckOnly` names the expected setup.
- [ ] A fresh install into a folder whose path has a space: `.\install.ps1 -Dir "C:\temp\ml test" -Yes` ends with
      "MinerU is installed and passed its test".
- [ ] Each other recipe this machine can run: `-Recipe <id>` into its own fresh folder.
- [ ] Stop an install during "Installing MinerU and its libraries" (close the window), run it again: it continues.
- [ ] In a new terminal: `mineru-local doctor`, `mineru-local test`, `mineru-local version`.
- [ ] The Start Menu shortcut opens the window, and it converts `app\tests\smoke.pdf`.
- [ ] `mineru-local uninstall`: the folder, PATH entry and shortcut are gone.

Then tag and push: `git tag v<version>` and `git push origin v<version>`. The release workflow builds
`mineru-local-app.zip`, stamps its version and checksum into `install.ps1`, and publishes both. Last, run the README's
one-line install once against the new release.
