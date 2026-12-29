"""The Flips tab (owner's ask, 1.47.0): auction house flips, from the addon's purchase and sale records.

A flip = units bought on an auction house and later sold on one. Sales are paired with earlier purchases of the
same item, oldest purchase first (FIFO, account-wide since items move between characters by mail), and only with
purchases from the `window` days before the sale; what a sale can't be paired with (crafted, farmed, bought before
the records start or too long ago) isn't a flip and is left out.

Only purchases meant to be sold count (1.93.0, owner: a looted Righteous Orb was paired with two bought 19 days before to
use): the item was listed within LIST_WITHIN of buying it, or bought just after clicking it on the in-game Arbitrage page.
On 29 Dec 2026 every real flip had been listed within a day, everything else after two days to three weeks.

The house of each record comes from the addon (1.47.0): buys say where you stood, sales are told apart by the cut on
the invoice (15% = neutral). Older records say just "Auction" (house unknown) and count as your own house.

gain = sale price x (1 - that house's cut) - what those units cost - deposits lost along the way. A deposit comes
back when the listing sells; it's lost when the listing is cancelled or runs out (1.53.0, owner's ask: reposting a
falling item eats the flip). The addon records every post's deposit and every cancel (`lost_deposits`); each loss
goes to the oldest purchases of the item not sold yet at that time, and a sale takes its share along.
"""

from __future__ import annotations

from . import engine, ledger

WINDOW_DAYS = 30
LIST_WITHIN = 86400
NEUTRAL = "Neutral"


def house_of(src: str, own: str = "Horde"):
    """("Horde" / "Neutral" / ..., known?) from an "Auction@House" source; None for anything not an auction."""
    if not src or not src.startswith("Auction"):
        return None
    _, _, h = src.partition("@")
    return (h, True) if h else (own, False)


def cut_of(house: str) -> float:
    return engine.AH_CUT["Blackwater"] if house == NEUTRAL else engine.AH_CUT.get(house, 0.05)


def flips(data: dict, own: str = "Horde", window: int = WINDOW_DAYS, untagged=()) -> list[dict]:
    """Every flip, newest sale first. One row per auction sale record that could be paired (partly or wholly);
    purchases untagged by hand ("Not a flip") don't count."""
    return _pair(data, own, window, untagged=untagged)[0]


def arbitrage_tags(data: dict) -> dict[tuple, str]:
    """{(item, time bought): route} of purchases made just after clicking the item on the Arbitrage page."""
    tags = {}
    for r in data.get("flip_tags") or []:
        p = r.split(":")
        try:
            tags[(int(p[0]), int(p[1]))] = p[2] if len(p) > 2 else ""
        except (ValueError, IndexError):
            continue
    return tags


def meant_to_sell(data: dict):
    """f(item, time bought) -> was it bought to flip? (see the top of this file)"""
    tags, listed = arbitrage_tags(data), {}
    for r in data.get("deposits") or []:
        p = r.split(":")
        try:
            listed.setdefault(int(p[0]), []).append(int(p[3]))
        except (ValueError, IndexError):
            continue
    for k, t in (data.get("posted") or {}).items():
        listed.setdefault(int(k), []).append(int(t))
    for s in ledger.trades(data.get("sales", [])):       # posts are recorded since 1.53.0 only; a sale proves one
        if (s["src"] or "").startswith("Auction"):
            listed.setdefault(s["id"], []).append(s["t"])
    return lambda iid, t: (iid, t) in tags or any(t <= x <= t + LIST_WITHIN for x in listed.get(iid, ()))


def lost_deposits(data: dict, own: str = "Horde", now: float | None = None) -> dict[int, list[dict]]:
    """Per item, deposits lost: [{"t", "units", "per"}], oldest first. Each post ("id:qty:copper:time:house:hours")
    is a listing; sales on that house use up its oldest live listings (their deposits come back), cancels use them up
    with the deposit lost, and what's left when a listing runs out is lost then. Sales or cancels of listings posted
    before 1.53.0 (no record) take nothing."""
    now = now if now is not None else __import__("time").time()
    ev: dict[int, list[tuple]] = {}
    for r in data.get("deposits") or []:
        p = r.split(":")
        try:
            iid, qty, dep, t = int(p[0]), int(p[1]), int(p[2]), int(p[3])
            house, hours = (p[4] if len(p) > 4 and p[4] else own), (int(p[5]) if len(p) > 5 else 24)
        except (ValueError, IndexError):
            continue
        if qty > 0:
            ev.setdefault(iid, []).append((t, 1, "post", house, qty, dep / qty, t + hours * 3600))
    for r in data.get("cancels") or []:
        p = r.split(":")
        try:
            iid, qty, t = int(p[0]), int(p[1]), int(p[2])
        except (ValueError, IndexError):
            continue
        ev.setdefault(iid, []).append((t, 2, "cancel", p[3] if len(p) > 3 and p[3] else own, qty, 0, 0))
    for s in ledger.trades(data.get("sales", [])):
        h = house_of(s["src"], own)
        if h and s["id"] in ev:
            ev[s["id"]].append((s["t"], 0, "sale", h[0], s["qty"], 0, 0))
    out: dict[int, list[dict]] = {}
    for iid, items in ev.items():
        live: list[list] = []               # [left, per unit, ends, house]
        lost: list[dict] = []

        def expire(t):
            for L in live:
                if L[0] > 0 and L[2] <= t:
                    lost.append({"t": L[2], "units": L[0], "per": L[1]})
                    L[0] = 0

        for t, _, kind, house, qty, per, ends in sorted(items, key=lambda e: (e[0], e[1])):
            expire(t)
            if kind == "post":
                live.append([qty, per, ends, house])
                continue
            for L in live:
                if qty <= 0:
                    break
                if L[0] > 0 and L[3] == house:
                    take = min(L[0], qty)
                    L[0] -= take
                    qty -= take
                    if kind == "cancel" and L[1] > 0:
                        lost.append({"t": t, "units": take, "per": L[1]})
        expire(now)
        lost = [x for x in lost if x["per"] > 0]
        if lost:
            out[iid] = sorted(lost, key=lambda x: x["t"])
    return out


