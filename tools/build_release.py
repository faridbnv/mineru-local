"""Build the release assets: the app zip, the Windows and macOS installers stamped with version and
zip checksum, SHA256SUMS and the release notes. Usage: python tools/build_release.py --version v0.1.0 --out dist"""
import argparse
import hashlib
import os
import re
import zipfile
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
APP_FILES = ["install.ps1", "install.sh", "LICENSE", "tests/smoke.pdf"]
APP_DIRS = ["recipes", "mineru_local"]


def stamp(text: str, version: str, sha256: str | None = None) -> str:
    text, n = re.subn(r"^\$AppVersion = '[^']*'", f"$AppVersion = '{version}'", text, count=1, flags=re.M)
    assert n == 1, "install.ps1 has no $AppVersion line"
    if sha256 is not None:
        text, n = re.subn(r"^\$AppSha256 = '[^']*'", f"$AppSha256 = '{sha256}'", text, count=1, flags=re.M)
        assert n == 1, "install.ps1 has no $AppSha256 line"
    return text


def stamp_sh(text: str, version: str, sha256: str | None = None) -> str:
    text, n = re.subn(r"^APP_VERSION='[^']*'", f"APP_VERSION='{version}'", text, count=1, flags=re.M)
    assert n == 1, "install.sh has no APP_VERSION line"
    if sha256 is not None:
        text, n = re.subn(r"^APP_SHA256='[^']*'", f"APP_SHA256='{sha256}'", text, count=1, flags=re.M)
        assert n == 1, "install.sh has no APP_SHA256 line"
    return text


def notes(version: str) -> str:
    changelog = (REPO / "CHANGELOG.md").read_text(encoding="utf-8")
    m = re.search(rf"^## {re.escape(version)}\b.*?\n(.*?)(?=^## |\Z)", changelog, flags=re.M | re.S)
    body = m.group(1).strip() if m else "See CHANGELOG.md."
    win = ('powershell -ExecutionPolicy ByPass -c "irm '
           'https://github.com/faridbnv/mineru-local/releases/latest/download/install.ps1 | iex"')
    mac = 'curl -fsSL https://github.com/faridbnv/mineru-local/releases/latest/download/install.sh | bash'
    return (f"{body}\n\n### Install\n\n"
            f"**Windows (PowerShell):**\n```powershell\n{win}\n```\n\n"
            f"**macOS (Apple Silicon, Terminal):**\n```bash\n{mac}\n```\n")


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--version", required=True, help="the tag, e.g. v0.1.0")
    ap.add_argument("--out", default="dist")
    a = ap.parse_args()
    version = a.version.removeprefix("v")
    out = Path(a.out)
    out.mkdir(parents=True, exist_ok=True)

    # Read and write bytes as they are: install.ps1 must keep CRLF for PowerShell, install.sh must keep LF for bash.
    ps_installer = (REPO / "install.ps1").read_bytes().decode("utf-8")
    sh_installer = (REPO / "install.sh").read_bytes().decode("utf-8")
    zip_path = out / "mineru-local-app.zip"
    with zipfile.ZipFile(zip_path, "w", zipfile.ZIP_DEFLATED) as z:
        for name in APP_FILES:
            if name == "install.ps1":
                data = stamp(ps_installer, version).encode("utf-8")
                z.writestr(name, data)
            elif name == "install.sh":
                info = zipfile.ZipInfo(name)
                info.compress_type = zipfile.ZIP_DEFLATED
                info.external_attr = 0o100755 << 16
                z.writestr(info, stamp_sh(sh_installer, version).encode("utf-8"))
            else:
                z.writestr(name, (REPO / name).read_bytes())
        for d in APP_DIRS:
            for f in sorted((REPO / d).rglob("*")):
                if f.is_file() and "__pycache__" not in f.parts:
                    z.write(f, f.relative_to(REPO).as_posix())

    digest = hashlib.sha256(zip_path.read_bytes()).hexdigest()
    (out / "install.ps1").write_bytes(stamp(ps_installer, version, digest).encode("utf-8"))
    sh_out = out / "install.sh"
    sh_out.write_bytes(stamp_sh(sh_installer, version, digest).encode("utf-8"))
    if os.name != "nt":
        sh_out.chmod(0o755)
    assets = ("install.ps1", "install.sh", zip_path.name)
    sums = [f"{hashlib.sha256((out / n).read_bytes()).hexdigest()}  {n}" for n in assets]
    (out / "SHA256SUMS").write_text("\n".join(sums) + "\n", encoding="ascii")
    (out / "NOTES.md").write_text(notes(version), encoding="utf-8")
    print(f"Built {version}: {zip_path} ({zip_path.stat().st_size // 1024} KB), sha256 {digest}")


if __name__ == "__main__":
    main()
