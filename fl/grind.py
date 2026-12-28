"""The Grind spots tab (owner's ask, 1.44.0): farming sessions the addon saved when they ended (Farm.lua,
ForgeLedgerDB.farm), filed under the spot and the kind of farm they were.

A session as the addon saves it: t0 / t1 / dur (seconds), char, faction, level, cash (gold looted), quests (quest
gold), items (value of the drops then), vendor, mobs, n (items looted), xp, zone; loot = {item id: "n:value then
(total):vendor each:class:subclass:quality"}, names = {id: name}, kills = {mob name: n}, subs = {sub-zone: events},
zones = {zone: events}, casts = {spell name: n} (gathering / fishing / opening), inst = {instance: kills}.

The kind: Dungeon (kills inside an instance), Fishing, Gathering (mining / herbalism casts, or herbs and ore making
the value with few kills), Mob grinding (kills), else Other. The spot: the sub-zone where most happened (when it holds
at least 40% of it), else the zone; for kills also the mobs (the name most of them share, e.g. "Winterfall").

Sources (owner's ask, 1.55.0): src = ["kind|id|name|n|opened|item=count=openings;..."], what each mob, vein, herb, chest
or fishing spot had in its loot window (item 0 = copper), info = {item id: "vendor:class:subclass:quality"}. A corpse
without loot can't be opened, so a mob's base for drop chances is its kills by name when the game gave them (it hides
them in dungeons), else the corpses looted. Sessions from before that have no "src".

Consumables (owner's ask, 1.60.0): used = {item id: "n:cost then (total):vendor:class:subclass:quality:bind"}, what was used
up during the session. A cost at its price when used, never at today's: totals ("now", "then") and gold an hour are after it.
"""

from __future__ import annotations

import datetime as dt

from . import store

FILE = "grind.json"

KINDS = ("Mob grinding", "Gathering", "Fishing", "Dungeon", "Other")
GATHER = {"Mining": "Mining", "Herb Gathering": "Herbalism", "Herbalism": "Herbalism"}
FISH = {"Fishing"}
# item class 7 (Trade Goods) subclasses: 7 Metal & Stone, 9 Herb
GATHER_SUB = {7: "Mining", 9: "Herbalism"}


def _num(v, default=0):
    try:
        return int(float(v))
    except (TypeError, ValueError):
        return default


def _counts(v) -> dict:
    if isinstance(v, list):
        v = {i + 1: x for i, x in enumerate(v)}
    if not isinstance(v, dict):
        return {}
    return {str(k): _num(n) for k, n in v.items() if _num(n) > 0}


SOURCE_KINDS = {"mob": ("Mob", "looted"), "skin": ("Skinned / harvested", "skinned"), "vein": ("Vein", "mined"),
                "herb": ("Herb", "picked"), "fish": ("Fishing", "catches"), "chest": ("Chest / object", "opened"),
                "item": ("Opened item", "opened")}


def _sources(raw, info, names: dict) -> list[dict] | None:
    """The saved "src" rows -> [{"k", "id", "name", "n", "o", "items": {item id: [count, openings, vendor, quality,
    name]}}]; None when the session has none recorded."""
    if raw is None:
        return None
    out = []
    for row in (raw.values() if isinstance(raw, dict) else raw if isinstance(raw, list) else []):
        p = str(row).split("|")
        if len(p) != 6 or p[0] not in SOURCE_KINDS:
            continue
        items = {}
        for part in p[5].split(";"):
            b = part.split("=")
            if len(b) != 3 or _num(b[1]) <= 0:
                continue
            m = (str(info.get(_num(b[0]), info.get(b[0], ""))) .split(":") + [""] * 4)[:4]
            items[str(_num(b[0]))] = [_num(b[1]), _num(b[2]), _num(m[0]), _num(m[3], None), names.get(b[0], "")]
        out.append({"k": p[0], "id": _num(p[1]), "name": p[2], "n": _num(p[3]), "o": _num(p[4]), "items": items})
    return out


def _rolls(raw, info, names: dict) -> list[dict] | None:
    """The saved "rolls" rows ("boss|name|item|won|state", 1.56.0): every drop the group rolled on -> [{"boss", "from",
    "id", "name", "won", "cls", "q", "vendor"}]; None when the session has none recorded (an older addon)."""
    if raw is None:
        return None
    out = []
    for row in (raw.values() if isinstance(raw, dict) else raw if isinstance(raw, list) else []):
        p = str(row).split("|")
        if len(p) != 5 or not _num(p[2]):
            continue
        m = (str(info.get(_num(p[2]), info.get(p[2], ""))).split(":") + [""] * 4)[:4]
        out.append({"boss": p[0] == "1", "from": p[1], "id": _num(p[2]), "name": names.get(p[2], ""),
                    "won": p[3] == "1", "cls": _num(m[1], None), "q": _num(m[3], None), "vendor": _num(m[0])})
    return out


