"""Windows shortcuts with the ForgeLedger icon (Start menu + desktop).

Windows doesn't let programs pin themselves to the taskbar, so the app makes a proper
shortcut; right-click it (or the app in the Start menu) and choose "Pin to taskbar".
The shortcut runs pythonw.exe, so no console window opens.
"""
from __future__ import annotations

import os
import subprocess
import sys
from pathlib import Path

from .updater import APP_DIR, MARKER

ICON = APP_DIR / "assets" / "forgeledger.ico"
NAME = "ForgeLedger"


def pythonw() -> str:
    exe = Path(sys.executable)
    w = exe.with_name("pythonw.exe")
    return str(w if w.exists() else exe)


def locations() -> dict[str, Path]:
    appdata = Path(os.environ.get("APPDATA", Path.home()))
    start = appdata / "Microsoft" / "Windows" / "Start Menu" / "Programs"
    desktop = Path(os.environ.get("USERPROFILE", Path.home())) / "Desktop"
    return {"Start menu": start / f"{NAME}.lnk", "Desktop": desktop / f"{NAME}.lnk"}


def _ps_quote(s: str) -> str:
    return "'" + str(s).replace("'", "''") + "'"


def create(where=("Start menu", "Desktop")) -> list[str]:
    if os.name != "nt":
        raise RuntimeError("Shortcuts can only be made on Windows.")
    made = []
    for label, path in locations().items():
        if label not in where:
            continue
        path.parent.mkdir(parents=True, exist_ok=True)
        script = (
            "$s = (New-Object -ComObject WScript.Shell).CreateShortcut(" + _ps_quote(path) + ");"
            "$s.TargetPath = " + _ps_quote(pythonw()) + ";"
            "$s.Arguments = " + _ps_quote(f'"{APP_DIR / MARKER}"') + ";"
            "$s.WorkingDirectory = " + _ps_quote(APP_DIR) + ";"
            "$s.IconLocation = " + _ps_quote(f"{ICON},0") + ";"
            "$s.Description = 'WoW Forever crafting profits';"
            "$s.Save()"
        )
        r = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-Command", script],
                           capture_output=True, text=True,
                           creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))
        if r.returncode != 0 or not path.exists():
            raise RuntimeError(f"Couldn't create the {label} shortcut: {r.stderr.strip()[:300]}")
        made.append(label)
    return made


def _pinned() -> Path:
    appdata = Path(os.environ.get("APPDATA", Path.home()))
    return (appdata / "Microsoft" / "Internet Explorer" / "Quick Launch" / "User Pinned"
            / "TaskBar" / f"{NAME}.lnk")


def launch_candidates() -> list[Path]:
    """Existing ForgeLedger shortcuts to relaunch through, the taskbar pin first."""
    paths = [_pinned(), *locations().values()]
    return [p for p in paths if p.exists()]


def exists() -> bool:
    return any(p.exists() for p in locations().values())
