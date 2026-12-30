"""Every vein mined, with its layer (owner's ask, 1.86.0), to find out one day whether veins share spawn groups: a few
places with one vein up at a time, the next one coming at another place of the group a few minutes after it's mined.

The owner swaps layers, and every layer has its own veins, so two veins say something about a group only when both were on
the same layer. The game hides which layer that is (the numbers in object ids are scrambled since 20 Nov 2026) but announces
every move to another, so "layer" here is a stay: the time from one move, zone change or loading screen to the next. The
addon (Minimap.lua) records "first swing:last swing:map:x:y:stay:object:spawn:name"; the rows are kept in veins.json.

1.86.0-1.94.0 compared them with the TMB addon's groups. Those come from Classic, so that's gone (owner's rule, 1.95.0):
groups may only come out of these records themselves.

    python -m fl.veins        prints how many there are
"""
from __future__ import annotations

from . import store

FILE = "veins.json"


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


def report(veins: list[dict]) -> str:
    stays = {v["layer"] for v in veins if v["layer"]}
    return f"{len(veins)} veins recorded, over {len(stays)} stays on a layer."


if __name__ == "__main__":
    print(report(load()))
