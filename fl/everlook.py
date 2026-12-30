"""How many of each item sell a day at your auction house, from EverlookDB (https://everlookdb.com/sales.html). Their
server compares Blizzard's snapshots every hour, day and night, so its seven days have no gaps, unlike scans made while
this PC is on, and it covers every item, not just crafting ones (1.92.0, for dropped gear's tooltips). An estimate: listings
that may have run out are never counted as sold, but one taken down early can be. No key needed; one request a house."""
from __future__ import annotations

import gzip
import json
import urllib.request

HOME = "https://everlookdb.com/sales.html"
CREDIT = "Sales estimates by EverlookDB"
USER_AGENT = "ForgeLedger (personal WoW Forever crafting tool)"
LEAST_ITEMS = 500        # items in a sound answer (2,900 for house 113 on 29 Dec 2026)
LEAST_HOURS = 96         # of the seven days that must have been scanned


def _http(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept-Encoding": "gzip"})
    with urllib.request.urlopen(req, timeout=60) as res:
        body = res.read()
        if res.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
    return json.loads(body)


def fetch(region: str, house: int, faction: str, get=_http, least: int = LEAST_ITEMS) -> dict:
    """{"hours", "sold": {item id: sold a day}}; "of the Bear" and other versions of an item count together. Items that
    sold fewer than about three times in the week aren't in their list."""
    d = get(f"https://everlookdb.com/api/v1/auctions/house/{region.upper()}-B{int(house)}-{faction}/sales?limit=20000")
    col = {n: i for i, n in enumerate(d.get("columns") or [])}
    if "id" not in col or "sold_day" not in col or d.get("days") != 7:
        raise RuntimeError("EverlookDB's sales answer changed shape.")
    sold: dict[str, float] = {}
    for row in d.get("rows") or []:
        k = str(int(row[col["id"]]))
        sold[k] = round(sold.get(k, 0) + float(row[col["sold_day"]] or 0), 2)
    if len(sold) < least or (d.get("hours_7d") or 0) < LEAST_HOURS:
        raise RuntimeError("EverlookDB's sales list looks incomplete; keeping the one from before.")
    return {"hours": d["hours_7d"], "sold": sold}


def history(region: str, house: int, faction: str, items: list, days: int = 8, get=_http) -> dict:
    """{item id: [[snapshot time, lowest, market, units listed]]} hour by hour, the format of our own scans (1.96.0). Their
    "p10" (the price a tenth of the units are at or under) stands for our market price, the average of the cheapest 15%:
    over 21,457 hours both had, the middle ratio was 1.000 (0.98-1.04 for 8 in 10), and 1.000 for the lowest. An hour it
    wasn't listed has no row. 100 items a request."""
    out: dict = {}
    for k in range(0, len(items), 100):
        ids = ",".join(str(int(i)) for i in items[k:k + 100])
        d = get(f"https://everlookdb.com/api/v1/auctions/house/{region.upper()}-B{int(house)}-{faction}/history"
                f"?ids={ids}&days={int(days)}")
        if (d.get("columns") or [])[:5] != ["hour", "low", "p10", "median", "qty"] or "own" not in (d.get("scans") or {}):
            raise RuntimeError("EverlookDB's price history changed shape.")
        scans = sorted(int(t) for t in d["scans"]["own"])
        for iid, got in (d.get("items") or {}).items():
            at, now, rows = {r[0]: r for r in got.get("own") or []}, None, []
            for t in scans:                             # a row holds until the next one; 0 units = no longer listed
                now = at.get(t // 3600, now)
                if now and now[4] and now[1]:
                    rows.append([t, int(now[1]), int(now[2] or now[1]), int(now[4])])
            if rows:
                out[int(iid)] = rows
    return out


def lua(data: dict, now: float) -> str:
    """ForgeLedgerSold for the addon: "id:sold a day;...". Nothing once the list is over a week old."""
    if not data.get("sold") or now - (data.get("ts") or 0) > 7 * 86400:
        return ""
    cells = ";".join(f"{k}:{v:g}" for k, v in sorted(data["sold"].items(), key=lambda x: int(x[0])))
    return f'ForgeLedgerSold = {{ t = {int(data["ts"])}, items = "{cells}" }}\n'