def boss_gear(s: dict) -> tuple[int, int] | None:
    """(pieces won, pieces dropped): the gear bosses dropped that the group rolled on. None when none was recorded."""
    gear = [r for r in s.get("rolls") or [] if r["boss"] and r["cls"] in GEAR]
    return (sum(r["won"] for r in gear), len(gear)) if gear else None


# Tarnished Undermine Real: a currency on Forever (3469), kept with the drops under its old item id. Worth no gold,
# but always shown (owner's ask, 1.57.0); everything else worth nothing is left out.
REAL = "226404"


def worthless(sessions: list[dict], price) -> set[str]:
    """Item ids left out: worth nothing now and nothing when they were looted, in every session. Never reals."""
    worth: dict[str, bool] = {}
    for s in sessions:
        for iid, e in s["loot"].items():
            worth[iid] = worth.get(iid, False) or bool(e["then"] or each_now(e, price(int(iid))))
    return {i for i, v in worth.items() if not v and i != REAL}


def _used(raw, names: dict) -> list[dict] | None:
    """The saved "used" table -> [{"id", "name", "n", "cost"}], dearest first; None from an addon before 1.45.0."""
    if raw is None:
        return None
    out = []
    for iid, text in (raw.items() if isinstance(raw, dict) else []):
        bits = str(text).split(":") + [""]
        if _num(bits[0]) > 0:
            out.append({"id": _num(iid), "name": names.get(str(iid), ""), "n": _num(bits[0]), "cost": _num(bits[1])})
    return sorted(out, key=lambda u: -u["cost"])


def spent(s: dict) -> int:
    """What the consumables used in a session cost."""
    return sum(u["cost"] for u in s.get("used") or [])


def used_rows(sessions: list[dict]) -> list[dict]:
    """The consumables used over sessions, one row an item, dearest first."""
    rows: dict[int, dict] = {}
    for s in sessions:
        for u in s.get("used") or []:
            r = rows.setdefault(u["id"], {"id": u["id"], "name": "", "n": 0, "cost": 0})
            r["n"] += u["n"]
            r["cost"] += u["cost"]
            r["name"] = r["name"] or u["name"]
    return sorted(rows.values(), key=lambda r: -r["cost"])


def normalize(raw: dict) -> dict | None:
    """One session as parse_saved reads it -> plain JSON. None when it isn't one."""
    if not isinstance(raw, dict) or not raw.get("t1"):
        return None
    names = {str(k): str(v) for k, v in (raw.get("names") or {}).items()} if isinstance(raw.get("names"), dict) else {}
    loot = {}
    src = raw.get("loot") or {}
    if isinstance(src, dict):
        for iid, text in src.items():
            bits = (str(text).split(":") + [""] * 7)[:7]
            n = _num(bits[0])
            if n <= 0:
                continue
            loot[str(iid)] = {"n": n, "then": _num(bits[1]), "vendor": _num(bits[2]),
                              "cls": _num(bits[3], None), "sub": _num(bits[4], None),
                              "q": _num(bits[5], None), "bind": _num(bits[6], None),    # 1 pickup, 2 equip (1.56.0)
                              "name": names.get(str(iid), "")}
    reals = _num(raw["reals"]) if raw.get("reals") is not None else None      # None: an addon before 1.43.0
    if reals:
        loot[REAL] = {"n": reals, "then": 0, "vendor": 0, "cls": 12, "sub": 0, "q": 2, "bind": None,
                      "name": "Tarnished Undermine Real"}
    t0, t1 = _num(raw.get("t0")), _num(raw.get("t1"))
    char = str(raw.get("char") or "?")
    return {
        "id": f"{char}|{t0}|{t1}", "char": char, "faction": raw.get("faction"), "level": _num(raw.get("level")),
        "t0": t0, "t1": t1, "dur": _num(raw.get("dur")), "cash": _num(raw.get("cash")),
        "quests": _num(raw.get("quests")), "items": _num(raw.get("items")), "vendor": _num(raw.get("vendor")),
        "mobs": _num(raw.get("mobs")), "n": _num(raw.get("n")), "xp": _num(raw.get("xp")),
        "zone": raw.get("zone") or "", "loot": loot, "kills": _counts(raw.get("kills")),
        "subs": _counts(raw.get("subs")), "zones": _counts(raw.get("zones")),
        "casts": _counts(raw.get("casts")), "inst": _counts(raw.get("inst")),
        "reals": reals, "used": _used(raw.get("used"), names), "rolls": _rolls(raw.get("rolls"), raw.get("info") if isinstance(raw.get("info"), dict) else {}, names),
        "rares": sorted({int(_num(i)) for i in (raw["rares"].values() if isinstance(raw.get("rares"), dict)
                                                else raw.get("rares") or [])} - {0}),       # 1.71.0
        "src": _sources(raw.get("src"), raw.get("info") if isinstance(raw.get("info"), dict) else {}, names),
    }


