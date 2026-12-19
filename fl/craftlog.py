"""Measuring Working Overtime from the crafts the addon records.

The game's tooltip ("increases your chance ... by 20%") doesn't say whether the bonus multiplies the
skill-up chance (x1.2) or adds to it (+20 points), and players report it doing little at all. The
addon records each craft: the skill before and after, the game's difficulty color and the
character's Overtime rank (fl/addon.craft_rows). Here every yellow or green craft made with
Overtime is scored against three readings, and the one that makes what happened likeliest wins.
"""
import math

from . import engine

READINGS = ("multiply", "add", "none")
MIN_CRAFTS = 100     # fewer than this and the answer is mostly luck
DECISIVE = math.log(20)  # the best reading must make the crafts 20x likelier than the next



def chance(reading: str, skill: int, yellow: int, gray: int, overtime: int) -> float:
    """Skill-up chance of one craft under a reading of Working Overtime."""
    if skill >= gray:
        return 0.0
    if skill < yellow or gray <= yellow:
        return 1.0
    base = (gray - skill) / (gray - yellow)
    bonus = max(0, min(5, overtime)) * engine.OVERTIME_PER_POINT
    if reading == "multiply":
        return min(1.0, base * (1 + bonus))
    if reading == "add":
        return min(1.0, base + bonus)
    return base


def spells(leveling_recipes: dict) -> dict:
    """leveling.json's recipes -> {spell id: (yellow, gray)}."""
    out = {}
    for rows in (leveling_recipes or {}).values():
        for r in rows:
            if r.get("spell") and r.get("yellow") is not None and r.get("gray") is not None:
                out[int(r["spell"])] = (int(r["yellow"]), int(r["gray"]))
    return out


def measure(crafts: list[dict], leveling_recipes: dict) -> dict:
    """-> {"n": crafts that count, "gains": skill-ups seen, "expect": {reading: skill-ups
    expected}, "loglik": {reading: log-likelihood}, "best": reading or None (not decided yet)}.

    Counts crafts made with Overtime (rank > 0) where the recipe was yellow or green: skill
    between its yellow and gray levels (Zephras), and the game's own color not orange or gray.
    Those are the only crafts where the readings differ."""
    levels = spells(leveling_recipes)
    n = gains = 0
    expect = dict.fromkeys(READINGS, 0.0)
    loglik = dict.fromkeys(READINGS, 0.0)
    for c in crafts:
        lv = levels.get(c.get("spell"))
        if not lv or (c.get("overtime") or 0) <= 0 or c.get("difficulty") in (0, 3):
            continue
        yellow, gray = lv
        s = c["before"]
        if not yellow <= s < gray:
            continue
        up = c["after"] > s
        n += 1
        gains += up
        for reading in READINGS:
            p = chance(reading, s, yellow, gray, c["overtime"])
            expect[reading] += p
            p = min(max(p, 1e-6), 1 - 1e-6)  # one surprise mustn't rule a reading out for good
            loglik[reading] += math.log(p if up else 1 - p)
    best = None
    if n >= MIN_CRAFTS:
        ranked = sorted(READINGS, key=lambda k: loglik[k], reverse=True)
        if loglik[ranked[0]] - loglik[ranked[1]] >= DECISIVE:
            best = ranked[0]
    return {"n": n, "gains": gains, "expect": expect, "loglik": loglik, "best": best}


def summary(m: dict) -> str:
    """One line for the Leveling tab."""
    old = ""
    if not m["n"]:
        return ("Measuring Working Overtime: no yellow or green crafts with Overtime recorded yet "
                "(the ForgeLedger addon records them in game)." + old)
    e = m["expect"]
    text = (f"Measuring Working Overtime: {m['n']} yellow/green crafts recorded, {m['gains']} gave "
            f"a point; expected {e['multiply']:.0f} if it multiplies, {e['add']:.0f} if it adds, "
            f"{e['none']:.0f} if it does nothing. ")
    if m["best"]:
        names = {"multiply": "multiplying", "add": "adding",
                 "none": "Overtime doing nothing (what the app uses since 1.27.0)"}
        text += f"So far that points to {names[m['best']]}."
    elif m["n"] < MIN_CRAFTS:
        text += f"Too few to tell yet ({MIN_CRAFTS} needed)."
    else:
        text += "Not clear yet."
    return text + old
