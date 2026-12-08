# Using MinerU

Everything here works the same in the **MinerU Local** window and on the command line. On the command line, open a
new terminal after installing and use `mineru-kit`; the install already points it at its models, so there is nothing
to activate.

## Quality tiers

| Tier | What runs | Use |
|---|---|---|
| `flash` | The PDF's own text layer and light OCR; no AI model | Quick previews only. Misses equations and tables. |
| `basic` | Small models for OCR, formulas and tables; no reading model | Not needed on a GPU setup. |
| `standard` | Small models plus MinerU2.5-Pro (the default) | Every book. |
| `advanced` | The same models, more computation per page | Pages that come out wrong in `standard`. |

Office documents, EPUB and HTML are read with `flash` automatically: they already contain their text.

## Options

| Option | Values | Use |
|---|---|---|
| `-p`, `--pages` | `1-5,8`, `r3-r1`, `all` (default) | Page selection. Counts PDF pages, not printed page numbers. `r` counts from the end. |
| `--tier` | `flash`, `basic`, `standard` (default), `advanced` | Quality, see above. |
| `-f`, `--format` | `markdown` (default), `middle_json`, `zip` | `zip` packs Markdown, JSON and images for each document. |
| `--ocr-mode` | `auto` (default), `txt`, `ocr` | `ocr` ignores the PDF's text layer. Use it for scans or PDFs whose embedded text is garbled. |
| `--disable-image-analysis` | flag | Skips reading the text inside figures and charts. Faster, and avoids junk lines from technical drawings. |
| `-v` | flag | A detailed log, for finding the cause of an error. |

Equations come out as LaTeX: `$...$` inline and `$$...$$` for display equations. Obsidian, VS Code's Markdown preview
and Pandoc render them.

## Long runs

- Run one book at a time, and split books over about 200 pages into page ranges (`-p 1-200`, then `-p 201-400`),
  each to its own output file. A crash then loses one part, not the whole book.
- Plug in the charger. On Windows, set Power mode to **Best performance**; on macOS, ensure Low Power Mode is off so
  the GPU doesn't throttle.
- Prevent sleep during long runs: on Windows, Settings > System > Power > "When plugged in, put my device to sleep
  after" → **Never**; on macOS, System Settings > Battery > Options > "Prevent automatic sleeping on power adapter when
  the display is off" (or prefix your CLI command with `caffeinate -i`).
- Close games, video apps and other AI tools: they share the GPU's memory (or unified memory on Apple Silicon).
- Run one MinerU job at a time, and don't run `mineru-kit webui` next to a parse job.

## Check the quality before a big batch

Run a 30-page pilot before converting a whole library:

1. Pick 30 pages: 10 dense with equations, 10 with tables, 10 mixed (text, figures, captions, footnotes).
2. Convert them in one command, for example `mineru-kit parse book.pdf -o pilot.md -p 12-21,140-149,300-309`.
3. Open the result in a Markdown viewer that renders LaTeX and compare it with the book, page by page.
4. Rerun the worst pages once with `--tier advanced` and once with `--ocr-mode ocr`, and keep the setting that fixes
   them.

What to look at first:

- Long display equations, rare symbols, subscripts and superscripts. Small print is where errors collect.
- Tables that continue on the next page come out as two tables; join them by hand.
- Keep the source file's name in every output name. The window does this for you.

## Settings

MinerU's settings file is `data/mineru/config.yaml` (`data\mineru\config.yaml` on Windows) inside the install folder.
The installer writes it for your setup; leave `model.vlm.engine` and `model.small_backend` as they are, because the
downloaded models match them.

| Key | Controls |
|---|---|
| `model.source` | Where models download from: `huggingface` or `modelscope`. The installer sets `modelscope` by itself when Hugging Face is blocked or fails. |
| `model.small_backend` | Runtime for the layout, OCR and table models (`torch` on NVIDIA CUDA and Apple Silicon MPS; `auto` on Windows Vulkan). |
| `model.vlm.engine` | Runtime for MinerU2.5-Pro: `lmdeploy` (Windows NVIDIA), `mlx` (macOS 16 GB+), or `llama-cpp` (Windows Vulkan and macOS 8 GB+). |

MinerU sends anonymous usage statistics by default; your documents are never sent. To turn this off, tick "Turn off
usage statistics" in the window, or set `MINERU_TELEMETRY_DISABLED=1` (`setx MINERU_TELEMETRY_DISABLED 1` on Windows,
or `export MINERU_TELEMETRY_DISABLED=1` in `~/.zshrc` on macOS) and open a new terminal.