HOUR, NEAR_HOUR = 3600, 60


def round_hour(dur: int) -> int:
    """A session that ended within a minute of a full hour counts as that hour (owner's ask, 1.75.0)."""
    hours = round(dur / HOUR)
    return hours * HOUR if hours and abs(dur - hours * HOUR) <= NEAR_HOUR else dur


def load() -> dict:
    data = store._load(FILE, {"sessions": []})
    for s in data["sessions"]:
        s["dur"] = round_hour(s["dur"])
    return data


def add(sessions: list[dict]) -> int:
    """Keep new sessions (by character, start and end). -> how many were new."""
    data = load()
    have = {s["id"] for s in data["sessions"]}
    new = [s for s in sessions if s and s["id"] not in have]
    if new:
        data["sessions"] = sorted(data["sessions"] + new, key=lambda s: s["t1"])
        store._save(FILE, data)
    return len(new)


def forget(session_ids) -> int:
    """Delete sessions by id: one id, or several (a whole spot is its sessions). -> how many were deleted."""
    ids = {session_ids} if isinstance(session_ids, str) else set(session_ids)
    data = load()
    keep = [s for s in data["sessions"] if s["id"] not in ids]
    n = len(data["sessions"]) - len(keep)
    if n:
        data["sessions"] = keep
        store._save(FILE, data)
    return n


def _top(counts: dict) -> tuple[str | None, float]:
    if not counts:
        return None, 0.0
    k = max(counts, key=lambda x: counts[x])
    return k, counts[k] / max(1, sum(counts.values()))


def mob_group(kills: dict) -> str:
    """What was killed: the first word most of the kills share ("Winterfall" for Winterfall Shaman, Ursa,
    Den Watcher), else the most killed mob."""
    if not kills:
        return ""
    total = sum(kills.values())
    by_word: dict[str, int] = {}
    for name, n in kills.items():
        w = name.split(" ")[0]
        by_word[w] = by_word.get(w, 0) + n
    word, n = max(by_word.items(), key=lambda kv: kv[1])
    distinct = sum(1 for name in kills if name.split(" ")[0] == word)
    if n / total >= 0.5 and distinct > 1:
        return word
    return max(kills, key=lambda k: kills[k])


def classify(s: dict) -> dict:
    """-> {"kind", "spot", "zone", "sub", "target", "key"}"""
    mobs = s.get("mobs") or 0
    casts = s.get("casts") or {}
    gather: dict[str, int] = {}
    for name, n in casts.items():
        if name in GATHER:
            gather[GATHER[name]] = gather.get(GATHER[name], 0) + n
    fish = sum(n for name, n in casts.items() if name in FISH)
    # without casts (other spell names): herbs and ore making most of the drops' value with few kills
    if not gather:
        val: dict[str, int] = {}
        total = 0
        for e in (s.get("loot") or {}).values():
            total += e["then"]
            if e.get("cls") == 7 and e.get("sub") in GATHER_SUB:
                val[GATHER_SUB[e["sub"]]] = val.get(GATHER_SUB[e["sub"]], 0) + e["then"]
        if total and sum(val.values()) / total >= 0.6 and mobs < 10:
            gather = {k: 5 for k in val}
    zone, _ = _top(s.get("zones") or {})
    zone = zone or s.get("zone") or "Unknown zone"
    sub, share = _top(s.get("subs") or {})
    sub = sub if share >= 0.4 and sub != zone else ""
    inst, _ = _top(s.get("inst") or {})
    target = ""
    if inst:
        kind, place = "Dungeon", inst
        target = mob_group(s.get("kills") or {})
    elif fish >= 5 and fish >= mobs:
        kind, place = "Fishing", sub or zone
    elif gather and sum(gather.values()) >= 5 and sum(gather.values()) >= mobs / 2:
        kind, place = "Gathering", zone
        target = " & ".join(sorted(gather, key=lambda k: -gather[k]))
    elif mobs >= 5:
        kind, place = "Mob grinding", sub or zone
        target = mob_group(s.get("kills") or {})
    else:
        kind, place = "Other", sub or zone
    return {"kind": kind, "spot": place, "zone": zone, "sub": sub, "target": target,
            "key": "|".join((kind, zone, place, target))}


