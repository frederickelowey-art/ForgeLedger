"""Umbral Market's free WoW Forever price API (https://umbralmarket.com/forever/developers).

Gives ForgeLedger what Blizzard's API can't: up to 90 days of daily price history per auction
house (so 7-day figures work from day one) and TSM's sales data per item (sold per day, sale
rate, average sale price). No key needed. Their terms: show a visible "Data by Umbral Market"
link wherever the prices appear, ask for whole houses rather than item by item, at most about
once an hour, and send a User-Agent naming the tool.
"""
from __future__ import annotations

import gzip
import json
import urllib.error
import urllib.request

API = "https://umbralmarket.com/api/forever/v1"
HOME = "https://umbralmarket.com/forever"
CREDIT = "Data by Umbral Market"
ITEM_URL = "https://umbralmarket.com/forever/item/{id}"
USER_AGENT = "ForgeLedger (personal WoW Forever crafting tool)"


class UmbralError(Exception):
    pass


def _http(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT,
                                               "Accept-Encoding": "gzip"})
    try:
        with urllib.request.urlopen(req, timeout=90) as res:
            body = res.read()
            if res.headers.get("Content-Encoding") == "gzip":
                body = gzip.decompress(body)
            return json.loads(body)
    except urllib.error.HTTPError as e:
        raise UmbralError(f"Umbral Market returned {e.code} for {url.split('/v1')[-1]}") from None
    except urllib.error.URLError as e:
        raise UmbralError(f"Couldn't reach Umbral Market: {e.reason}") from None


class UmbralClient:
    def __init__(self, region="us", opener=None):
        self.region = region
        self._get = opener or _http

    def houses(self) -> list[dict]:
        """[{set, label, ruleset, faction, house}] for every auction house in the region."""
        body = self._get(f"{API}/houses?region={self.region}")
        out = []
        for s in body.get("sets") or []:
            for faction, hid in (s.get("houses") or {}).items():
                out.append({"set": s["set"], "label": s.get("label"), "ruleset": s.get("ruleset"),
                            "faction": faction, "house": hid, "empty": s.get("empty", False)})
        return out

    def find_house(self, house_id: int):
        return next((h for h in self.houses() if h["house"] == house_id), None)

    def house_items(self, set_key: str, faction: str) -> dict[int, dict]:
        """Latest prices + TSM sales values of every plain (non-variant) item in one house."""
        body = self._get(f"{API}/items?region={self.region}&set={set_key}&faction={faction}")
        col = {name: i for i, name in enumerate(body.get("fields") or [])}
        need = ("id", "minp", "mkt", "qty")
        if any(k not in col for k in need):
            raise UmbralError("Umbral Market's /items answer changed shape.")
        out = {}
        for row in body.get("rows") or []:
            if "bkey" in col and row[col["bkey"]] not in ("", None):
                continue  # "of the Bear" variants
            item = {k: row[col[k]] for k in ("minp", "mkt", "med", "qty", "n", "sold_per_day",
                                              "sale_rate", "avg_sale", "name", "q") if k in col}
            out[int(row[col["id"]])] = item
        return out

    def house_history(self, house_id: int) -> tuple[list[int], dict[int, list]]:
        """Daily history of every item in one house: (days, {item: [[minp,mkt,med,qty]|None,...]})."""
        body = self._get(f"{API}/history?region={self.region}&house={house_id}")
        fields = body.get("fields") or []
        if fields[:4] != ["minp", "mkt", "med", "qty"]:
            raise UmbralError("Umbral Market's /history answer changed shape.")
        return body.get("days") or [], {int(k): v for k, v in (body.get("items") or {}).items()}


def summarise_days(days: list[int], rows: list, n_days: int = 7) -> dict | None:
    """7-day figures from one item's daily rows, plus the last 21 days' lowest price ("daily": [[day, min,
    market, qty]], for the in-game Sell page's price history)."""
    all_pts = [(d, r) for d, r in zip(days, rows) if r]
    pts = all_pts[-n_days:]
    if not pts:
        return None
    mkt = [r[1] for _, r in pts]
    qty = [r[3] for _, r in pts]
    return {"days": len(pts), "avg": round(sum(mkt) / len(mkt)), "low": min(mkt), "high": max(mkt),
            "avg_qty": round(sum(qty) / len(qty)), "series": [[d, r[1], r[3]] for d, r in pts],
            "daily": [[d, r[0], r[1], r[3]] for d, r in all_pts[-21:]]}
