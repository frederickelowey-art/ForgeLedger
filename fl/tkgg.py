"""Sales hour by hour for the hours our own scans missed, from auctionhouse.tk.gg (https://auctionhouse.tk.gg/data; owner's
ask, 1.94.0: the filling must have the format we collect ourselves, hourly snapshots, not a weekly average). Their server
compares the same hourly Blizzard snapshots as we do, around the clock; one download a house has every listed item's units
sold in each of the last 24 hours. Turned into our rows: [time, units, unit price]. The price is the item's average over
those 24 hours (the download has none per hour). Items sold out at the time of the download aren't in it.
Free, no key; they ask for at most one request an hour a house and appreciate a link.
1.96.0: history() reads one item's hours, for the days before the first download, each hour at its own price. They ask for
those one at a time, not in a tight loop over thousands: store.update_past reads a few with each price update."""
from __future__ import annotations

import gzip
import json
import urllib.request

HOME = "https://auctionhouse.tk.gg"
USER_AGENT = "ForgeLedger (personal WoW Forever crafting tool)"
LEAST = 500             # items in a sound answer (7,444 for house 113, 4,122 for 116 on 29 Dec 2026)
SLOTS = 24


def _http(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT, "Accept-Encoding": "gzip"})
    with urllib.request.urlopen(req, timeout=60) as res:
        body = res.read()
        if res.headers.get("Content-Encoding") == "gzip":
            body = gzip.decompress(body)
    return json.loads(body)


def fetch(region: str, house: int, get=_http, least: int = LEAST) -> dict:
    """{"times": [24 snapshot times], "known": [24 bools, False where they have no snapshot], "ids": {items in it},
    "sold": {item id: (unit price, [24 units])} for items that sold}, times in seconds, oldest first."""
    d = get(f"{HOME}/api/m/{region.lower()}-2-{int(house)}")
    col = {n: i for i, n in enumerate(d.get("f") or [])}
    items = d.get("items") or []
    if "vol24" not in col or "value24" not in col or not d.get("t") or any(len(x.get("v") or ()) != SLOTS for x in items):
        raise RuntimeError("auctionhouse.tk.gg's answer changed shape.")
    if len(items) < least:
        raise RuntimeError("auctionhouse.tk.gg's list looks incomplete.")
    t = int(d["t"] // 1000)
    sold = {}
    for x in items:
        vol, value = x["o"][col["vol24"]], x["o"][col["value24"]]
        if vol and value:
            sold[int(x["id"])] = (max(1, round(value / vol)), [int(v or 0) for v in x["v"]])
    return {"times": [t - (SLOTS - 1 - k) * 3600 for k in range(SLOTS)],
            "known": [any(x["v"][k] is not None for x in items) for k in range(SLOTS)],
            "ids": {int(x["id"]) for x in items}, "sold": sold}


def history(region: str, house: int, item: int, hours: int = 192, get=_http) -> dict:
    """One item's last hours: {"times": [snapshots with it listed], "sold": [[time, units, unit price]], "trades": the same
    from their list of single trades, which also has a sale that emptied the shelf, "since": the trades are complete from
    here on (None = all of them)}. Hours before their present sale rules are left out."""
    d = get(f"{HOME}/api/m/{region.lower()}-2-{int(house)}/item/{int(item)}?hours={int(hours)}")
    s, rule = d.get("series") or {}, (d.get("method") or {}).get("since")
    if any(k not in s for k in ("t", "sold", "value")) or not len(s["t"]) == len(s["sold"]) == len(s["value"]):
        raise RuntimeError("auctionhouse.tk.gg's item history changed shape.")
    if not rule:
        return {"times": [], "sold": [], "trades": [], "since": None}
    rows = [(int(t // 1000), n, v) for t, n, v in zip(s["t"], s["sold"], s["value"]) if t >= rule]
    trades = [[int(x[0] // 1000), int(x[2]), int(x[1])] for x in d.get("trades") or [] if x[0] >= rule and x[2]]
    return {"times": [t for t, _, _ in rows], "sold": [[t, int(n), max(1, round(v / n))] for t, n, v in rows if n and v],
            "trades": trades, "since": min(x[0] for x in trades) + 1 if len(d.get("trades") or []) >= 200 and trades else None}