def each_now(e: dict, ah: int | None) -> int:
    """What one of a looted item is worth now: the higher of its vendor price and ForgeLedger's auction price
    (as the addon valued it then); gray items at the vendor's."""
    if e.get("q") == 0:
        return e.get("vendor") or 0
    return max(e.get("vendor") or 0, ah or 0)


def stats(sessions: list[dict], price) -> dict:
    """Totals over sessions; price(item id) -> ForgeLedger's auction price now (copper) or None.
    items: one row per item plus "Gold looted" / "Quest gold", with its share of the gold (at today's prices).
    now, then and the gold an hour are after the consumables used (spent; used: a row per item)."""
    dur = sum(s["dur"] for s in sessions)
    cash = sum(s["cash"] for s in sessions)
    quests = sum(s["quests"] for s in sessions)
    rows: dict[str, dict] = {}
    skip = worthless(sessions, price)
    for s in sessions:
        for iid, e in s["loot"].items():
            if iid in skip:
                continue
            r = rows.get(iid)
            if not r:
                r = rows[iid] = {"id": int(iid), "name": e.get("name") or "", "n": 0, "then": 0, "vendor": e.get("vendor"),
                                 "q": e.get("q"), "cls": e.get("cls"), "sub": e.get("sub")}
            r["n"] += e["n"]
            r["then"] += e["then"]
            r["name"] = r["name"] or e.get("name") or ""
    for r in rows.values():
        ah = price(r["id"])
        r["listed"] = ah is not None
        r["each_now"] = each_now(r, ah)
        r["now"] = r["each_now"] * r["n"]
        r["each_then"] = r["then"] / r["n"] if r["n"] else 0
    items = sorted(rows.values(), key=lambda r: (-r["now"], -r["n"]))
    if cash:
        items.append({"id": 0, "name": "Gold looted", "n": None, "then": cash, "now": cash, "each_now": None,
                      "each_then": None, "money": True})
    if quests:
        items.append({"id": -1, "name": "Quest gold", "n": None, "then": quests, "now": quests, "each_now": None,
                      "each_then": None, "money": True})
    total_now = sum(r["now"] for r in items)
    total_then = sum(r["then"] for r in items)
    hours = dur / 3600 if dur else 0
    gross, cost = total_now, sum(spent(s) for s in sessions)
    total_now -= cost
    total_then -= cost
    for r in items:
        r["share"] = r["now"] / gross if gross else 0
        r["per_hour"] = (r["n"] / hours) if (hours and r.get("n")) else None
    items.sort(key=lambda r: -r["now"])
    mobs = sum(s["mobs"] for s in sessions)
    xp = sum(s["xp"] for s in sessions)
    kills: dict[str, int] = {}
    for s in sessions:
        for name, n in s["kills"].items():
            kills[name] = kills.get(name, 0) + n
    return {"sessions": len(sessions), "dur": dur, "cash": cash, "quests": quests, "now": total_now,
            "then": total_then, "gph_now": total_now / hours if hours else None,
            "gph_then": total_then / hours if hours else None, "mobs": mobs,
            "mobs_ph": mobs / hours if hours else None, "xp": xp, "xp_ph": xp / hours if hours else None,
            "items": items, "spent": cost, "used": used_rows(sessions), "kills": kills, "looted": sum(s["n"] for s in sessions)}


