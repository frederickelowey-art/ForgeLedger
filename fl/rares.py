"""Which creatures are rares on WoW Forever, read from the RareScanner addon's list if it's installed in the player's
WoW folder (creature ids and names; nothing is downloaded or kept). The ForgeLedger addon also records what the game
itself calls a mob (grind sessions' "rares"), for players without RareScanner."""
from __future__ import annotations

import re
from pathlib import Path

LIST = Path("Interface") / "AddOns" / "RareScanner" / "Tables" / "NpcInfoTables.lua"
ROW_RE = re.compile(r"^\s*\[(\d+)\]\s*=\s*\{.*\}\s*;?\s*(?:--\s*(.*?)\s*)?$", re.M)
_cache: dict = {"key": None, "ids": {}}


def parse(text: str) -> dict[int, str]:
    """{creature id: name} from the list's "[id] = { ... }; --Name" lines."""
    return {int(i): name for i, name in ROW_RE.findall(text)}


def known(dirs) -> dict[int, str]:
    """The rares listed in the first of these Forever folders that has RareScanner; {} without it."""
    for d in dirs:
        p = Path(d) / LIST
        try:
            key = (str(p), p.stat().st_mtime)
            if _cache["key"] != key:
                _cache.update(key=key, ids=parse(p.read_text("utf-8", errors="replace")))
            return _cache["ids"]
        except OSError:
            continue
    return {}
