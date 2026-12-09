"""Small window for `mineru-kit parse`: pick a file, set the options, run, read the log.

Tkinter only (comes with Python), so it adds ~30 MB of RAM next to MinerU itself.
"""
import codecs
import json
import os
import queue
import re
import subprocess
import sys
import threading
import time
import tkinter as tk
from pathlib import Path
from tkinter import filedialog, messagebox, ttk

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # started as a script by the app launcher
from mineru_local import core, plat  # noqa: E402

LAYOUT = core.Layout.here()
KIT = LAYOUT.exe("mineru-kit")
SAVED = LAYOUT.root / "data" / "ui_settings.json"
FILE_TYPES = [
    ("Documents and images", "*.pdf *.png *.jpg *.jpeg *.tiff *.bmp *.webp *.gif *.jp2 "
                             "*.docx *.doc *.pptx *.ppt *.xlsx *.xls *.epub *.html *.htm *.rtf *.odt"),
    ("PDF", "*.pdf"),
    ("All files", "*.*"),
]
EXT = {"markdown": ".md", "middle_json": ".json", "zip": ".zip"}

TIERS = [
    ("standard", "Recommended for every book. Reads text, equations and tables with the AI model on your GPU."),
    ("advanced", "Slowest, most careful. Use it to redo pages that came out wrong in standard."),
    ("basic", "Small models only, no AI reader. Meant for PCs without a GPU; you do not need it."),
    ("flash", "Fastest. Uses only the PDF's own text layer. Misses equations and tables: previews only."),
]
OCR_MODES = [
    ("auto", "Recommended. Uses the PDF's built-in text when it is good, and reads the page image when it is not."),
    ("ocr", "Ignores the built-in text and reads every page as an image. Use for scans, or when the result has gibberish."),
    ("txt", "Trusts the PDF's built-in text. Fast, but wrong if that text is garbled."),
]
FORMATS = [
    ("markdown", "Recommended. One .md file: equations as LaTeX ($...$), tables as HTML, figures embedded "
                 "inside the file (so it can be a few MB). Opens in Obsidian or VS Code."),
    ("zip", "Markdown + JSON + the figures as separate image files, packed in one .zip per document."),
    ("middle_json", "Detailed JSON with the position of every block on the page. For programmers."),
]
TIP = plat.UI_TIP

ANSI = re.compile(r"\x1b\[[0-9;?]*[A-Za-z]")
LINE_END = re.compile(r"\r\n|\n|\r(?!$)")  # a lone \r at the end may be half of \r\n: wait for more


