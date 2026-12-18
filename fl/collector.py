"""Background price collection, so sales history builds up while ForgeLedger is closed.

Sales are inferred by comparing consecutive hourly auction house snapshots, so the more
complete the run of snapshots, the better the demand numbers. On Windows a scheduled task
runs `pythonw forgeledger.py --collect` every 20 minutes. Each run downloads the house and
exits; a snapshot that is identical to the last one (Blizzard publishes about hourly) is ignored.
"""
from __future__ import annotations

import os
import subprocess
import sys
import time
import traceback

from . import store
from .updater import APP_DIR, MARKER

TASK = "ForgeLedger price collector"
EVERY_MINUTES = 20


def log(msg: str):
    path = store.data_dir() / "collector.log"
    try:
        lines = path.read_text("utf-8").splitlines()[-300:] if path.exists() else []
    except OSError:
        lines = []
    lines.append(time.strftime("%Y-%m-%d %H:%M:%S ") + msg)
    path.write_text("\n".join(lines) + "\n", "utf-8")


def run_once() -> int:
    settings = store.load_settings()
    if not (settings.get("client_id") and settings.get("house_id")):
        log("skipped: no Blizzard client or auction house set")
        return 0
    if not store.load_recipes().get("recipes"):
        log("skipped: no recipe list yet (open the app and Update recipes)")
        return 0
    collect_addon(settings)
    try:
        data = store.update_prices(settings, progress=log)
        log(f"ok: {len(data.get('items', {}))} items")
        return 0
    except store.Busy:
        log("skipped: another update is running")
        return 0
    except Exception as e:  # never crash a scheduled task with a dialog
        log(f"error: {e}")
        log(traceback.format_exc().strip().splitlines()[-1])
        return 1


def collect_addon(settings):
    """Take the in-game addon's scans, if the game has saved any (logout or /reload)."""
    from . import addon
    try:
        got = addon.collect(settings, progress=log)
        for why in got["skipped"]:
            log(f"in-game scan skipped: {why}")
    except store.Busy:
        pass  # the app is collecting them
    except Exception as e:  # a bonus source; never fail the price scan over it
        log(f"in-game scans: error: {e}")


# ------------------------------------------------------------------ Windows scheduled task
def _schtasks(*args):
    return subprocess.run(["schtasks", *args], capture_output=True, text=True,
                          creationflags=getattr(subprocess, "CREATE_NO_WINDOW", 0))


def _pythonw() -> str:
    exe = sys.executable
    w = os.path.join(os.path.dirname(exe), "pythonw.exe")
    return w if os.path.exists(w) else exe


def is_enabled() -> bool:
    return os.name == "nt" and _schtasks("/Query", "/TN", TASK).returncode == 0


def enable():
    if os.name != "nt":
        raise RuntimeError("Background collection uses Windows Task Scheduler (Windows only).")
    command = f'"{_pythonw()}" "{APP_DIR / MARKER}" --collect'
    r = _schtasks("/Create", "/F", "/TN", TASK, "/SC", "MINUTE", "/MO", str(EVERY_MINUTES),
                  "/TR", command)
    if r.returncode != 0:
        raise RuntimeError(f"Windows refused to create the task: {(r.stderr or r.stdout).strip()}")


def disable():
    if os.name != "nt":
        return
    r = _schtasks("/Delete", "/F", "/TN", TASK)
    if r.returncode != 0 and is_enabled():
        raise RuntimeError(f"Couldn't remove the task: {(r.stderr or r.stdout).strip()}")
