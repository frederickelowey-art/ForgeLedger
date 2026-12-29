"""Every vein mined, with its layer (owner's ask, 1.86.0), to find out whether veins share spawn groups: a few places with
one vein up at a time, the next one coming at another place of the group a few minutes after it's mined.

The owner swaps layers, and every layer has its own veins, so two veins say something about a group only when both were on
the same layer. The game hides which layer that is (the numbers in object ids are scrambled since 20 Nov 2026) but announces
every move to another, so "layer" here is a stay: the time from one move, zone change or loading screen to the next. The
addon (Minimap.lua) records "first swing:last swing:map:x:y:stay:object:spawn:name"; the rows are kept in veins.json.

Which places form a group isn't known. The TMB addon names groups (from a Classic server's database, its licence doesn't
let us pass them on), so they're read from the player's own install and only as the thing to be tested. Two places of one
"group" mined within moments of each other on one layer speak against it. Close pairs that are never of one group speak
for it: were the groups meaningless, a pair at two of n places would share one of k places (k - 1) in (n - 1) times.

    python -m fl.veins        prints how it stands
"""
from __future__ import annotations

import math
import re
import time
from itertools import combinations
from pathlib import Path

from . import store
from .orespots import WIDTH

FILE = "veins.json"
NEAR = 30               # yards from a group's place that count as that place
CLOSE = 180             # seconds between two veins that make a close pair
# TMB's name for a zone -> the map it's on
ZONES = {"burning": 1428, "azshara": 1447, "ungoro": 1449, "gorge": 1452, "frost": 1452, "epl": 1423}


def rows(raw) -> list[dict]:
    """The addon's strings -> dicts; bad ones are skipped."""
    out = []
    for r in (raw.values() if isinstance(raw, dict) else raw or []):
        bits = str(r).split(":", 8)
        if len(bits) != 9:
            continue
        try:
            v = {"first": int(bits[0]), "last": int(bits[1]), "map": int(bits[2]), "x": float(bits[3]), "y": float(bits[4])}
        except ValueError:
            continue
        # 1.86.0 wrote the scrambled "server-zone" there: worth nothing
        out.append({**v, "layer": bits[5] if bits[5].isdigit() else "", "object": bits[6], "spawn": bits[7], "name": bits[8]})
    return out


def _key(v: dict):
    if v["layer"] and v["spawn"]:
        return v["layer"], v["object"], v["spawn"]
    return v["name"], v["map"], v["x"], v["y"], v["first"]


def load() -> list[dict]:
    return store._load(FILE, [])


def add(new: list[dict]) -> int:
    """Keep these veins; one already there only gets its times widened. -> how many were new."""
    have = load()
    by = {_key(v): v for v in have}
    count, changed = 0, False
    for v in new:
        was = by.get(_key(v))
        if was is None:
            by[_key(v)] = v
            have.append(v)
            count += 1
        elif v["first"] < was["first"] or v["last"] > was["last"]:
            was["first"], was["last"], changed = min(was["first"], v["first"]), max(was["last"], v["last"]), True
    if count or changed:
        store._save(FILE, sorted(have, key=lambda v: v["first"]))
    return count


def tmb_groups(text: str) -> list[dict]:
    """TMB's RouteData.lua -> [{"map", "key", "pts": [(x, y) as 0-1]}], only groups it gives a shared timer."""
    out = []
    for zone, m in ZONES.items():
        start = re.search(rf"^local {zone}\s*=", text, re.M)
        if not start:
            continue
        end = re.compile(r"^local ", re.M).search(text, start.end())
        block = text[start.end():end.start() if end else len(text)]
        for g in re.finditer(r'key\s*=\s*"(\w+)".*?pts\s*=\s*\{((?:\s*\{[^{}]*\}\s*,?)+)', block, re.S):
            pts = [(float(a) / 100, float(b) / 100)
                   for a, b in re.findall(r"\{\s*([\d.]+)\s*,\s*([\d.]+)\s*\}", g[2])]
            out.append({"map": m, "key": g[1], "pts": pts})
    return out


def installed_groups(settings=None) -> list[dict]:
    from . import addon
    for wow in addon.wow_dirs(settings):
        path = Path(wow) / "Interface" / "AddOns" / "TMB" / "RouteData.lua"
        try:
            return tmb_groups(path.read_text("utf-8", errors="replace"))
        except OSError:
            continue
    return []


