# Changelog

All notable changes to this project. Versions follow [Semantic Versioning](https://semver.org).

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
