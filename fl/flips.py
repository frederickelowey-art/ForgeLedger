"""The Flips tab (owner's ask, 1.47.0): auction house flips, from the addon's purchase and sale records.

A flip = units bought on an auction house and later sold on one. Sales are paired with earlier purchases of the
same item, oldest purchase first (FIFO, account-wide since items move between characters by mail), and only with
purchases from the `window` days before the sale; what a sale can't be paired with (crafted, farmed, bought before
the records start or too long ago) isn't a flip and is left out.

The house of each record comes from the addon (1.47.0): buys say where you stood, sales are told apart by the cut on
the invoice (15% = neutral). Older records say just "Auction" (house unknown) and count as your own house.

gain = sale price x (1 - that house's cut) - what those units cost. A deposit is returned when the item sells, so
it doesn't count; deposits lost on listings that expired before the sale aren't in the records and aren't counted.
"""

from __future__ import annotations

from . import engine, ledger

WINDOW_DAYS = 30
NEUTRAL = "Neutral"


def house_of(src: str, own: str = "Horde"):
    """("Horde" / "Neutral" / ..., known?) from an "Auction@House" source; None for anything not an auction."""
    if not src or not src.startswith("Auction"):
        return None
    _, _, h = src.partition("@")
    return (h, True) if h else (own, False)


def cut_of(house: str) -> float:
    return engine.AH_CUT["Blackwater"] if house == NEUTRAL else engine.AH_CUT.get(house, 0.05)


def flips(data: dict, own: str = "Horde", window: int = WINDOW_DAYS) -> list[dict]:
    """Every flip, newest sale first. One row per auction sale record that could be paired (partly or wholly)."""
    return _pair(data, own, window)[0]


def _pair(data: dict, own: str, window: int):
    buys: dict[int, list[dict]] = {}
    for b in sorted(ledger.trades(data.get("buys", [])), key=lambda r: r["t"]):
        h = house_of(b["src"], own)
        if h:
            buys.setdefault(b["id"], []).append({**b, "house": h[0], "known": h[1], "left": b["qty"]})
    out = []
    for s in sorted(ledger.trades(data.get("sales", [])), key=lambda r: r["t"]):
        h = house_of(s["src"], own)
        if not h:
            continue
        need, cost, lots = s["qty"], 0, []
        for lot in buys.get(s["id"], []):
            if need <= 0:
                break
            if lot["left"] <= 0 or lot["t"] > s["t"] or s["t"] - lot["t"] > window * 86400:
                continue
            take = min(lot["left"], need)
            lot["left"] -= take
            need -= take
            cost += take * lot["unit"]
            lots.append({"qty": take, "unit": lot["unit"], "t": lot["t"], "house": lot["house"],
                         "known": lot["known"], "who": lot["who"]})
        n = s["qty"] - need
        if not n:
            continue
        cut = cut_of(h[0])
        gross = n * s["unit"]
        net = gross * (1 - cut)
        buy_houses = sorted({l["house"] for l in lots})
        held = sum(l["qty"] * (s["t"] - l["t"]) for l in lots) / n
        out.append({
            "id": s["id"], "qty": n, "unpaired": need, "t": s["t"], "who": s["who"],
            "buy_house": buy_houses[0] if len(buy_houses) == 1 else "Both",
            "sell_house": h[0], "known": h[1] and all(l["known"] for l in lots),
            "buy": cost / n, "sell": s["unit"], "cost": cost, "gross": gross, "cut": gross * cut, "net": net,
            "gain": net - cost, "roi": (net - cost) / cost if cost else None, "held": held, "lots": lots})
    out.sort(key=lambda f: -f["t"])
    return out, buys


def tag_key(iid: int, t: int) -> str:
    return f"{iid}:{t}"


def open_flips(data: dict, own: str = "Horde", window: int = WINDOW_DAYS, untagged=(), now: float | None = None
               ) -> list[dict]:
    """Purchases bought to flip and not sold yet (1.49.0, owner's ask), newest first. A purchase counts when you
    posted that item afterwards (ledger "posted": the latest post per item) or it was bought just after clicking it
    on the in-game Arbitrage page ("flip_tags"). What earlier sales already paired (FIFO) is taken off; purchases
    older than `window` days are left out (a sale can't pair with them any more), as are ones untagged by hand."""
    now = now or __import__("time").time()
    posted = {int(k): int(v) for k, v in (data.get("posted") or {}).items()}
    tags = {}
    for r in data.get("flip_tags") or []:
        p = r.split(":")
        try:
            tags[(int(p[0]), int(p[1]))] = p[2] if len(p) > 2 else ""
        except (ValueError, IndexError):
            continue
    untagged = set(untagged)
    out = []
    for iid, lots in _pair(data, own, window)[1].items():
        for lot in lots:
            if lot["left"] <= 0 or now - lot["t"] > window * 86400 or tag_key(iid, lot["t"]) in untagged:
                continue
            arb = (iid, lot["t"]) in tags
            if not arb and posted.get(iid, 0) <= lot["t"]:
                continue
            out.append({"id": iid, "qty": lot["left"], "bought": lot["qty"], "unit": lot["unit"], "t": lot["t"],
                        "who": lot["who"], "house": lot["house"], "known": lot["known"],
                        "cost": lot["left"] * lot["unit"], "why": "arbitrage" if arb else "posted",
                        "route": tags.get((iid, lot["t"]), ""), "key": tag_key(iid, lot["t"])})
    out.sort(key=lambda f: -f["t"])
    return out


def route(f: dict) -> str:
    return f"{f['buy_house']} → {f['sell_house']}"


def totals(rows: list[dict]) -> dict:
    cost = sum(f["cost"] for f in rows)
    gain = sum(f["gain"] for f in rows)
    by: dict[str, dict] = {}
    for f in rows:
        e = by.setdefault(route(f), {"n": 0, "gain": 0, "cost": 0})
        e["n"] += 1
        e["gain"] += f["gain"]
        e["cost"] += f["cost"]
    return {"n": len(rows), "units": sum(f["qty"] for f in rows), "cost": cost, "net": sum(f["net"] for f in rows),
            "gain": gain, "roi": gain / cost if cost else None, "won": sum(1 for f in rows if f["gain"] > 0),
            "by_route": by}
