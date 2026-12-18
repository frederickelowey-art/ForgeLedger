"""Trainer fees and plan details for WoW Forever recipes, read from the What's Training addon
(MIT licence, by Sveng) if it's installed in the player's WoW folder.

The addon ships Forever's recipe data (its "Camelot" folder, the game type Forever loads it
under): per recipe spell, the skill it's learned at, the trainer fee in copper, the plan item that
teaches it, whether that plan is bound (BoP), and faction limits. Nothing is downloaded; the
files are only read from the local install.
"""
from __future__ import annotations

import os
import re
from pathlib import Path

CREDIT = "Trainer fees: What's Training addon"
ADDON = Path("Interface") / "AddOns" / "WhatsTraining" / "Crafting" / "Recipes" / "Camelot"
ENTRY_RE = re.compile(r"^\s*\{\s*(spell\s*=.*)\},?\s*$", re.M)
TABLE_RE = re.compile(r"^ns\.Recipes\[(\d+)\]", re.M)
NUM_RE = re.compile(r"\b(spell|skill|creates|teach|cost|count)\s*=\s*(\d+)")
BOOL_RE = re.compile(r"\b(bound|autoLearned)\s*=\s*(true|false)")
STR_RE = re.compile(r'\b(questFaction|vendorFaction|sourceFaction|faction|side|rank)\s*=\s*"(\w+)"')
RANK_CAPS = {"Apprentice": 75, "Journeyman": 150, "Expert": 225, "Artisan": 300}
SOURCE_RE = re.compile(r"\bsource\s*=\s*\{([^}]*)\}")


def forever_dirs(settings=None) -> list[Path]:
    """Places Forever may be installed: Settings, the registry, then common folders."""
    out = []
    if settings and settings.get("wow_dir"):
        out.append(Path(settings["wow_dir"]))
    try:
        import winreg
        for key in (r"SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft",
                    r"SOFTWARE\Blizzard Entertainment\World of Warcraft"):
            try:
                with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, key) as k:
                    out.append(Path(winreg.QueryValueEx(k, "InstallPath")[0]))
            except OSError:
                pass
    except ImportError:  # not Windows
        pass
    for drive in "CDEFGH":
        for base in ("Program Files (x86)/World of Warcraft", "Program Files/World of Warcraft",
                     "World of Warcraft", "Games/World of Warcraft",
                     "Battlenet/World of Warcraft", "Battle.net/World of Warcraft"):
            out.append(Path(f"{drive}:/{base}"))
    found = []
    for p in out:
        # the registry may name _retail_ or _classic_; Forever sits beside them in _forever_
        for cand in (p, p / "_forever_", p.parent / "_forever_"):
            if (cand / ADDON).is_dir() and cand not in found:
                found.append(cand)
    return found


def parse_file(text: str) -> dict[int, dict]:
    """{spell id: {"profession": skill line, "skill", "cost", "teach", "bound", "sources",
    "faction"}} from one of the addon's recipe files."""
    out = {}
    tables = [(m.start(), int(m.group(1))) for m in TABLE_RE.finditer(text)]
    for m in ENTRY_RE.finditer(text):
        line = m.group(1)
        line = re.sub(r"reputation\s*=\s*\{[^}]*\}", "", line)
        nums = {k: int(v) for k, v in NUM_RE.findall(line)}
        if "spell" not in nums:
            continue
        prof = None
        for pos, sl in tables:
            if pos < m.start():
                prof = sl
        bools = {k: v == "true" for k, v in BOOL_RE.findall(line)}
        strs = dict(STR_RE.findall(line))
        src = SOURCE_RE.search(line)
        out[nums["spell"]] = {
            "profession": prof, "skill": nums.get("skill"), "cost": nums.get("cost"),
            "teach": nums.get("teach"), "creates": nums.get("creates"),
            "bound": bools.get("bound", False),
            "sources": re.findall(r'"(\w+)"', src.group(1)) if src else [],
            # a faction the recipe is limited to, if any ("Alliance" / "Horde")
            "faction": strs.get("questFaction") or strs.get("vendorFaction")
            or strs.get("sourceFaction") or strs.get("faction"),
            "quest_faction": strs.get("questFaction"),
            "vendor_faction": strs.get("vendorFaction"),
            "rank": strs.get("rank"),
        }
    return out


def load(settings=None) -> dict:
    """{"spells": {spell id: entry}, "by_teach": {plan item: entry}, "path": folder or None}."""
    for base in forever_dirs(settings):
        folder = base / ADDON
        spells = {}
        for f in sorted(folder.glob("*.lua")):
            try:
                spells.update(parse_file(f.read_text(encoding="utf-8", errors="replace")))
            except OSError:
                continue
        if spells:
            by_teach = {e["teach"]: dict(e, spell=s) for s, e in spells.items() if e["teach"]}
            ranks = {}
            for e in spells.values():
                if e["rank"] in RANK_CAPS and e["profession"]:
                    ranks.setdefault(e["profession"], []).append(
                        {"rank": e["rank"], "at": e["skill"], "cap": RANK_CAPS[e["rank"]],
                         "cost": e["cost"], "how": "trainer" if "trainer" in e["sources"]
                         else (e["sources"] or ["?"])[0]})
            for v in ranks.values():
                v.sort(key=lambda r: r["cap"])
            return {"spells": spells, "by_teach": by_teach, "ranks": ranks, "path": str(folder)}
    return {"spells": {}, "by_teach": {}, "ranks": {}, "path": None}
