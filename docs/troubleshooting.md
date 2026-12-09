# Troubleshooting

The installer explains every problem it finds and stops before downloading anything large. This page adds detail.
Every install, test and check writes a log in the `logs` folder of the install; attach it when you
[open an issue](https://github.com/faridbnv/mineru-local/issues).

Run `mineru-local doctor` at any time: it repeats the installer's checks and tests the installed GPU engine.

## The install command fails at once

| Message | What it means | What to do |
|---|---|---|
| Could not create SSL/TLS secure channel | Windows PowerShell on some Windows 10 PCs still uses old TLS versions, which GitHub refuses. | Run this instead: `powershell -ExecutionPolicy ByPass -c "[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072; irm https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1 \| iex"` |
| ... is not digitally signed / running scripts is disabled | The command was pasted without `-ExecutionPolicy ByPass`. | Copy the whole line from the README. |

## The installer refused this PC

| Message | What it means | What to do |
|---|---|---|
| Processor: arm64 (Windows on ARM) | MinerU's GPU engines have no builds for Windows on ARM. | Not fixable on this PC. |
| Processor: x86_64 (Intel Mac) | MinerU 4.3.0's macOS GPU engines (MLX and llama.cpp Metal) only ship for Apple Silicon (M1 or newer). | Not fixable on an Intel Mac. |
| Terminal: running under Rosetta 2 (x86_64) on Apple Silicon | Your Mac is Apple Silicon, but Terminal is running in Intel translation mode. | Run `arch -arm64 bash -c "curl -fsSL https://github.com/faridbnv/mineru-local/releases/latest/download/install.sh \| bash"` or uncheck "Open using Rosetta" in Terminal > Get Info. |
| macOS: ... needs macOS 14 or newer | MinerU's Metal and MLX libraries require macOS 14 (Sonoma) or newer. | Update macOS in System Settings > General > Software Update, then run the install command again. |
| Windows: ... needs Windows 10 version 1809 | The Windows version is too old for the libraries. | Update Windows, then run the install command again. |
| Memory: X GB RAM, needs at least 8 GB | MinerU can't load its models with less. | Not fixable with settings. |
| GPU: none that can run MinerU2.5-Pro | No NVIDIA, AMD or Intel GPU was found, or none meets any setup. The message lists each setup and why it doesn't fit. | Not fixable with settings. If you have such a GPU but it is not listed, install its driver. |
| NVIDIA driver: not found | Windows sees an NVIDIA GPU, but its driver tools are missing. | Install the driver from [nvidia.com/drivers](https://www.nvidia.com/Download/index.aspx), restart, run again. |
| NVIDIA driver: supports CUDA X, needs Y or newer | The driver is older than the PyTorch build needs. | Same as above. The installer doesn't fall back to a slower setup, because a driver update gets you the fast one. |
| Vulkan: not found | The Vulkan setup needs the Vulkan runtime that comes with GPU drivers. | Install the current driver from your GPU maker, restart, run again. |
| Network: can't reach huggingface.co or modelscope.cn | The models come from one of these two sites, and both are blocked. | Ask IT to allow one of them, or install on another network. |
| Install folder: ... is a whole drive / has [ or ] | Uninstall removes the install folder, so it must be a folder of its own, and `[ ]` are wildcards to PowerShell. | Choose a folder such as `-Dir D:\mineru-local`. |
| Disk: ... needs N GB | Not enough free space on the install drive. | Free space, or install on another drive with `-Dir D:\mineru-local`. |
| Install folder: the path has non-ASCII characters | Some native libraries fail on such paths. Common when the Windows user name has accents or non-Latin letters. | Use `-Dir C:\mineru-local`. |
| Install folder: the path is N characters long | Windows long paths are off and installed files would pass the 260-character limit. | Use a shorter folder, or turn on long paths (the message shows the command). |
| Install folder: ... is not empty | The folder holds other files. The installer never overwrites them. | Choose an empty or new folder. |
| Network: can't reach ... | A download site can't be reached. | Check the connection; on a work network, a proxy or firewall may block it. |
| Visual C++ runtime: missing | PyTorch and ONNX Runtime need it. | Install [vc_redist.x64.exe](https://aka.ms/vs/17/release/vc_redist.x64.exe), run again. |

Warnings (`[WARN]`) don't stop the install: running on battery, or little free video memory because other programs
use the GPU.

## A step failed during the install

Run the same install command again first: it skips the finished steps and keeps finished downloads.

| Step | Likely cause | What to do |
|---|---|---|
| Getting uv / Python | Network, or antivirus blocking the download | Run again. If antivirus quarantined `uv.exe`, allow it. |
| Installing MinerU and its libraries | Network interrupted during the large PyTorch download | Run again. |
| Checking that the GPU engine works | The driver can't run the installed engine | Update the GPU driver, restart, run again. |
| Downloading the models | Neither Hugging Face nor ModelScope could deliver the files (the installer tries ModelScope by itself when Hugging Face fails) | Run again; finished files are kept. On a work network, ask IT to allow `huggingface.co` or `modelscope.cn`. |
| Asking MinerU to confirm the quality tier | MinerU doesn't see the GPU the installer chose | Update the driver; then `mineru-local doctor`. |
| Converting a test document | Out of GPU memory, or the engine fails at run time | Close other GPU programs and run `mineru-local test`. If it repeats, open an issue with the log. |

## After the install

| Symptom | What to do |
|---|---|
| `mineru-kit` or `mineru-local` is not recognized | Open a new terminal. If it still fails, the install ran with `-NoPath` / `--no-path`; use the full path (`<folder>\bin\mineru-kit.cmd` on Windows, `<folder>/bin/mineru-kit` on macOS). |
| CUDA or Metal out-of-memory during a job | Close other GPU / AI programs (on Apple Silicon, apps share unified memory). Split long books with `-p`. |
| Slow, and the GPU stays idle | Run `mineru-local doctor`. On laptops, plug in the charger and check that Windows uses the NVIDIA GPU for Python (Settings > System > Display > Graphics). |
| `update` / `upgrade` or `uninstall` says MinerU is still running | Close the MinerU Local window and wait for running jobs to finish. |