def sources(sessions: list[dict], price) -> list[dict]:
    """What dropped what over sessions, most valuable source first (at today's prices):
    [{"k", "id", "name", "n", "o", "base", "killed", "now", "count", "each", "items": [{"id", "name", "n", "chance", "per",
    "each_now", "now", "listed", "money", "share"}]}]. base = what a drop chance is out of: kills for a mob the
    game named, the corpses looted otherwise, and for veins and the like the times opened."""
    out: dict[tuple, dict] = {}
    names: dict[tuple, str] = {}
    for s in sessions:
        for e in s.get("src") or []:
            if e["name"]:
                names[(e["k"] in ("mob", "skin"), e["id"])] = e["name"]
    for s in sessions:
        for e in s.get("src") or []:
            name = e["name"] or (names.get((e["k"] in ("mob", "skin"), e["id"]), "") if e["id"] else "")
            # several creature ids can share a name (levels); kills are known by name only
            key = (e["k"], name or e["id"])
            g = out.setdefault(key, {"k": e["k"], "id": e["id"], "name": name, "n": 0, "o": 0, "killed": 0,
                                     "base": 0, "items": {}, "ids": set(), "_s": {}})
            g["ids"].add(e["id"])
            g["n"] += e["n"]
            g["o"] += e["o"]
            g["_s"].setdefault(s["id"], [0, (s.get("kills") or {}).get(name, 0) if e["k"] == "mob" else 0])[0] += \
                e["n"] if e["k"] == "mob" else e["o"]
            for iid, (n, times, vendor, q, iname) in e["items"].items():
                r = g["items"].setdefault(iid, {"id": int(iid), "name": "", "n": 0, "times": 0, "vendor": vendor, "q": q})
                r["n"] += n
                r["times"] += times
                r["name"] = r["name"] or iname
    rows = []
    keep = {REAL} | {i for s in sessions for i, e in s["loot"].items() if e["then"]}
    for g in out.values():
        per_session = g.pop("_s").values()
        g["killed"] = sum(k for _, k in per_session)
        g["base"] = sum(max(n, k) for n, k in per_session)
        items = list(g["items"].values())
        for r in items:
            r["money"] = r["id"] == 0
            if r["money"]:
                r["name"], r["now"], r["each_now"], r["listed"] = "Gold", r["n"], None, True
            else:
                ah = price(r["id"])
                r["listed"] = ah is not None
                r["each_now"] = each_now(r, ah)
                r["now"] = r["each_now"] * r["n"]
            r["chance"] = min(1.0, r["times"] / g["base"]) if g["base"] else None
            r["per"] = r["n"] / g["base"] if g["base"] else None
        items = [r for r in items if r["now"] or str(r["id"]) in keep]        # worth nothing: left out
        g["now"] = sum(r["now"] for r in items)
        # the average value is per vein, not per swing at it
        g["count"] = g["n"] if g["k"] == "vein" else g["base"]
        g["each"] = g["now"] / g["count"] if g["count"] else 0
        for r in items:
            r["share"] = r["now"] / g["now"] if g["now"] else 0
        g["items"] = sorted(items, key=lambda r: (-r["now"], -r["n"]))
        g["label"] = g["name"] or (f"{SOURCE_KINDS[g['k']][0]} #{g['id']}" if g["id"] else SOURCE_KINDS[g["k"]][0])
        rows.append(g)
    rows.sort(key=lambda g: (-g["now"], g["label"]))
    return rows


def sort_sources(groups: list[dict], key: str, desc: bool) -> list[dict]:
    """sources() and the items in each, in the Farm view's order. key: a column there ("each" = the average value of a
    kill or an opening; an item's is its part of that). Columns only items have order the sources by what they're
    worth."""
    def item(r):
        if key == "item":
            return r["name"].lower()
        v = r.get("now" if key in ("each", "share") else key)
        return float("-inf") if v is None else v

    def source(g):
        return g["label"].lower() if key == "item" else g["count"] if key == "n" else g["each"] if key == "each" \
            else g["now"]
    out = [{**g, "items": sorted(g["items"], key=item, reverse=desc)} for g in groups]
    return sorted(out, key=source, reverse=desc if key in ("item", "n", "each", "now", "share") else True)


TRASH_SHARE = 0.03      # a mob bringing less of a spot's gold than this isn't why you go there


def source_key(g: dict) -> str:
    return f"{g['k']}:{g['label']}"


def mob_groups(groups: list[dict], rares, moved: dict | None = None) -> dict[str, str]:
    """{source key: "main" / "rare" / "trash"} for sources() of a whole spot. A rare is one whatever it dropped (a lucky
    kill isn't a reason for the route); other mobs under TRASH_SHARE of the gold are trash; veins, chests and the
    like are always "main". moved = the player's own choices, which win."""
    total = sum(g["now"] for g in groups)
    out = {}
    for g in groups:
        k = source_key(g)
        kind = "main"
        if g["k"] == "mob":
            if g["ids"] & set(rares):
                kind = "rare"
            elif not total or g["now"] / total < TRASH_SHARE:
                kind = "trash"
            kind = (moved or {}).get(k, kind)
        out[k] = kind
    return out


def chances(groups: list[dict]) -> dict[int, dict]:
    """From sources(): {item id: {"chance", "by": [(source label, chance)]}}; chance = how often it dropped from the
    things that drop it, by = each of them, likeliest first."""
    out: dict[int, dict] = {}
    for g in groups:
        for r in g["items"]:
            if r["chance"] is None or r["money"]:
                continue
            e = out.setdefault(r["id"], {"t": 0, "b": 0, "by": []})
            e["t"] += r["times"]
            e["b"] += g["base"]
            e["by"].append((g["label"], r["chance"]))
    return {i: {"chance": min(1.0, e["t"] / e["b"]), "by": sorted(e["by"], key=lambda x: -x[1])}
            for i, e in out.items() if e["b"]}


