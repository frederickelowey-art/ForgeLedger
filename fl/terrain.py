"""Which of the game's own minimap pictures lies where in Forever's world, for the terrain map behind the addon's Ore
routes page (owner's ask, 1.72.0). An addon can't look that up itself; the MapUtils addon (by D4KiR, GPL) ships the list,
so it's read from the player's own install, as RareScanner's rares are: nothing is downloaded, and only file numbers go
into Data.lua. Without MapUtils the page shows the zone's drawn map."""
from __future__ import annotations

import re
from pathlib import Path

LIST = Path("Interface") / "AddOns" / "MapUtils" / "data" / "forever" / "minimaptiles.lua"
CALL_RE = re.compile(r'AddMinimapTiles\(\s*"forever"\s*,\s*(\d+)\s*,\s*"([\d=,]*)"\s*\)')


def parse(text: str) -> dict[int, str]:
    """{world number: "place=file,..."}; place = column * 64 + row of the world's 64 x 64 squares (533 1/3 yards each)."""
    return {int(world): tiles for world, tiles in CALL_RE.findall(text) if tiles}


def _file(dirs):
    for d in dirs or []:
        p = Path(d) / LIST
        if p.is_file():
            return p
    return None


def stamp(dirs):
    """Changes when the list does (None without MapUtils)."""
    try:
        p = _file(dirs)
        return p.stat().st_mtime if p else None
    except OSError:
        return None


def lua(dirs) -> str:
    """ForgeLedgerTerrain for Data.lua; nothing without the list."""
    try:
        p = _file(dirs)
        worlds = parse(p.read_text("utf-8", errors="replace")) if p else {}
    except OSError:
        worlds = {}
    if not worlds:
        return ""
    return "ForgeLedgerTerrain = { " + ", ".join(f'[{w}] = "{t}"' for w, t in sorted(worlds.items())) + " }\n"
