"""Every ore a spawn place can be, for the addon's ore spots and routes (owner's ask, 1.85.0: a Dark Iron vein stood where
the routes showed nothing). Several ores share a place; ForeverGather's package names one of them, so ignoring Mithril hid
the places where Dark Iron comes up too. Polestar's list (github.com/Polestar-Guides/polestar, GPL-3.0; its points from
the Forever world database, players' recordings and, under MIT, Forever Nodes by Lvcid and GatherLite by Wuild) has them
all. The app downloads that one file weekly to its own folder; it's never put in this repository.
Its places are percent of the 2019 maps ("Era"), but Forever moved the edges of three zones' maps, so those are converted.
The old positions go along too: ForeverGather's package lists many places there twice, once at each, and the addon drops
the ones at the old position."""
from __future__ import annotations

import json
import math
import re
import urllib.request

URL = ("https://raw.githubusercontent.com/Polestar-Guides/polestar/next/"
       "tools/lib/professions/gathering/gathering-nodes.json")
ORE = re.compile(r"Vein|Deposit|Formation|Chunk")
SAME = 12               # yards: one place
LEAST = 3000            # places in a sound file (5,700 on 28 Dec 2026)
# how many yards wide each zone's map is (two thirds as high)
WIDTH = {
    1411: 5288, 1412: 6154, 1413: 10133, 1416: 2800, 1417: 3600, 1418: 2488, 1419: 3350, 1420: 4519, 1421: 4200,
    1422: 4300, 1423: 4302, 1424: 3200, 1425: 3850, 1426: 4925, 1427: 2231, 1428: 2929, 1429: 3471, 1431: 2700,
    1432: 2758, 1433: 2171, 1434: 6381, 1435: 2294, 1436: 3500, 1437: 4135, 1438: 5092, 1439: 6550, 1440: 5767,
    1441: 4400, 1442: 4883, 1443: 4496, 1444: 6950, 1445: 5250, 1446: 6900, 1447: 5071, 1448: 5750, 1449: 3700,
    1451: 3483, 1452: 7100, 2482: 3473, 2521: 5562, 2548: 4850, 2652: 2050}
# left, right, top, bottom in world yards, where Forever's map differs: 2019's, then Forever's
MOVED = {1412: ((2047.917, -3089.583, -272.917, -3697.917), (2479.167, -3675.0, 266.666, -3835.416)),
         1423: ((-2185.417, -6056.25, 3800.0, 1218.75), (-2256.25, -6558.334, 3691.667, 825.0)),
         1433: ((-1570.833, -3741.667, -8575.0, -10022.916), (-1681.25, -3852.084, -8575.0, -10022.916))}


def convert(zone: int, x: float, y: float) -> tuple[float, float]:
    """A place on the 2019 map (0-1) as a place on Forever's."""
    if zone not in MOVED:
        return x, y
    (l, r, t, b), (l2, r2, t2, b2) = MOVED[zone]
    return (l + (r - l) * x - l2) / (r2 - l2), (t + (b - t) * y - t2) / (b2 - t2)


def parse(data: dict, least: int = LEAST) -> dict:
    """{"zones": {map id: [[x, y, [vein names, commonest first]]]}, "old": {map id: [[x, y]]}} from Polestar's file."""
    zones, old = {}, {}
    for m, v in data["maps"].items():
        zone = int(m)
        w = WIDTH.get(zone)
        if not w:
            continue                                       # continents: dungeon entrances
        places, cells = [], {}
        for name, k in v["kinds"].items():
            if not ORE.search(name):
                continue
            for row in k["pts"].split():
                x0, y0, *u = (float(n) for n in row.split(","))
                x, y = (x0 / 100, y0 / 100) if v.get("f") == "l" else convert(zone, x0 / 100, y0 / 100)
                if not (0 < x < 1 and 0 < y < 1):
                    continue
                px, py = x * w, y * w / 1.5
                cx, cy = int(px // SAME), int(py // SAME)
                hit = next((p for i in (-1, 0, 1) for j in (-1, 0, 1) for p in cells.get((cx + i, cy + j), ())
                            if math.hypot(p["px"] - px, p["py"] - py) <= SAME), None)
                if not hit:
                    hit = {"x": x, "y": y, "px": px, "py": py, "old": (x0 / 100, y0 / 100), "kinds": {}}
                    places.append(hit)
                    cells.setdefault((cx, cy), []).append(hit)
                hit["kinds"][name] = max(u[0] if u else 0, hit["kinds"].get(name, 0))
        if places:
            zones[zone] = [[round(p["x"], 4), round(p["y"], 4),
                            sorted(p["kinds"], key=lambda n: (-p["kinds"][n], n))] for p in places]
            if zone in MOVED:
                old[zone] = [[round(c, 4) for c in p["old"]] for p in places]
    if sum(map(len, zones.values())) < least:
        raise RuntimeError("The list of ore places looks incomplete; keeping the one from before.")
    return {"zones": zones, "old": old}


def fetch() -> dict:
    req = urllib.request.Request(URL, headers={"User-Agent": "ForgeLedger"})
    with urllib.request.urlopen(req, timeout=60) as res:
        return parse(json.loads(res.read().decode("utf-8")))


def lua(ores: dict) -> str:
    """ForgeLedgerOres for Data.lua: per zone "x:y:kinds;..." (x, y in 1/10,000 of the map, kinds = places in names)."""
    zones = ores.get("zones") or {}
    if not zones:
        return ""
    names = sorted({n for rows in zones.values() for _, _, kinds in rows for n in kinds})
    at = {n: i for i, n in enumerate(names, 1)}

    def table(d, row):
        return "{ " + ", ".join(f'[{int(z)}] = "' + ";".join(row(p) for p in d[z]) + '"' for z in sorted(d, key=int)) + " }"
    xy = "{0:.0f}:{1:.0f}".format
    return ("ForgeLedgerOres = { names = { " + ", ".join(json.dumps(n) for n in names) + " },\n  zones = "
            + table(zones, lambda p: xy(p[0] * 1e4, p[1] * 1e4) + ":" + ",".join(str(at[n]) for n in p[2]))
            + ",\n  old = " + table(ores.get("old") or {}, lambda p: xy(p[0] * 1e4, p[1] * 1e4)) + " }\n")
