"""The Arbitrage tab (owner's ask, 1.45.0; finished 1.45.1): buying on one auction house and selling on the other,
your faction's house and the neutral (Blackwater) one, both ways. Any character can use the neutral house, so a
trade is: buy here, walk to Booty Bay / Gadgetzan / Everlook (or back), post there.

Per item and direction:
- sell price on the selling house = its "smart" price (engine.sell_price: the cheapest listing, stray units
  skipped), what you'd undercut;
- net each = sell price after that house's cut (5%, 15% neutral) less the deposits expected to be lost per sale
  (deposit x (1 - p) / p; the neutral deposit is 5x yours; p = the item's sale rate when known, else 50%);
- buy up the other house's listings, cheapest first, while a unit costs less than net each; at most what the
  selling house sells in `days` (its measured sales a day), or, with no sales measured there yet, the units it has
  listed now (flagged "no sales data");
- profit = sum over those units of (net each - unit price).
Stability: the selling price against its median daily low over the last 7 days. Above it, the gap may be a blip.

Same-house trades (owner's ask, 1.51.0; `same_house`): buy listings far under an item's usual price and relist them
on the same house. The selling price is what's left once you've bought: the next price level up (you undercut it),
at most the house's usual daily low (7-day median before today); items with no usual low are skipped (no way to
tell an odd listing from the going rate). How deep to buy is the depth with the most profit.
"""

from __future__ import annotations

import math
import statistics

from . import engine

HORDE, NEUTRAL = "Horde", "Blackwater"
# a selling price more than this far above the item's usual daily low is a momentary gap (owner, 1.47.4: Runecloth
# Bags "at 50g" when one scan caught 3 left of the usual ~100 at 2g): such sales are valued at the usual low
SPIKE = 1.25
# a sales rate counts as measured once sales were seen in this many different scans within the week (owner, 1.91.0: a
# Hippogryph Hatchling "sold 0.5 a day" from one listing gone in 52 h of scans, which may as well have been taken down;
# several gone at once are one seller or buyer). Of neutral items with one sale in half the scans, about half had none in
# the other half; with 3-5, a fifth.
MIN_SEEN = 3
DIRECTIONS = ((HORDE, NEUTRAL), (NEUTRAL, HORDE))
SAME = (HORDE, NEUTRAL)          # same-house trades on each house (1.51.0)


def route_code(buy: str, sell: str) -> str:
    """"hn" / "nh" across houses, "hh" / "nn" on one house (the in-game page and flip tags use these)."""
    return ("n" if buy == NEUTRAL else "h") + ("n" if sell == NEUTRAL else "h")


def label(house: str) -> str:
    return "Neutral" if house == NEUTRAL else house


def ladder(p: dict) -> list[list[int]]:
    lad = p.get("ladder") or []
    if lad:
        return [list(x) for x in lad]
    if p.get("min"):
        return [[p["min"], p.get("qty") or 1]]
    return []


def median_low(daily: list, now: float, days: int = 7):
    """Median of the daily lows ([day, min, ...] rows) over the last `days` days, before today."""
    today = int(now) // 86400 * 86400
    lows = [r[1] for r in daily if today - days * 86400 <= r[0] < today and r[1]]
    return statistics.median(lows) if lows else None


# Highlighting (owner's ask, 1.50.0: "higher margin with a wider price spread"; irregularly low listings are what
# they look for). A deal: return >= DEAL_ROI and >= DEAL_MIN profit; a big deal: return >= BIG_ROI. A low listing:
# the cheapest on the buying house is at most DIP of that house's usual daily low (7-day median, days before today).
DEAL_ROI = 0.5
BIG_ROI = 1.0
DEAL_MIN = 10000        # 1g
DIP = 0.7


