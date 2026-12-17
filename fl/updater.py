"""Update ForgeLedger in place. Your data lives in %APPDATA%\\ForgeLedger, so replacing the
program files never touches settings, recipes or price history.

Two ways to update:
  * From a file: point the app at a new ForgeLedger.zip (no unzipping needed).
  * From GitHub: if you keep the code in a repo, the app checks it on start-up and
    installs new versions with one click.
"""
from __future__ import annotations

import io
import json
import os
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile
from pathlib import Path

APP_DIR = Path(__file__).resolve().parent.parent
MARKER = "forgeledger.py"
SKIP_PARTS = {"__pycache__", ".git", ".github"}


def current_version() -> str:
    try:
        return (APP_DIR / "VERSION").read_text("utf-8").strip()
    except OSError:
        return "0"


def _vtuple(v: str):
    out = []
    for part in v.strip().lstrip("v").split("."):
        out.append(int(part) if part.isdigit() else 0)
    return tuple(out)


def is_newer(remote: str, local: str | None = None) -> bool:
    return _vtuple(remote) > _vtuple(local or current_version())


def _root_in_zip(zf: zipfile.ZipFile) -> str:
    """Folder inside the zip that holds forgeledger.py ('' if it's at the top)."""
    for name in zf.namelist():
        parts = name.split("/")
        if parts[-1] == MARKER:
            return "/".join(parts[:-1])
    raise ValueError("That zip doesn't contain ForgeLedger (no forgeledger.py inside).")


def zip_version(data: bytes) -> str:
    with zipfile.ZipFile(io.BytesIO(data)) as zf:
        root = _root_in_zip(zf)
        try:
            return zf.read(f"{root}/VERSION" if root else "VERSION").decode().strip()
        except KeyError:
            return "0"


def install_zip(data: bytes, target: Path = APP_DIR) -> str:
    """Copy the program files from a ForgeLedger zip over the installed copy.
    Returns the installed version. Files not in the zip are left alone."""
    with zipfile.ZipFile(io.BytesIO(data)) as zf:
        root = _root_in_zip(zf)
        prefix = f"{root}/" if root else ""
        with tempfile.TemporaryDirectory() as tmp:
            staged = Path(tmp) / "new"
            for info in zf.infolist():
                if info.is_dir() or not info.filename.startswith(prefix):
                    continue
                rel = info.filename[len(prefix):]
                parts = Path(rel).parts
                if not rel or any(p in SKIP_PARTS or p == ".." for p in parts):
                    continue
                dest = staged / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                dest.write_bytes(zf.read(info))
            if not (staged / MARKER).exists():
                raise ValueError("Update is missing forgeledger.py; nothing was changed.")
            # Everything extracted fine: now replace the installed files.
            for src in staged.rglob("*"):
                if src.is_file():
                    dest = target / src.relative_to(staged)
                    dest.parent.mkdir(parents=True, exist_ok=True)
                    shutil.copy2(src, dest)
    for cache in target.rglob("__pycache__"):
        shutil.rmtree(cache, ignore_errors=True)
    return current_version() if target == APP_DIR else zip_version(data)


# ------------------------------------------------------------------ GitHub
def _gh(url: str, token: str = "", accept: str = "application/vnd.github+json") -> bytes:
    headers = {"Accept": accept, "User-Agent": "ForgeLedger-updater"}
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            return res.read()
    except urllib.error.HTTPError as e:
        if e.code == 404:
            raise RuntimeError("GitHub repo not found. Check the name, and add a token if "
                               "the repo is private.") from None
        raise RuntimeError(f"GitHub returned {e.code}.") from None


def github_latest(repo: str, token: str = "", branch: str = "main") -> str:
    """Version string in the repo's VERSION file."""
    repo = repo.strip().strip("/")
    raw = _gh(f"https://api.github.com/repos/{repo}/contents/VERSION?ref={branch}", token,
              accept="application/vnd.github.raw")
    text = raw.decode("utf-8", "replace").strip()
    if text.startswith("{"):  # some proxies ignore the raw accept header
        import base64
        text = base64.b64decode(json.loads(text)["content"]).decode().strip()
    return text


def github_download(repo: str, token: str = "", branch: str = "main") -> bytes:
    repo = repo.strip().strip("/")
    return _gh(f"https://api.github.com/repos/{repo}/zipball/{branch}", token,
               accept="application/vnd.github+json")


def restart():
    """Start a fresh copy of the app; the caller should then close its window.

    On Windows, start it through a ForgeLedger shortcut when there is one: Windows ties a
    window to the shortcut that launched it, so the restarted app stays on the pinned
    ForgeLedger taskbar icon instead of appearing as a separate Python app.
    """
    if os.name == "nt":
        from . import shortcut  # imported here: shortcut imports this module
        for lnk in shortcut.launch_candidates():
            try:
                os.startfile(str(lnk))
                return
            except OSError:
                continue
    script = str(APP_DIR / MARKER)
    exe = sys.executable
    if os.name == "nt" and exe.lower().endswith("python.exe"):
        w = exe[:-len("python.exe")] + "pythonw.exe"
        exe = w if os.path.exists(w) else exe
    subprocess.Popen([exe, script], cwd=str(APP_DIR))
