"""Where players have seen ore in WoW Forever, for the addon's ore spots and routes. Forever only, never Classic (owner's
rule, 1.95.0): no list that mixes the two is used, whatever it's called. ForeverDB (foreverdb.net) keeps them apart: in its
addon's Gather.lua "c" is Classic's spawn points and "f" is what players saw in Forever. Only "f" is read here.
GPL-3.0, credit "Data from ForeverDB.net". Downloaded daily to the app's own folder, never put in this repository.

Not used, and why: Polestar's gathering-nodes.json (1.85.0-1.94.0) merges Classic's positions and brought Obsidian Chunks to
Silithus. GatherMate2_Data's "forever" list (= the ForeverGather_Data addon) is seeded with Classic's: in the zones whose map
edges Forever moved it has 318 places where only Classic's map puts them."""
from __future__ import annotations

import json
import math
import re
import urllib.request

URL = "https://foreverdb.net/downloads/addon-data/Gather.lua"
SOURCE = "ForeverDB"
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


def fetch() -> dict:
    req = urllib.request.Request(URL, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as res:
        return parse(res.read().decode("utf-8"))


def lua(ores: dict) -> str:
    """ForgeLedgerOres for Data.lua: per zone "x:y:kinds;..." (x, y in 1/10,000 of the map, kinds = places in names)."""
    zones = ores.get("zones") or {}
    if not zones or ores.get("source") != SOURCE:
        return ""
    names = sorted({n for rows in zones.values() for _, _, kinds in rows for n in kinds})
    at = {n: i for i, n in enumerate(names, 1)}
    rows = ", ".join(f'[{int(z)}] = "' + ";".join(f"{p[0] * 1e4:.0f}:{p[1] * 1e4:.0f}:" + ",".join(str(at[n]) for n in p[2])
                                                  for p in zones[z]) + '"' for z in sorted(zones, key=int))
    return (f'ForgeLedgerOres = {{ source = "{SOURCE}", names = {{ ' + ", ".join(json.dumps(n) for n in names)
            + " },\n  zones = { " + rows + " } }\n")
