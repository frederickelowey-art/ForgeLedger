"""The Ledger tab: gold over time, sales, purchases, income and expenses, from what the addon keeps in
ForgeLedgerAccount (Ledger.lua). collect() copies it to ledger.json in the app's data folder; this
module reads it into totals.

Record formats (as Ledger.lua writes them):
    buys / sales:     "id:qty:unit copper:time:source:character"
    income / expense: "time|type|copper|other|character"
    gold[name]:       "minute:copper" (TSM's gold log format)
"""

from __future__ import annotations

import time

from . import store

FILE = "ledger.json"
DAY = 86400


def normalize(account: dict) -> dict:
    """ForgeLedgerAccount as parse_saved reads it -> plain lists and dicts for ledger.json."""
    def rows(key):
        v = account.get(key) or []
        return [x for x in (v.values() if isinstance(v, dict) else v) if isinstance(x, str)]

    gold = {}
    for name, log in (account.get("gold") or {}).items():
        gold[str(name)] = rows_of(log)
    chars = {}
    for key, c in (account.get("chars") or {}).items():
        if not isinstance(c, dict):
            continue
        chars[str(key)] = {
            "name": c.get("name") or str(key), "faction": c.get("faction"), "t": c.get("t"),
            **{k: {str(i): int(n) for i, n in (c.get(k) or {}).items()}
               for k in ("bags", "bank", "mail", "ah")},
            "profs": {str(l): int(s) for l, s in (c.get("profs") or {}).items()},
            "ot": int(c["ot"]) if isinstance(c.get("ot"), (int, float)) else None,   # Working Overtime's rank
            # what the bags and the bank were worth when last seen (Farm.lua's prices, 1.43.0)
            "worth": {k: int(v) for k, v in (c.get("worth") or {}).items()
                      if k in ("bags", "bagsT", "bank", "bankT") and isinstance(v, (int, float))},
        }
    names = {str(i): n for i, n in (account.get("names") or {}).items() if isinstance(n, str)}
    # when each item was last posted by you (1.49.0, flips): the hook on every post, plus the auction window's own
    # post log ("time:qty:unit:dur")
    posted = {}
    for i, t in (account.get("posted") or {}).items():
        if isinstance(t, (int, float)):
            posted[str(i)] = int(t)
    for i, lst in (account.get("posts") or {}).items():
        for r in rows_of(lst):
            try:
                t = int(r.split(":")[0])
            except ValueError:
                continue
            posted[str(i)] = max(posted.get(str(i), 0), t)
    return {"buys": rows("buys"), "sales": rows("sales"), "income": rows("income"),
            "expense": rows("expense"), "gold": gold, "chars": chars, "names": names,
            "posted": posted, "flip_tags": rows("flipTags"), "deposits": rows("deposits"),
            "cancels": rows("cancels"), "saved": time.time()}


def rows_of(v) -> list[str]:
    return [x for x in (v.values() if isinstance(v, dict) else (v or [])) if isinstance(x, str)]


def real_gold(log: list[str]) -> list[str]:
    """A gold log without the zeros the addon saved at logout before 1.42.0 (the game says 0 gold by then). A
    character that only ever had 0 keeps it."""
    kept = [x for x in log if not x.endswith(":0")]
    return kept or log[:1]


def save(account: dict) -> None:
    store._save(FILE, normalize(account))
    daily = account.get("daily")
    if isinstance(daily, dict) and daily:
        store._save(DAILY, {str(k): v for k, v in daily.items() if isinstance(v, str)})


def load() -> dict | None:
    data = store._load(FILE, None)
    if data and data.get("gold"):
        data["gold"] = {k: real_gold(v) for k, v in data["gold"].items()}
    return data


# the addon's own lowest price per day for every item it saw on your auction house, 21 days (1.56.0: the Market
# tab's usual price; the app's scans and Umbral only keep days of the items it tracks): {id: "day:unit:units,..."}
DAILY = "ingame_daily.json"
_daily: tuple = (None, {})


def ingame_daily() -> dict[str, str]:
    """The addon's daily lows, read again only when the file changes."""
    global _daily
    f = store.data_dir() / DAILY
    key = (str(f), f.stat().st_mtime) if f.exists() else None
    if key != _daily[0]:
        _daily = (key, store._load(DAILY, {}) if key else {})
    return _daily[1]


def trades(rows: list[str]) -> list[dict]:
    """"id:qty:unit:time:source:character" -> [{"id", "qty", "unit", "t", "src", "who"}]"""
    out = []
    for r in rows:
        p = r.split(":", 5)
        if len(p) < 4:
            continue
        try:
            out.append({"id": int(p[0]), "qty": int(p[1]), "unit": int(p[2]), "t": int(p[3]),
                        "src": p[4] if len(p) > 4 else "", "who": p[5] if len(p) > 5 else ""})
        except ValueError:
            continue
    return out


