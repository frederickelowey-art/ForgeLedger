"""Where players have seen ore in WoW Forever, for the addon's ore spots and routes. Forever only, never Classic (owner's
rule, 1.95.0): no list that mixes the two is used, whatever it's called. ForeverDB (foreverdb.net) keeps them apart: in its
addon's Gather.lua "c" is Classic's spawn points and "f" is what players saw in Forever. Only "f" is read here.
Since 1.96.0 two more, both only what addons recorded while people played Forever:
- EG Link output (github.com/JIVESCORP/eg-link-output-wowf, CC BY 4.0): "approached" = where players stood at a vein, a file
  for each game build. Only the released game's builds ("wowf"), not the beta's.
- Everloot's public records (everloot.app/docs/api/corpus-public, CC BY-SA 4.0): every vein looted, with place and date.
  ~96 pages, and they allow a few dozen an hour, so it's read some pages at a time and then round again.
ForeverDB is GPL-3.0, credit "Data from ForeverDB.net". All downloaded to the app's own folder, never put in this repository.
On 29 Dec 2026 none of them had a vein in Silithus.

Not used, and why: Polestar's gathering-nodes.json (1.85.0-1.94.0) merges Classic's positions and brought Obsidian Chunks to
Silithus. GatherMate2_Data's "forever" list (= the ForeverGather_Data addon) is seeded with Classic's: in the zones whose map
edges Forever moved it has 318 places where only Classic's map puts them."""
from __future__ import annotations

import json
import math
import re
import time
import urllib.error
import urllib.request

URL = "https://foreverdb.net/downloads/addon-data/Gather.lua"
SOURCE = "ForeverDB"
CREDIT = "Data from ForeverDB.net, Efficient Games (CC BY 4.0) and Everloot (CC BY-SA 4.0)"
EG = "https://raw.githubusercontent.com/JIVESCORP/eg-link-output-wowf/HEAD/data/"
EVERLOOT = "https://everloot.app/api/corpus/public?kinds=loot&limit=500&offset="
PAGES = 20              # of Everloot's at a time
VEIN_RE = re.compile(r"\b(Vein|Deposit|Obsidian Chunk)$")
USER_AGENT = "ForgeLedger (personal WoW Forever crafting tool)"
MEANING = "f = points players saw in WoW Forever"     # the file's own words; without them nothing is read
SAME = 12               # yards: one place
LEAST = 300             # points in a sound file (597 on 29 Dec 2026)
KIND_RE = re.compile(r'^\s*\[(\d+)\] = \{ n = "([^"]+)", p = "(\w+)"', re.M)
ZONE_RE = re.compile(r"^    \[(\d+)\] = \{.*?\bk = \{(.*?)^    \} \}", re.M | re.S)
POINTS_RE = re.compile(r'^\s*\[(\d+)\] = \{[^\n]*?\bf = "([0-9a-z]*)"', re.M)
# how many yards wide each zone's map is (two thirds as high)
WIDTH = {
    1411: 5288, 1412: 6154, 1413: 10133, 1416: 2800, 1417: 3600, 1418: 2488, 1419: 3350, 1420: 4519, 1421: 4200,
    1422: 4300, 1423: 4302, 1424: 3200, 1425: 3850, 1426: 4925, 1427: 2231, 1428: 2929, 1429: 3471, 1431: 2700,
    1432: 2758, 1433: 2171, 1434: 6381, 1435: 2294, 1436: 3500, 1437: 4135, 1438: 5092, 1439: 6550, 1440: 5767,
    1441: 4400, 1442: 4883, 1443: 4496, 1444: 6950, 1445: 5250, 1446: 6900, 1447: 5071, 1448: 5750, 1449: 3700,
    1451: 3483, 1452: 7100, 2482: 3473, 2521: 5562, 2548: 4850, 2652: 2050}


def parse(text: str, least: int = LEAST) -> dict:
    """{"source", "zones": {map id: [[x, y, [vein names]]]}} from ForeverDB's Gather.lua, x and y 0-1."""
    if MEANING not in text:
        raise RuntimeError("ForeverDB's file no longer says which points are Forever's; keeping the list from before.")
    ores = {i: n for i, n, p in KIND_RE.findall(text) if p == "mine"}
    zones, count = {}, 0
    for zone, body in ZONE_RE.findall(text[text.index("\n  zones = {"):]):
        w, places = WIDTH.get(int(zone), 4500), []
        for kind, pts in POINTS_RE.findall(body):
            if kind not in ores:
                continue
            for i in range(0, len(pts) - 3, 4):
                x, y = int(pts[i:i + 2], 36) / 1000, int(pts[i + 2:i + 4], 36) / 1000
                if not (0 < x < 1 and 0 < y < 1):
                    continue
                count += 1
                hit = next((p for p in places if math.hypot((p[0] - x) * w, (p[1] - y) * w / 1.5) <= SAME), None)
                if not hit:
                    places.append([x, y, [ores[kind]]])
                elif ores[kind] not in hit[2]:
                    hit[2].append(ores[kind])
        if places:
            zones[int(zone)] = places
    if count < least:
        raise RuntimeError("The list of ore places looks incomplete; keeping the one from before.")
    return {"source": SOURCE, "zones": zones}