GEAR = (2, 4)           # item classes: Weapon, Armor


def gear_column(iid: str, e: dict, bind=None, on_ah: bool = False) -> str | None:
    """The combined column a looted piece of gear goes in: "boe" or "bop"; None when it isn't gear. The bind comes
    from the addon, else Blizzard's API (bind: "ON_EQUIP" / "ON_ACQUIRE"); when neither knows, something ever on
    the auction house isn't soulbound, and of the rest only blue and better pieces are taken as soulbound."""
    if e.get("cls") not in GEAR:
        return None
    if e.get("bind") in (1, 2):
        return "bop" if e["bind"] == 1 else "boe"
    if bind in ("ON_EQUIP", "ON_ACQUIRE"):
        return "bop" if bind == "ON_ACQUIRE" else "boe"
    return "bop" if (e.get("q") or 0) >= 3 and not on_ah else "boe"


def net_each(vendor: int, ah: int | None, cut: float) -> int:
    """What one brings in: the auction price after the house's cut, or the vendor's price when that's more."""
    return max(vendor or 0, int((ah or 0) * (1 - cut)))


def runs(sessions: list[dict], price, cut: float = 0.05, binds: dict | None = None, seen_on_ah=None) -> dict:
    """The Items view (owner's ask, 1.56.0): one row per session and a column per item, gear combined by how it
    binds, plus the average run. -> {"cols": [{"key", "name", "id", "n", "avg", "in", "now", "net", "then",
    "each_now", "listed", "q", "pieces"}], "rows": [run], "avg": run or None}, reals first, then the most valuable column, newest
    run first; a run = {"id", "t0", "char", "dur", "cash", "quests", "now", "gph", "cells": {key: count},
    "worth": {key: copper}}. now = drops at today's prices + gold looted (+ quest gold)
    - consumables used ("spent"), as in stats()."""
    binds = binds or {}
    cols: dict[str, dict] = {}
    rows = []
    skip = worthless(sessions, price)
    for s in sorted(sessions, key=lambda s: -s["t1"]):
        run = {"id": s["id"], "t0": s["t0"], "char": s["char"], "dur": s["dur"], "cash": s["cash"],
               "quests": s["quests"], "cells": {}, "worth": {}, "gear": boss_gear(s), "spent": spent(s)}
        run["luck"] = run["gear"][0] / run["gear"][1] if run["gear"] else None       # share of boss gear won
        for iid, e in s["loot"].items():
            if iid in skip:
                continue
            ah = None if e.get("q") == 0 else price(int(iid))
            each = each_now(e, ah)
            key = gear_column(iid, e, binds.get(iid), ah is not None or bool(seen_on_ah and seen_on_ah(iid))) or iid
            c = cols.get(key)
            if not c:
                c = cols[key] = {"key": key, "id": None if key in ("boe", "bop") else int(iid), "n": 0, "in": 0,
                                 "now": 0, "net": 0, "then": 0, "each_now": each, "listed": ah is not None,
                                 "q": e.get("q"), "pieces": {},
                                 "name": {"boe": "Bind on equip gear", "bop": "Soulbound gear"}.get(key) or e["name"]}
            if key not in run["cells"]:
                c["in"] += 1
            c["name"] = c["name"] or e["name"]
            c["n"] += e["n"]
            c["now"] += each * e["n"]
            c["net"] += net_each(e.get("vendor") or 0, ah, cut) * e["n"]
            c["then"] += e["then"]
            p = c["pieces"].setdefault(iid, {"id": int(iid), "name": e["name"], "n": 0, "now": 0, "q": e.get("q")})
            p["n"] += e["n"]
            p["now"] += each * e["n"]
            run["cells"][key] = run["cells"].get(key, 0) + e["n"]
            run["worth"][key] = run["worth"].get(key, 0) + each * e["n"]
        run["now"] = sum(run["worth"].values()) + run["cash"] + run["quests"] - run["spent"]
        run["gph"] = run["now"] * 3600 / run["dur"] if run["dur"] else None
        rows.append(run)
    n = len(rows)
    out = sorted(cols.values(), key=lambda c: (c["key"] != REAL, -c["now"], -c["n"], c["name"]))
    for c in out:
        of = sum(1 for s in sessions if s.get("reals") is not None) if c["key"] == REAL else n
        c["avg"] = c["n"] / max(1, of)                       # reals: per run that recorded them
        c["pieces"] = sorted(c["pieces"].values(), key=lambda p: -p["now"])
    avg = None
    if n:
        mean = {k: sum(r[k] for r in rows) / n for k in ("dur", "cash", "quests", "now", "spent")}
        gear = [r["gear"] for r in rows if r["gear"]]
        won, dropped = sum(g[0] for g in gear), sum(g[1] for g in gear)
        avg = {"id": None, "gear": (won, dropped) if gear else None, "luck": won / dropped if dropped else None, "t0": None, "char": "", **mean,
               "gph": mean["now"] * 3600 / mean["dur"] if mean["dur"] else None,
               "cells": {c["key"]: c["avg"] for c in out}, "worth": {c["key"]: c["now"] / n for c in out}}
    return {"cols": out, "rows": rows, "avg": avg}