def money(rows: list[str]) -> list[dict]:
    """"time|type|copper|other|character" -> [{"t", "type", "copper", "other", "who"}]"""
    out = []
    for r in rows:
        p = r.split("|")
        if len(p) < 3:
            continue
        try:
            out.append({"t": int(p[0]), "type": p[1], "copper": int(p[2]),
                        "other": p[3] if len(p) > 3 else "", "who": p[4] if len(p) > 4 else ""})
        except ValueError:
            continue
    return out


def worth(chars: dict) -> dict:
    """What every character's bags and bank were worth when the addon last saw them:
    {"bags", "bank", "bagsT", "bankT" (newest), "chars": {name: {"bags", "bank", "bagsT", "bankT"}}}."""
    out = {"bags": 0, "bank": 0, "bagsT": 0, "bankT": 0, "chars": {}}
    for key, c in (chars or {}).items():
        w = c.get("worth") or {}
        if not w:
            continue
        out["chars"][c.get("name") or key] = w
        for k in ("bags", "bank"):
            out[k] += int(w.get(k) or 0)
            out[k + "T"] = max(out[k + "T"], int(w.get(k + "T") or 0))
    return out


def gold_series(gold: dict) -> list[tuple[int, int]]:
    """Total gold of all characters over time: [(unix time, copper)], one point per change. Each
    character counts at its last known amount (0 before its first point)."""
    events = []
    for name, log in gold.items():
        for x in log:
            try:
                m, c = x.split(":")
                events.append((int(m) * 60, name, int(c)))
            except ValueError:
                continue
    events.sort()
    last, total, out = {}, 0, []
    for t, name, c in events:
        total += c - last.get(name, 0)
        last[name] = c
        if out and out[-1][0] == t:
            out[-1] = (t, total)
        else:
            out.append((t, total))
    return out


def gold_now(gold: dict) -> dict[str, int]:
    """Each character's last known gold."""
    out = {}
    for name, log in gold.items():
        if log:
            try:
                out[name] = int(log[-1].split(":")[1])
            except (ValueError, IndexError):
                pass
    return out


def summary(data: dict, days: int | None = 30, now: float | None = None) -> dict:
    """Totals for the last `days` (None = everything): sales, purchases, income, expenses, the gold
    change, and per item what was sold and bought."""
    now = now or time.time()
    since = now - days * DAY if days else 0
    sales = [s for s in trades(data.get("sales", [])) if s["t"] >= since]
    buys = [b for b in trades(data.get("buys", [])) if b["t"] >= since]
    income = [m for m in money(data.get("income", [])) if m["t"] >= since]
    expense = [m for m in money(data.get("expense", [])) if m["t"] >= since]
    series = gold_series(data.get("gold", {}))
    now_total = sum(gold_now(data.get("gold", {})).values())
    before = next((c for t, c in reversed(series) if t <= since), series[0][1] if series else 0) \
        if days else (series[0][1] if series else 0)

    items: dict[int, dict] = {}

    def item(i):
        return items.setdefault(i, {"id": i, "sold": 0, "revenue": 0, "bought": 0, "spent": 0,
                                    "auction": 0, "vendor": 0, "last_sold": 0, "last_bought": 0})
    for s in sales:
        e = item(s["id"])
        e["sold"] += s["qty"]
        e["revenue"] += s["qty"] * s["unit"]
        e["auction" if s["src"].startswith("Auction") else "vendor"] += s["qty"] * s["unit"]
        e["last_sold"] = max(e["last_sold"], s["t"])
    for b in buys:
        e = item(b["id"])
        e["bought"] += b["qty"]
        e["spent"] += b["qty"] * b["unit"]
        e["last_bought"] = max(e["last_bought"], b["t"])
    for e in items.values():
        e["avg_sale"] = e["revenue"] / e["sold"] if e["sold"] else None
        e["avg_buy"] = e["spent"] / e["bought"] if e["bought"] else None
        # resale: what was sold, less what those units cost when bought (bought and sold both)
        e["resale"] = (e["revenue"] - e["avg_buy"] * e["sold"]) if e["sold"] and e["avg_buy"] else None

    def by_type(rows):
        out: dict[str, int] = {}
        for m in rows:
            out[m["type"]] = out.get(m["type"], 0) + m["copper"]
        return out
    return {
        "sales": sum(e["revenue"] for e in items.values()),
        "auction_sales": sum(e["auction"] for e in items.values()),
        "vendor_sales": sum(e["vendor"] for e in items.values()),
        "purchases": sum(e["spent"] for e in items.values()),
        "income": sum(m["copper"] for m in income), "expense": sum(m["copper"] for m in expense),
        "income_by": by_type(income), "expense_by": by_type(expense),
        "gold_now": now_total, "gold_change": now_total - before if series else None,
        "items": items, "series": series, "since": since,
        "n_sales": len(sales), "n_buys": len(buys),
    }
