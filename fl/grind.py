"""The Grind spots tab (owner's ask, 1.44.0): farming sessions the addon saved when they ended (Farm.lua,
ForgeLedgerDB.farm), filed under the spot and the kind of farm they were.

A session as the addon saves it: t0 / t1 / dur (seconds), char, faction, level, cash (gold looted), quests (quest
gold), items (value of the drops then), vendor, mobs, n (items looted), xp, zone; loot = {item id: "n:value then
(total):vendor each:class:subclass:quality"}, names = {id: name}, kills = {mob name: n}, subs = {sub-zone: events},
zones = {zone: events}, casts = {spell name: n} (gathering / fishing / opening), inst = {instance: kills}.

The kind: Dungeon (kills inside an instance), Fishing, Gathering (mining / herbalism casts, or herbs and ore making
the value with few kills), Mob grinding (kills), else Other. The spot: the sub-zone where most happened (when it holds
at least 40% of it), else the zone; for kills also the mobs (the name most of them share, e.g. "Winterfall").
"""

from __future__ import annotations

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


def normalize(raw: dict) -> dict | None:
    """One session as parse_saved reads it -> plain JSON. None when it isn't one."""
    if not isinstance(raw, dict) or not raw.get("t1"):
        return None
    names = {str(k): str(v) for k, v in (raw.get("names") or {}).items()} if isinstance(raw.get("names"), dict) else {}
    loot = {}
    src = raw.get("loot") or {}
    if isinstance(src, dict):
        for iid, text in src.items():
            bits = (str(text).split(":") + [""] * 6)[:6]
            n = _num(bits[0])
            if n <= 0:
                continue
            loot[str(iid)] = {"n": n, "then": _num(bits[1]), "vendor": _num(bits[2]),
                              "cls": _num(bits[3], None), "sub": _num(bits[4], None),
                              "q": _num(bits[5], None), "name": names.get(str(iid), "")}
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
    }


def load() -> dict:
    return store._load(FILE, {"sessions": []})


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
    items: one row per item plus "Gold looted" / "Quest gold", with its share of the gold (at today's prices)."""
    dur = sum(s["dur"] for s in sessions)
    cash = sum(s["cash"] for s in sessions)
    quests = sum(s["quests"] for s in sessions)
    rows: dict[str, dict] = {}
    for s in sessions:
        for iid, e in s["loot"].items():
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
    for r in items:
        r["share"] = r["now"] / total_now if total_now else 0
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
            "items": items, "kills": kills, "looted": sum(s["n"] for s in sessions)}


def spots(sessions: list[dict]) -> dict[str, dict]:
    """{spot key: {"kind", "spot", "zone", "sub", "target", "sessions": [...]}}, sessions oldest first."""
    out: dict[str, dict] = {}
    for s in sorted(sessions, key=lambda s: s["t1"]):
        c = classify(s)
        g = out.setdefault(c["key"], {**c, "sessions": []})
        g["sessions"].append(s)
    return out


def taken_rows(raw) -> list[dict]:
    """ForgeLedgerDB.farm as parse_saved reads it -> normalized sessions."""
    if isinstance(raw, dict):
        raw = list(raw.values())
    return [x for x in (normalize(r) for r in (raw or [])) if x]