class App:
    def __init__(self, root: tk.Tk):
        self.root = root
        self.proc = None
        self.started = 0.0
        self.q = queue.Queue()
        self.auto_out = True

        self.v = {
            "input": tk.StringVar(), "output": tk.StringVar(), "pages": tk.StringVar(),
            "tier": tk.StringVar(value="standard"), "ocr": tk.StringVar(value="auto"),
            "format": tk.StringVar(value="markdown"), "images": tk.BooleanVar(value=True),
            "verbose": tk.BooleanVar(value=False), "no_telemetry": tk.BooleanVar(value=False),
        }
        self._load()
        root.title("MinerU - document to Markdown")
        root.minsize(980, 640)
        ttk.Style().configure("Help.TLabel", foreground="#5f6368")
        ttk.Style().configure("Tip.TLabel", foreground="#7a4b00")
        self._build()
        for var in self.v.values():
            var.trace_add("write", lambda *_: self._preview())
        self._preview()
        root.protocol("WM_DELETE_WINDOW", self._close)
        root.after(100, self._poll)

    # ---------- layout ----------
    def _build(self):
        r = self.root
        r.columnconfigure(0, weight=1)
        r.columnconfigure(1, weight=1)
        r.rowconfigure(3, weight=1)
        pad = {"padx": 8, "pady": 4}

        ttk.Label(r, text=TIP, style="Tip.TLabel", wraplength="9.6i").grid(row=0, column=0, columnspan=2, sticky="w", **pad)

        left = ttk.Frame(r)
        left.grid(row=1, column=0, sticky="nsew", **pad)
        right = ttk.Frame(r)
        right.grid(row=1, column=1, sticky="nsew", **pad)
        left.columnconfigure(0, weight=1)
        right.columnconfigure(0, weight=1)

        # 1. input
        f = ttk.LabelFrame(left, text=" 1. What to read ")
        f.grid(row=0, column=0, sticky="ew", pady=4)
        f.columnconfigure(0, weight=1)
        ttk.Entry(f, textvariable=self.v["input"]).grid(row=0, column=0, sticky="ew", padx=6, pady=4)
        ttk.Button(f, text="File...", command=self._pick_file).grid(row=0, column=1, padx=2)
        ttk.Button(f, text="Folder...", command=self._pick_folder).grid(row=0, column=2, padx=(2, 6))
        self._help(f, "A PDF, image or office document. Or a whole folder: every file in it is done one by one.", 1)

        # 2. output
        f = ttk.LabelFrame(left, text=" 2. Where to save ")
        f.grid(row=1, column=0, sticky="ew", pady=4)
        f.columnconfigure(0, weight=1)
        ttk.Entry(f, textvariable=self.v["output"]).grid(row=0, column=0, sticky="ew", padx=6, pady=4)
        ttk.Button(f, text="Folder...", command=self._pick_output).grid(row=0, column=1, padx=(2, 6))
        self._help(f, "A folder. Each result is named after its source, e.g. book.pdf -> book.md, "
                      "so you always know where it came from.", 1)

        # 3. tier
        f = ttk.LabelFrame(left, text=" 3. Quality ")
        f.grid(row=2, column=0, sticky="ew", pady=4)
        self._choices(f, "tier", TIERS)

        # 4. pages
        f = ttk.LabelFrame(left, text=" 4. Pages (PDF only) ")
        f.grid(row=3, column=0, sticky="ew", pady=4)
        f.columnconfigure(0, weight=1)
        ttk.Entry(f, textvariable=self.v["pages"]).grid(row=0, column=0, sticky="ew", padx=6, pady=4)
        self._help(f, "Empty = all pages. Examples: 1-5,8   or   r3-r1 (the last 3 pages). These are PDF page "
                      "numbers, not the numbers printed in the book. Tip: run books over ~200 pages in parts "
                      "(1-200, then 201-400) and save each part to its own folder, so a crash loses only one part.", 1)

        # 5. read mode
        f = ttk.LabelFrame(right, text=" 5. How to read the text ")
        f.grid(row=0, column=0, sticky="ew", pady=4)
        self._choices(f, "ocr", OCR_MODES)

        # 6. format
        f = ttk.LabelFrame(right, text=" 6. Result format ")
        f.grid(row=1, column=0, sticky="ew", pady=4)
        self._choices(f, "format", FORMATS)

        # 7. extras
        f = ttk.LabelFrame(right, text=" 7. Extras ")
        f.grid(row=2, column=0, sticky="ew", pady=4)
        f.columnconfigure(1, weight=1)
        for i, (key, text, hlp) in enumerate([
            ("images", "Read text inside figures", "On: the AI also writes out the text inside charts and figures. "
                                                    "Off: faster and cleaner. Turn it off for technical drawings: "
                                                    "there it can add thousands of junk lines."),
            ("verbose", "Detailed log", "Only for finding the cause of an error."),
            ("no_telemetry", "Turn off usage statistics", "Stops MinerU from sending anonymous usage data."),
        ]):
            ttk.Checkbutton(f, text=text, variable=self.v[key]).grid(row=i, column=0, sticky="nw", padx=6, pady=2)
            ttk.Label(f, text=hlp, style="Help.TLabel", wraplength="2.8i").grid(row=i, column=1, sticky="w", padx=6, pady=2)

        # run bar
        bar = ttk.Frame(r)
        bar.grid(row=2, column=0, columnspan=2, sticky="ew", **pad)
        bar.columnconfigure(3, weight=1)
        self.run_btn = ttk.Button(bar, text="Run", command=self._run)
        self.run_btn.grid(row=0, column=0)
        self.stop_btn = ttk.Button(bar, text="Stop", command=self._stop, state="disabled")
        self.stop_btn.grid(row=0, column=1, padx=4)
        ttk.Button(bar, text="Open result folder", command=self._open_out).grid(row=0, column=2)
        self.cmd = tk.StringVar()
        e = ttk.Entry(bar, textvariable=self.cmd, state="readonly")
        e.grid(row=0, column=3, sticky="ew", padx=(10, 0))
        self.status = tk.StringVar(value="Ready.")
        ttk.Label(bar, textvariable=self.status).grid(row=1, column=0, columnspan=4, sticky="w", pady=(4, 0))

        # log
        lf = ttk.Frame(r)
        lf.grid(row=3, column=0, columnspan=2, sticky="nsew", padx=8, pady=(0, 8))
        lf.columnconfigure(0, weight=1)
        lf.rowconfigure(0, weight=1)
        self.log = tk.Text(lf, height=10, wrap="none", font=plat.MONO_FONT, state="disabled")
        self.log.grid(row=0, column=0, sticky="nsew")
        sb = ttk.Scrollbar(lf, command=self.log.yview)
        sb.grid(row=0, column=1, sticky="ns")
        self.log["yscrollcommand"] = sb.set

    def _help(self, parent, text, row):
        ttk.Label(parent, text=text, style="Help.TLabel", wraplength="4.5i").grid(
            row=row, column=0, columnspan=3, sticky="w", padx=6, pady=(0, 4))

    def _choices(self, parent, key, options):
        parent.columnconfigure(1, weight=1)
        for i, (value, hlp) in enumerate(options):
            ttk.Radiobutton(parent, text=value, value=value, variable=self.v[key]).grid(
                row=i, column=0, sticky="nw", padx=6, pady=2)
            ttk.Label(parent, text=hlp, style="Help.TLabel", wraplength="3.4i").grid(
                row=i, column=1, sticky="w", padx=6, pady=2)

    # ---------- pickers ----------
    def _set_input(self, path):
        if not path:
            return
        self.v["input"].set(os.path.normpath(path))
        if self.auto_out or not self.v["output"].get():
            self.v["output"].set(str(Path(path).parent / "mineru_out"))

    def _pick_file(self):
        self._set_input(filedialog.askopenfilename(title="Choose a document", filetypes=FILE_TYPES))

    def _pick_folder(self):
        self._set_input(filedialog.askdirectory(title="Choose a folder of documents"))

    def _pick_output(self):
        path = filedialog.askdirectory(title="Save results in")
        if path:
            self.auto_out = False
            self.v["output"].set(os.path.normpath(path))

    def _open_out(self):
        out = self.v["output"].get()
        if out and Path(out).is_dir():
            plat.open_folder(Path(out))
        else:
            messagebox.showinfo("MinerU", "The result folder does not exist yet. Run a job first.")

    # ---------- command ----------
    def _args(self):
        g = {k: var.get() for k, var in self.v.items()}
        args = ["parse", g["input"], "-o", g["output"], "--tier", g["tier"], "--ocr-mode", g["ocr"], "-f", g["format"]]
        pages = g["pages"].strip()
        if pages and pages.lower() != "all":
            args += ["-p", pages.replace(" ", "")]
        if not g["images"]:
            args.append("--disable-image-analysis")
        if g["verbose"]:
            args.append("-v")
        return args

    def _preview(self):
        self.cmd.set("mineru-kit " + plat.format_cmd(self._args()))

    def _run(self):
        raw, out = self.v["input"].get().strip(), self.v["output"].get().strip()
        src = Path(raw)
        if not raw or not src.exists():
            return messagebox.showwarning("MinerU", "Choose a file or folder to read (step 1).")
        if not out:
            return messagebox.showwarning("MinerU", "Choose where to save the result (step 2).")
        dest = Path(out) / (src.stem + EXT[self.v["format"].get()])
        if src.is_file() and dest.exists() and not messagebox.askyesno(
                "MinerU", f"{dest.name} already exists in the result folder.\nReplace it?"):
            return
        self._save()
        env = LAYOUT.env(core.load_state(LAYOUT).get("gpu_index")) | {"COLUMNS": "160"}
        if self.v["no_telemetry"].get():
            env["MINERU_TELEMETRY_DISABLED"] = "1"
        self._clear_log()
        self._append("> " + self.cmd.get())
        try:
            self.proc = subprocess.Popen([str(KIT), *self._args()], stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
                                         stdin=subprocess.DEVNULL, env=env, cwd=LAYOUT.root, **plat.popen_kwargs())
        except OSError as exc:
            return messagebox.showerror("MinerU", f"Could not start mineru-kit:\n{exc}")
        self.started, self.progress = time.monotonic(), "Loading the models (about a minute)..."
        self.run_btn["state"], self.stop_btn["state"] = "disabled", "normal"
        threading.Thread(target=self._pump, args=(self.proc,), daemon=True).start()

    def _pump(self, proc):
        dec = codecs.getincrementaldecoder("utf-8")("replace")
        buf = ""
        while chunk := os.read(proc.stdout.fileno(), 4096):
            buf += ANSI.sub("", dec.decode(chunk))
            while m := LINE_END.search(buf):
                line, buf = buf[:m.start()], buf[m.end():]
                # \r lines are progress-bar redraws: show them in the status line, not the log
                self.q.put(("status" if m.group() == "\r" else "log", line))
        if buf.strip():
            self.q.put(("log", buf))
        self.q.put(("done", proc.wait()))

    def _stop(self):
        if self.proc and self.proc.poll() is None:
            plat.kill_tree(self.proc.pid)
            self._append("Stopped by you.")

    # ---------- log / status ----------
    def _poll(self):
        try:
            while True:
                kind, data = self.q.get_nowait()
                if kind == "log":
                    self._append(data)
                elif kind == "status":
                    self.progress = data.strip()
                else:
                    self._finished(data)
        except queue.Empty:
            pass
        if self.proc:
            self.status.set(f"Running {self._elapsed()}   {self.progress}")
        self.root.after(150, self._poll)

    def _finished(self, code):
        took = self._elapsed()
        self.proc = None
        self.run_btn["state"], self.stop_btn["state"] = "normal", "disabled"
        if code == 0:
            self.status.set(f"Done in {took}. Saved in {self.v['output'].get()}")
        else:
            self.status.set(f"Failed or stopped after {took} (exit code {code}). Read the log above.")

    def _elapsed(self):
        s = int(time.monotonic() - self.started)
        return f"{s // 3600}:{s // 60 % 60:02d}:{s % 60:02d}"

    def _append(self, line):
        self.log["state"] = "normal"
        self.log.insert("end", line + "\n")
        self.log.see("end")
        self.log["state"] = "disabled"

    def _clear_log(self):
        self.log["state"] = "normal"
        self.log.delete("1.0", "end")
        self.log["state"] = "disabled"

    # ---------- settings ----------
    def _load(self):
        try:
            data = json.loads(SAVED.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return
        for k, val in data.items():
            if k in self.v:
                self.v[k].set(val)
        self.auto_out = data.get("auto_out", True)

    def _save(self):
        data = {k: var.get() for k, var in self.v.items()} | {"auto_out": self.auto_out}
        try:
            SAVED.parent.mkdir(parents=True, exist_ok=True)
            SAVED.write_text(json.dumps(data, indent=2), encoding="utf-8")
        except OSError:
            pass  # remembering settings is a convenience; never block a run on it

    def _close(self):
        if self.proc and self.proc.poll() is None:
            if not messagebox.askyesno("MinerU", "A job is still running. Stop it and close?"):
                return
            self._stop()
        self._save()
        self.root.destroy()


def _apply_icon(root: tk.Tk) -> None:
    assets = Path(__file__).resolve().parent / "assets"
    if sys.platform == "win32":
        ico = assets / "mineru-local.ico"
        if ico.is_file():
            try:
                root.iconbitmap(default=str(ico))
            except tk.TclError:
                pass
    png = assets / "mineru-local.png"
    if png.is_file():
        try:
            img = tk.PhotoImage(file=str(png))
            root.iconphoto(True, img)
            root._icon_img = img  # keep a reference so Tk doesn't garbage-collect it
        except tk.TclError:
            pass


if __name__ == "__main__":
    try:
        import ctypes
        ctypes.windll.shcore.SetProcessDpiAwareness(1)  # sharp text on scaled laptop screens
    except (AttributeError, OSError):
        pass
    root = tk.Tk()
    _apply_icon(root)
    App(root)
    if sys.platform == "darwin":
        root.lift()
    root.mainloop()