def count_text(n: float, runs: int = 1) -> str:
    """A count, or its average over runs sessions: "34", "11.3", "0.33"."""
    v = n / max(1, runs)
    return f"{v:,.0f}" if v == int(v) or v >= 100 else f"{v:.1f}" if v >= 1 else f"{v:.2f}"


def source_text(g: dict, runs: int = 1) -> str:
    """"57 killed, 41 looted" / "12 veins, mined 30 times" / "8 opened"; an average session's with runs."""
    def c(n):
        return count_text(n, runs)
    if g["k"] == "mob":
        return (f"{c(g['killed'])} killed, " if g["killed"] else "") + f"{c(g['n'])} looted"
    if g["k"] == "vein":
        t = f"{c(g['n'])} vein{'s' if c(g['n']) != '1' else ''}"
        return t + (f", mined {c(g['o'])} times" if g["o"] != g["n"] else "")
    return f"{c(g['o'])} {SOURCE_KINDS[g['k']][1]}"


def spots(sessions: list[dict]) -> dict[str, dict]:
    """{spot key: {"kind", "spot", "zone", "sub", "target", "sessions": [...]}}, sessions oldest first."""
    out: dict[str, dict] = {}
    for s in sorted(sessions, key=lambda s: s["t1"]):
        c = classify(s)
        g = out.setdefault(c["key"], {**c, "sessions": []})
        g["sessions"].append(s)
    return out


SHORT = 600             # sessions under 10 minutes say little about gold an hour: left out of that record and the spread


def quantile(values: list[float], q: float) -> float:
    """Linear between the sorted values (q 0.5 = the median)."""
    v = sorted(values)
    at = (len(v) - 1) * q
    i = int(at)
    return v[i] + (v[min(i + 1, len(v) - 1)] - v[i]) * (at - i)


def streaks(days: set[int], today: int) -> tuple[int, int]:
    """(longest run of days in a row, the run still going): day numbers; one that reached yesterday still counts."""
    best = run = 0
    last = None
    for d in sorted(days):
        run = run + 1 if last is not None and d == last + 1 else 1
        best, last = max(best, run), d
    return best, run if last is not None and last >= today - 1 else 0