def _pair(data: dict, own: str, window: int, now: float | None = None, untagged=()):
    meant, untagged = meant_to_sell(data), set(untagged)
    buys: dict[int, list[dict]] = {}
    for b in sorted(ledger.trades(data.get("buys", [])), key=lambda r: r["t"]):
        h = house_of(b["src"], own)
        if h and meant(b["id"], b["t"]) and tag_key(b["id"], b["t"]) not in untagged:
            buys.setdefault(b["id"], []).append({**b, "house": h[0], "known": h[1], "left": b["qty"], "dep": 0.0})
    losses = lost_deposits(data, own, now)

    def charge(iid, upto):
        """deposits lost up to `upto` -> the oldest purchases still held then"""
        q = losses.get(iid)
        while q and q[0]["t"] <= upto:
            x = q.pop(0)
            units = x["units"]
            for lot in buys.get(iid, []):
                if units <= 0:
                    break
                if lot["left"] > 0 and lot["t"] <= x["t"] and x["t"] - lot["t"] <= window * 86400:
                    take = min(lot["left"], units)
                    lot["dep"] += take * x["per"]
                    units -= take

    out = []
    for s in sorted(ledger.trades(data.get("sales", [])), key=lambda r: r["t"]):
        h = house_of(s["src"], own)
        if not h:
            continue
        charge(s["id"], s["t"])
        need, cost, dep, lots = s["qty"], 0, 0.0, []
        for lot in buys.get(s["id"], []):
            if need <= 0:
                break
            if lot["left"] <= 0 or lot["t"] > s["t"] or s["t"] - lot["t"] > window * 86400:
                continue
            take = min(lot["left"], need)
            share = lot["dep"] * take / lot["left"]
            lot["dep"] -= share
            dep += share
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
            "deposits": dep, "gain": net - cost - dep, "roi": (net - cost - dep) / cost if cost else None,
            "held": held, "lots": lots})
    for iid in list(losses):
        charge(iid, float("inf"))             # losses after the last sale stay with the unsold purchases
    out.sort(key=lambda f: -f["t"])
    return out, buys


def tag_key(iid: int, t: int) -> str:
    return f"{iid}:{t}"


def open_flips(data: dict, own: str = "Horde", window: int = WINDOW_DAYS, untagged=(), now: float | None = None
               ) -> list[dict]:
    """Purchases bought to flip and not sold yet (1.49.0, owner's ask), newest first. A purchase counts
    as in meant_to_sell. What earlier sales already paired (FIFO) is taken off; purchases
    older than `window` days are left out (a sale can't pair with them any more), as are ones untagged by hand."""
    now = now or __import__("time").time()
    tags = arbitrage_tags(data)
    out = []
    for iid, lots in _pair(data, own, window, now, untagged)[1].items():
        for lot in lots:
            if lot["left"] <= 0 or now - lot["t"] > window * 86400:
                continue
            arb = (iid, lot["t"]) in tags
            out.append({"id": iid, "qty": lot["left"], "bought": lot["qty"], "unit": lot["unit"], "t": lot["t"],
                        "who": lot["who"], "house": lot["house"], "known": lot["known"],
                        "cost": lot["left"] * lot["unit"], "deposits": lot["dep"],
                        "why": "arbitrage" if arb else "posted",
                        "route": tags.get((iid, lot["t"]), ""), "key": tag_key(iid, lot["t"])})
    out.sort(key=lambda f: -f["t"])
    return out


def route(f: dict) -> str:
    return f"{f['buy_house']} → {f['sell_house']}"


def totals(rows: list[dict]) -> dict:
    cost = sum(f["cost"] for f in rows)
    gain = sum(f["gain"] for f in rows)
    deposits = sum(f.get("deposits", 0) for f in rows)
    by: dict[str, dict] = {}
    for f in rows:
        e = by.setdefault(route(f), {"n": 0, "gain": 0, "cost": 0})
        e["n"] += 1
        e["gain"] += f["gain"]
        e["cost"] += f["cost"]
    return {"n": len(rows), "units": sum(f["qty"] for f in rows), "cost": cost, "net": sum(f["net"] for f in rows),
            "gain": gain, "deposits": deposits, "roi": gain / cost if cost else None, "won": sum(1 for f in rows if f["gain"] > 0),
            "by_route": by}
