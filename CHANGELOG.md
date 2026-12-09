# Changelog

All notable changes to this project. Versions follow [Semantic Versioning](https://semver.org).

## 0.4.0 - 2026-12-08

- **App icons for macOS and Windows:** generated a custom MinerU Local icon and bundled native `.icns` (macOS
  `~/Applications/MinerU Local.app` with LaunchServices refresh), multi-size `.ico` (Windows Start Menu shortcut and
  window titlebar), and `.png` (Tkinter window icon).
- **Cleaner `mineru-local update` command:** added `mineru-local update` (keeping `upgrade` as an alias) with
  automatic version checking against the latest release—exits cleanly when already up to date, supports `--check` /
  `-Check` to check without installing, and `--force` / `-Force` to repair or reinstall while preserving models and
  settings.

## 0.3.0 - 2026-12-08

- **macOS (Apple Silicon) support:** zero-dependency `install.sh` (stock `/bin/bash` 3.2 and `plutil`, no Homebrew or
  Xcode needed) with pre-flight checks for Apple Silicon, Rosetta 2 detection, macOS 14+, unified memory, disk space,
  and Hugging Face / ModelScope fallback.
- Two Apple Silicon setups, chosen from unified memory:
  - `macos-mlx` 2026.12.0: MinerU 4.3.0, full 16-bit MinerU2.5-Pro on Apple MLX (`mlx-vlm` 0.7.12) + PyTorch MPS, for
    Macs with 16 GB+ unified memory. Tested on Apple M4 (24 GB).
  - `macos-metal` 2026.12.0: MinerU 4.3.0, 8-bit GGUF MinerU2.5-Pro on `llama.cpp` (Metal) + PyTorch MPS, for Macs
    with 8–15 GB unified memory (or via `--recipe macos-metal`). Tested on Apple M4 (24 GB).
- Multi-OS platform abstraction (`mineru_local/plat.py`, `platform_macos.py`, `platform_windows.py`), per-user
  `~/Applications/MinerU Local.app` launcher, POSIX `mineru-kit` and `mineru-local` shims, and macOS CI/release jobs.

## 0.2.0 - 2026-12-04

- Models come from ModelScope (modelscope.cn), MinerU's second official source, when Hugging Face is blocked or a
  download from it fails. The check refuses only when neither site can be reached.
- A rerun or upgrade keeps a forced setup, `-NoPath` and `-NoShortcut`, and says when it repairs, updates or changes
  the setup. Upgrades keep the `model.source` in MinerU's settings.
- More robust reruns: an install that stopped early continues, a broken `uv.exe` is fetched again, and the installer
  puts back the environment variables it set in your window. A failed `-Upgrade` download is explained.

## 0.1.0 - 2026-12-04

First release.

- One-line install for Windows 10 and 11 that checks the PC first and refuses with an explanation when it can't run
  MinerU2.5-Pro on a GPU.
- Three setups, chosen from the hardware:
  - `windows-nvidia` 2026.12.0: MinerU 4.3.0, MinerU2.5-Pro on LMDeploy 0.18.0, PyTorch 2.12.1+cu126. Tested.
  - `windows-nvidia-blackwell` 2026.12.0: the same with PyTorch 2.11.0+cu128 for RTX 50 series cards.
  - `windows-gpu` 2026.12.0: MinerU 4.3.0, MinerU2.5-Pro (8-bit) on llama.cpp with Vulkan, for AMD, Intel and
    smaller NVIDIA GPUs.
- Everything pinned through lock files; Python 3.12.16 and uv 0.13.8.
- The MinerU Local window, `mineru-kit` and `mineru-local` commands, Start Menu shortcut.
- `mineru-local doctor`, `test`, `version`, `upgrade` and `uninstall`.