def overview(sessions: list[dict], price, now: float, bars: int = 45, least_days: int = 14) -> dict | None:
    """The Overview (owner's ask, 1.59.0, after a farm tracker they use in another game), everything at today's prices
    as in stats(). None without sessions. ->
    total (after the consumables used, spent), dur, gph, sessions, days (days farmed); line = [(time, gold so far)], from 0 at the first session's start;
    bars = [{"from", "to" (day numbers), "now", "dur", "gph", "sessions", "days"}] over the whole time;
    spots = [{"key", "spot", "target", "kind", "zone", "now", "share", "dur", "gph", "sessions", "icon" (its best
    drop's item id), "box"}], most gold first; box = {"n", "values", "lo", "q1", "mid", "q3", "hi"} of gold an hour per
    session of 10+ minutes, None without one; records = {"session", "gph", "long", "day", "streak", "current"};
    drops = stats()'s item rows with worth, most valuable first."""
    if not sessions:
        return None
    sessions = sorted(sessions, key=lambda s: s["t1"])
    st = stats(sessions, price)
    one = {}
    for s in sessions:
        v = stats([s], price)["now"]
        one[s["id"]] = {"s": s, "now": v, "gph": v * 3600 / s["dur"] if s["dur"] else None,
                        "day": dt.date.fromtimestamp(s["t0"]).toordinal()}
    line, total = [(sessions[0]["t0"], 0)], 0
    for s in sessions:
        total += one[s["id"]]["now"]
        line.append((s["t1"], total))

    today = dt.date.fromtimestamp(now).toordinal()
    days: dict[int, dict] = {}
    for o in one.values():
        d = days.setdefault(o["day"], {"now": 0, "dur": 0, "sessions": 0})
        d["now"] += o["now"]
        d["dur"] += o["s"]["dur"]
        d["sessions"] += 1
    last = max(today, max(days))
    span = max(least_days, last - min(days) + 1)
    each = -(-span // bars)
    n = -(-span // each)
    start = last - n * each + 1
    out = [{"from": start + i * each, "to": start + (i + 1) * each - 1, "now": 0, "dur": 0, "sessions": 0, "days": 0}
           for i in range(n)]
    for d, v in days.items():
        b = out[(d - start) // each]
        for k in ("now", "dur", "sessions"):
            b[k] += v[k]
        b["days"] += 1
    for b in out:
        b["gph"] = b["now"] * 3600 / b["dur"] if b["dur"] else 0

    rows = []
    for key, g in spots(sessions).items():
        gs = stats(g["sessions"], price)
        rates = [one[s["id"]]["gph"] for s in g["sessions"] if s["dur"] >= SHORT]
        best = next((r for r in gs["items"] if not r.get("money") and r["now"]), None)
        rows.append({"key": key, "spot": g["spot"], "target": g["target"], "kind": g["kind"], "zone": g["zone"],
                     "now": gs["now"], "share": gs["now"] / total if total > 0 else 0, "dur": gs["dur"],
                     "gph": gs["gph_now"], "sessions": len(g["sessions"]), "icon": best["id"] if best else None,
                     "box": {"n": len(rates), "values": sorted(rates), "lo": min(rates), "q1": quantile(rates, .25),
                             "mid": quantile(rates, .5), "q3": quantile(rates, .75), "hi": max(rates)}
                     if rates else None})
    rows.sort(key=lambda r: (-r["now"], r["spot"]))

    where = {s["id"]: classify(s)["key"] for s in sessions}
    place = {r["key"]: r for r in rows}

    def rec(o):
        r = place[where[o["s"]["id"]]]
        return {"id": o["s"]["id"], "key": r["key"], "spot": r["spot"], "icon": r["icon"], "t0": o["s"]["t0"],
                "dur": o["s"]["dur"], "now": o["now"], "gph": o["gph"]}
    timed = [o for o in one.values() if o["s"]["dur"] >= SHORT]
    top_day = max(days, key=lambda d: days[d]["now"])
    longest, current = streaks(set(days), today)
    return {"total": total, "spent": st["spent"], "dur": st["dur"], "gph": st["gph_now"], "sessions": len(sessions), "days": len(days),
            "line": line, "bars": out, "spots": rows,
            "records": {"session": rec(max(one.values(), key=lambda o: o["now"])),
                        "gph": rec(max(timed, key=lambda o: o["gph"])) if timed else None,
                        "long": rec(max(one.values(), key=lambda o: o["s"]["dur"])),
                        "day": {"day": top_day, **days[top_day]}, "streak": longest, "current": current},
            "drops": [r for r in st["items"] if not r.get("money") and r["now"]]}


def spot_trend(sessions: list[dict], price) -> dict:
    """One spot's cards (owner's ask, 1.59.0): its totals and a point per session, oldest first. The pace is mobs an
    hour, or items looted an hour where hardly anything is killed (gathering, fishing). ->
    {"now", "dur", "gph", "sessions", "pace", "pace_of": "Mobs" / "Items looted", "points": [{"id", "t0", "now",
    "dur", "gph", "pace"}]}"""
    st = stats(sessions, price)
    kinds = {classify(s)["kind"] for s in sessions}
    field = "mobs" if st["mobs"] and not kinds & {"Gathering", "Fishing"} else "n"

    def rate(v, dur):
        return v * 3600 / dur if dur else None
    points = []
    for s in sorted(sessions, key=lambda s: s["t1"]):
        now = stats([s], price)["now"]
        points.append({"id": s["id"], "t0": s["t0"], "now": now, "dur": s["dur"], "gph": rate(now, s["dur"]),
                       "pace": rate(s[field], s["dur"])})
    return {"now": st["now"], "spent": st["spent"], "dur": st["dur"], "gph": st["gph_now"], "sessions": len(points), "points": points,
            "pace": rate(sum(s[field] for s in sessions), st["dur"]),
            "pace_of": "Mobs" if field == "mobs" else "Items looted"}


def taken_rows(raw) -> list[dict]:
    """ForgeLedgerDB.farm as parse_saved reads it -> normalized sessions."""
    if isinstance(raw, dict):
        raw = list(raw.values())
    return [x for x in (normalize(r) for r in (raw or [])) if x]

