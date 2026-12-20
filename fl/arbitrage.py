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
"""

from __future__ import annotations

import math
import statistics

from . import engine

HORDE, NEUTRAL = "Horde", "Blackwater"
# a selling price more than this far above the item's usual daily low is a momentary gap (owner, 1.47.4: Runecloth
# Bags "at 50g" when one scan caught 3 left of the usual ~100 at 2g): such sales are valued at the usual low
SPIKE = 1.25
DIRECTIONS = ((HORDE, NEUTRAL), (NEUTRAL, HORDE))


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


def find(horde: dict, neutral: dict, vendor_sell, per_day, sale_rate, daily, now: float,
         days: float = 1.0, budget: int | None = None, hours: int = 24) -> list[dict]:
    """Every opportunity, both ways.
    horde / neutral: {item id str: aggregated price dict}; vendor_sell(id) -> copper or None;
    per_day(house, id) -> units sold a day or None; sale_rate(house, id) -> share of listings that sell or None;
    daily(house, id) -> [[day, min, ...], ...] for the stability check."""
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
    out.sort(key=lambda o: -o["profit"])
    return out