def place(v: dict, groups: list[dict]) -> tuple[str, int] | None:
    """The group's place a vein stood at: (group, which of its places)."""
    w, best = WIDTH.get(v["map"]), None
    for g in groups:
        if g["map"] != v["map"] or not w:
            continue
        for i, (x, y) in enumerate(g["pts"]):
            d = math.hypot((v["x"] - x) * w, (v["y"] - y) * w / 1.5)
            if d <= NEAR and (best is None or d < best[0]):
                best = d, (g["key"], i)
    return best[1] if best else None


def check(veins: list[dict], groups: list[dict], close: int = CLOSE) -> dict:
    """What the same-layer pairs say. gap = from the last swing at one vein to the first at the next.
    {"placed", "no_layer", "pairs", "same": [(gap, vein, vein)], "expected", "luck", "gaps": [(gap, group, vein, vein)]}:
    luck = the chance of this few pairs within one group if the groups meant nothing; gaps = per group and layer, from
    one vein to the next (at any place), the respawn is at most that long."""
    sizes: dict[tuple, int] = {(g["map"], g["key"]): len(g["pts"]) for g in groups}
    zone_total: dict[int, int] = {}
    for (m, _), n in sizes.items():
        zone_total[m] = zone_total.get(m, 0) + n
    known, no_layer = [], 0
    for v in sorted(veins, key=lambda v: v["first"]):
        p = place(v, groups)
        if p and v["layer"]:
            known.append((v, p))
        elif p:
            no_layer += 1
    pairs, same, chances = 0, [], []
    for (a, pa), (b, pb) in combinations(known, 2):
        gap = b["first"] - a["last"]
        if a["layer"] != b["layer"] or a["map"] != b["map"] or pa == pb or gap >= close:
            continue
        pairs += 1
        k, n = sizes[a["map"], pa[0]], zone_total[a["map"]]
        chances.append((k - 1) / (n - 1) if n > 1 else 1.0)
        if pa[0] == pb[0]:
            same.append((gap, a, b))
    # how likely is it to get at most this many within one group by luck (each pair its own chance)
    dist = [1.0]
    for c in chances:
        dist = [(dist[i] * (1 - c) if i < len(dist) else 0) + (dist[i - 1] * c if i else 0) for i in range(len(dist) + 1)]
    gaps, last = [], {}
    for v, p in known:
        was = last.get((v["layer"], v["map"], p[0]))
        if was:
            gaps.append((v["first"] - was["last"], p[0], was, v))
        last[v["layer"], v["map"], p[0]] = v
    return {"placed": len(known), "no_layer": no_layer, "pairs": pairs, "same": same, "expected": sum(chances),
            "luck": sum(dist[:len(same) + 1]) if pairs else 1.0, "gaps": sorted(gaps, key=lambda g: g[0])}


def report(veins: list[dict], groups: list[dict]) -> str:
    stays = {v["layer"] for v in veins if v["layer"]}
    out = [f"{len(veins)} veins recorded, over {len(stays)} stays on a layer."]
    if not groups:
        return out[0] + "\nNo groups to test: the TMB addon isn't installed."
    c = check(veins, groups)
    out.append(f"{c['placed']} at places TMB puts in a group, {c['no_layer']} more there without a layer (not used).")
    out.append(f"{c['pairs']} pairs mined under {CLOSE // 60} minutes apart on one layer: {len(c['same'])} in one group, "
               f"{c['expected']:.1f} expected if the groups meant nothing (luck: {c['luck']:.1%}).")
    for gap, a, b in c["same"]:
        out.append(f"  against: {gap} s from {a['name']} {time.strftime('%d %b %H:%M:%S', time.localtime(a['first']))} "
                   f"({a['x']:.1%}, {a['y']:.1%}) to {b['name']} ({b['x']:.1%}, {b['y']:.1%})")
    if c["gaps"]:
        out.append("shortest from one vein of a group to its next, same layer: "
                   + ", ".join(f"{g[0]} s ({g[1]})" for g in c["gaps"][:5]))
    return "\n".join(out)


if __name__ == "__main__":
    print(report(load(), installed_groups(store.load_settings())))