def deal(o: dict) -> int:
    """0 = ordinary, 1 = deal, 2 = big deal (return over BIG_ROI, or a deal bought from an unusually low listing)."""
    roi = o.get("roi") or 0
    # the selling price must be checkable against its usual daily low: with no price history there, a huge "return"
    # is usually one odd listing on a thin market (Trophy Raptor Skull at x500 on the first try)
    if not o.get("sell_median"):
        return 0
    if roi < DEAL_ROI or o.get("profit", 0) < DEAL_MIN:
        return 0
    low = o.get("dip") is not None and o["dip"] <= DIP
    return 2 if roi >= BIG_ROI or low else 1


def opportunity(iid, buy_p: dict, sell_p: dict, sell_house: str, vendor_sell, sell_per_day, sale_rate,
                days: float = 1.0, budget: int | None = None, hours: int = 24, usual=None) -> dict | None:
    """One item, one direction. None when nothing can be bought below the net selling price.
    usual: the selling house's usual daily low (7-day median); a cheapest listing far above it counts at it."""
    now_price = engine.sell_price(sell_p)
    if not now_price:
        return None
    spike = bool(usual) and now_price > usual * SPIKE
    sell = min(now_price, usual) if spike else now_price
    cut = engine.AH_CUT.get(sell_house, 0.05)
    dep = engine.deposit(vendor_sell or 0, 1, sell_house, hours) if vendor_sell is not None else None
    loss = engine.deposit_loss(dep, sale_rate) if dep is not None else 0
    net = sell * (1 - cut) - loss
    if sell_per_day:
        cap = max(1, math.ceil(sell_per_day * days))
        measured = True
    else:
        cap = max(1, int(sell_p.get("qty") or 1))
        measured = False
    n = cost = 0
    top = None
    for unit, qty in ladder(buy_p):
        if unit >= net:
            break
        take = min(qty, cap - n)
        if budget is not None:
            take = min(take, max(0, (budget - cost) // unit))
        if take <= 0:
            break
        n += take
        cost += take * unit
        top = unit
        if n >= cap:
            break
    if not n:
        return None
    profit = net * n - cost
    return {"id": int(iid), "n": n, "cost": cost, "buy_avg": cost / n, "buy_top": top, "buy_min": ladder(buy_p)[0][0],
            "sell": sell, "sell_now": now_price, "spike": spike, "net": net, "each": net - cost / n, "profit": profit, "roi": profit / cost if cost else None,
            "cap": cap, "measured": measured, "per_day": sell_per_day, "deposit": dep,
            "vendor_known": vendor_sell is not None, "sell_qty": sell_p.get("qty"), "buy_qty": buy_p.get("qty")}


def same_house(iid, p: dict, house: str, vendor_sell, per_day, sale_rate, usual, days: float = 1.0,
               budget: int | None = None, hours: int = 24, recent=None) -> dict | None:
    """Buy under the usual price and relist on the same house. None without a usual daily low or a profit."""
    lad = ladder(p)
    if usual and recent:
        usual = min(usual, recent)       # a falling market: the last few days, not the week, say what it sells for
    if not usual or not lad or lad[0][0] >= usual:
        return None
    cut = engine.AH_CUT.get(house, 0.05)
    dep = engine.deposit(vendor_sell or 0, 1, house, hours) if vendor_sell is not None else None
    loss = engine.deposit_loss(dep, sale_rate) if dep is not None else 0
    cap = max(1, math.ceil(per_day * days)) if per_day else None
    best = None
    n = cost = 0
    for k, (unit, qty) in enumerate(lad):
        if unit >= usual:
            break
        take = qty if cap is None else min(qty, cap - n)
        if budget is not None:
            take = min(take, max(0, (budget - cost) // unit))
        if take <= 0:
            break
        n += take
        cost += take * unit
        # what's left to undercut: the rest of this level if any stays, else the next level; past the levels the scan
        # kept (the cheapest half of the units) the price is unknown, so no higher than the last one; never above usual
        # (first try: Flask of Supreme Power "4,000g profit" from units assumed at last week's price after a crash)
        nxt = unit if take < qty or k + 1 >= len(lad) else lad[k + 1][0]
        sell = min(nxt, usual)
        net = sell * (1 - cut) - loss
        profit = net * n - cost
        if profit > 0 and (best is None or profit > best["profit"]):
            best = {"n": n, "cost": cost, "top": unit, "sell": sell, "net": net, "profit": profit}
        if cap is not None and n >= cap:
            break
    if not best:
        return None
    b = best
    return {"id": int(iid), "n": b["n"], "cost": b["cost"], "buy_avg": b["cost"] / b["n"], "buy_top": b["top"],
            "buy_min": lad[0][0], "sell": b["sell"], "sell_now": b["sell"], "spike": False, "net": b["net"],
            "each": b["net"] - b["cost"] / b["n"], "profit": b["profit"], "roi": b["profit"] / b["cost"],
            "cap": cap or b["n"], "measured": bool(per_day), "per_day": per_day, "deposit": dep,
            "vendor_known": vendor_sell is not None, "sell_qty": p.get("qty"), "buy_qty": p.get("qty"), "same": True}


def find(horde: dict, neutral: dict, vendor_sell, per_day, sale_rate, daily, now: float,
         days: float = 1.0, budget: int | None = None, hours: int = 24, seen=None) -> list[dict]:
    """Every opportunity, both ways.
    horde / neutral: {item id str: aggregated price dict}; vendor_sell(id) -> copper or None;
    per_day(house, id) -> units sold a day or None; sale_rate(house, id) -> share of listings that sell or None;
    daily(house, id) -> [[day, min, ...], ...] for the stability check; seen(house, id) -> in how many scans sales were
    seen, None when the rate isn't from our own scans: under MIN_SEEN it isn't "measured" (still capped by it)."""
    out = []
    for buy_house, sell_house in DIRECTIONS:
        buy_items = horde if buy_house == HORDE else neutral
        sell_items = neutral if sell_house == NEUTRAL else horde
        for k, sp in sell_items.items():
            bp = buy_items.get(k)
            if not bp or not sp.get("qty") or not bp.get("qty"):
                continue
            iid = int(k)
            med = median_low(daily(sell_house, iid) or [], now)
            o = opportunity(iid, bp, sp, sell_house, vendor_sell(iid), per_day(sell_house, iid),
                            sale_rate(sell_house, iid), days, budget, hours, usual=med)
            if not o:
                continue
            buy_med = median_low(daily(buy_house, iid) or [], now)
            o.update(buy=buy_house, sell_house=sell_house, sell_median=med,
                     stable=(o["sell_now"] / med) if med else None,
                     buy_median=buy_med, dip=(o["buy_min"] / buy_med) if buy_med else None,
                     spread=o["sell"] / o["buy_avg"] if o["buy_avg"] else None)
            o["deal"] = deal(o)
            out.append(o)
    for house in SAME:
        items = horde if house == HORDE else neutral
        for k, p in items.items():
            if not p.get("qty"):
                continue
            iid = int(k)
            lows = daily(house, iid) or []
            med = median_low(lows, now)
            o = same_house(iid, p, house, vendor_sell(iid), per_day(house, iid), sale_rate(house, iid), med,
                           days, budget, hours, recent=median_low(lows, now, days=3))
            if not o:
                continue
            o.update(buy=house, sell_house=house, sell_median=med, stable=o["sell"] / med, buy_median=med,
                     dip=o["buy_min"] / med, spread=o["sell"] / o["buy_avg"])
            o["deal"] = deal(o)
            out.append(o)
    for o in out:
        o["seen"] = seen(o["sell_house"], o["id"]) if seen and o["per_day"] else None
        if o["seen"] is not None and o["seen"] < MIN_SEEN:
            o["measured"] = False
        o["route"] = route_code(o["buy"], o["sell_house"])
    out.sort(key=lambda o: -o["profit"])
    return out