def _http(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as res:
        return res.read().decode("utf-8")


def fetch(get=_http) -> dict:
    return parse(get(URL))


def _put(zones: dict, zone, x: float, y: float, kinds: list) -> None:
    """Add a place to zones, joined with one within SAME yards."""
    w, places = WIDTH.get(int(zone), 4500), zones.setdefault(int(zone), [])
    hit = next((p for p in places if math.hypot((p[0] - x) * w, (p[1] - y) * w / 1.5) <= SAME), None)
    if hit:
        hit[2].extend(k for k in kinds if k not in hit[2])
    else:
        places.append([round(x, 4), round(y, 4), list(kinds)])


def eg_link(old: dict | None = None, get=_http) -> dict:
    """{"builds": {game build: {"on": date, "zones": {map id: [[x, y, [vein]]]}}}}; only builds with new records since old
    are downloaded."""
    index = json.loads(get(EG + "index.json"))
    had, builds = (old or {}).get("builds") or {}, {}
    for build, sets in (index["products"].get("wowf") or {}).items():
        on = (sets.get("npcs") or {}).get("lastCollectedOn")
        if not on:
            continue
        if (had.get(build) or {}).get("on") == on:
            builds[build] = had[build]
            continue
        d, zones = json.loads(get(f"{EG}wowf/{build}/npcs.json")), {}
        for part in ("approached", "objects"):
            for o in (d.get(part) or {}).values():
                name = o.get("name")
                if not isinstance(name, str) or not VEIN_RE.search(name):
                    continue
                for p in o.get("positions") or []:
                    if p.get("uiMap") and 0 < (p.get("mapX") or 0) < 1 and 0 < (p.get("mapY") or 0) < 1:
                        _put(zones, p["uiMap"], p["mapX"], p["mapY"], [name])
        builds[build] = {"on": on, "zones": zones}
    if not builds:
        raise RuntimeError("EG Link's list has no builds of the released game.")
    return {"builds": builds}


def everloot(old: dict | None = None, get=_http, pages: int = PAGES, pause: float = 0.5) -> dict:
    """{"at": the next record to read, "full": read to the end once, "zones"}: the next pages of Everloot's records, starting
    over after the last. Stops at their hourly limit (HTTP 429) with what it has."""
    old = old or {}
    at, full = old.get("at") or 0, bool(old.get("full"))
    zones: dict = {}
    for z, rows in (old.get("zones") or {}).items():
        zones[int(z)] = [[x, y, list(k)] for x, y, k in rows]
    for n in range(pages):
        if n and pause:
            time.sleep(pause)
        try:
            d = json.loads(get(EVERLOOT + str(at)))
        except urllib.error.HTTPError as e:
            if e.code == 429:
                break
            raise
        for r in d["records"]:
            name, x, y = r.get("sourceObjectName"), r.get("x"), r.get("y")
            if (r.get("gatherKind") == "ore" and isinstance(name, str) and VEIN_RE.search(name) and r.get("mapId")
                    and x and y and 0 < x < 100 and 0 < y < 100):
                _put(zones, r["mapId"], x / 100, y / 100, [name])
        at += len(d["records"])
        if not d.get("next") or not d["records"]:
            at, full = 0, True
            break
    return {"at": at, "full": full, "zones": zones}


def joined(ores: dict) -> dict:
    """{map id: [[x, y, [vein names]]]} of every list together."""
    lists = ores.get("lists") or {}
    out: dict = {}
    for zones in ([(lists.get(SOURCE) or {}).get("zones")]
                  + [b["zones"] for b in ((lists.get("EG Link") or {}).get("builds") or {}).values()]
                  + [(lists.get("Everloot") or {}).get("zones")]):
        for zone, rows in (zones or {}).items():
            for x, y, kinds in rows:
                _put(out, zone, x, y, kinds)
    return out


def lua(ores: dict) -> str:
    """ForgeLedgerOres for Data.lua: per zone "x:y:kinds;..." (x, y in 1/10,000 of the map, kinds = places in names)."""
    zones = joined(ores)
    if not zones:
        return ""
    names = sorted({n for rows in zones.values() for _, _, kinds in rows for n in kinds})
    at = {n: i for i, n in enumerate(names, 1)}
    rows = ", ".join(f'[{int(z)}] = "' + ";".join(f"{p[0] * 1e4:.0f}:{p[1] * 1e4:.0f}:" + ",".join(str(at[n]) for n in p[2])
                                                  for p in zones[z]) + '"' for z in sorted(zones, key=int))
    return (f'ForgeLedgerOres = {{ source = "Forever", credit = "{CREDIT}", names = {{ ' + ", ".join(json.dumps(n) for n in names)
            + " },\n  zones = { " + rows + " } }\n")
