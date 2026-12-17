"""Price aggregation and crafting-profit math. Pure functions, no network."""
from __future__ import annotations

AH_CUT = {"Horde": 0.05, "Alliance": 0.05, "Blackwater": 0.15}

# Listing deposit = vendor sell price of the stack x house rate x a factor for the auction length.
# Game data for the rates, the classic duration factors confirmed by player measurements
# (umbralmarket.com/forever/auction-houses). Refunded when the item sells; lost when it expires
# or is cancelled. Minimum 1 copper per listing since the 17 Nov 2026 maintenance.
DEPOSIT_RATE = {"Horde": 0.05, "Alliance": 0.05, "Blackwater": 0.25}
DURATION_FACTOR = {2: 1, 8: 4, 24: 12}
MIN_DEPOSIT = 1
ASSUMED_SALE_RATE = 0.5  # no sale rate known: one expired listing per sale
MIN_SALE_RATE = 0.05     # caps the expected loss at 19 failed listings per sale

# "Recent" price: Forever's market moves fast, so recent days count most.
BLEND = ((1, 0.5), (3, 0.3), (7, 0.2))


def deposit(vendor_sell_unit, units=1, faction="Horde", hours=24) -> int:
    """Copper paid to list `units` of an item for `hours` hours."""
    rate = DEPOSIT_RATE.get(faction, 0.05) * DURATION_FACTOR.get(hours, 12)
    return max(MIN_DEPOSIT, int((vendor_sell_unit or 0) * units * rate))


def deposit_loss(dep: int, sale_rate) -> float:
    """Deposits you can expect to lose per sale: each listing sells with chance p, so a sale
    takes 1/p listings on average and (1 - p)/p of them expire and keep their deposit."""
    p = ASSUMED_SALE_RATE if sale_rate is None else sale_rate
    p = min(1.0, max(MIN_SALE_RATE, p))
    return dep * (1 - p) / p


def window_averages(own: list, series: list, now: float) -> dict:
    """{1: (avg, source), 3: ..., 7: ...} market averages over the last 1, 3 and 7 days.

    own:    your own scans, [[t, min, market, qty], ...]; used when they cover the window
    series: Umbral Market daily rows, [[day, market, qty], ...] oldest first
    """
    out = {}
    first = min((x[0] for x in own), default=None)
    for days, _ in BLEND:
        cutoff = now - days * 86400
        pts = [x[2] for x in own if x[0] >= cutoff and x[2]]
        if pts and first is not None and first <= cutoff + days * 86400 * 0.1:
            out[days] = (round(sum(pts) / len(pts)), "scans")
        elif series:
            tail = [r[1] for r in series[-days:] if r[1]]
            if tail:
                out[days] = (round(sum(tail) / len(tail)), "Umbral")
    return out


def blend(avgs: dict, fallback):
    """Weighted mix of the 1/3/7-day averages; weights of missing windows are spread over the rest."""
    have = [(avgs[d][0], w) for d, w in BLEND if d in avgs]
    if not have:
        return fallback
    total = sum(w for _, w in have)
    return round(sum(v * w for v, w in have) / total)
MARKET_SHARE = 0.15  # market value = average of the cheapest 15% of units listed


def normalize(listings: list[dict]) -> list[tuple[int, int, int]]:
    """Blizzard listings -> (item_id, unit_price_copper, quantity). Commodities carry
    unit_price; other items carry a buyout for the whole stack. Bid-only listings are skipped."""
    out = []
    for a in listings:
        item_id = (a.get("item") or {}).get("id")
        qty = a.get("quantity") or 1
        unit = a.get("unit_price")
        if unit is None and a.get("buyout") is not None:
            unit = round(a["buyout"] / qty)
        if item_id and unit and unit > 0:
            out.append((item_id, int(unit), int(qty)))
    return out


def aggregate(listings: list[tuple[int, int, int]]) -> dict[int, dict]:
    """Per item: min buyout, market value (cheapest 15% of units), units, listings."""
    by_item: dict[int, list[tuple[int, int]]] = {}
    for item_id, unit, qty in listings:
        by_item.setdefault(item_id, []).append((unit, qty))
    out = {}
    for item_id, rows in by_item.items():
        rows.sort()
        total = sum(q for _, q in rows)
        target = max(1, -(-int(total * MARKET_SHARE * 1000) // 1000))  # ceil
        taken = cost = 0
        for unit, qty in rows:
            take = min(qty, target - taken)
            cost += take * unit
            taken += take
            if taken >= target:
                break
        out[item_id] = {"min": rows[0][0], "market": round(cost / taken),
                        "qty": total, "listings": len(rows)}
    return out


def buy_cost(rows: list[tuple[int, int]], n: int):
    """Cost of actually buying n units walking up the order book (cheapest first)."""
    taken = cost = 0
    for unit, qty in sorted(rows):
        take = min(qty, n - taken)
        cost += take * unit
        taken += take
        if taken >= n:
            return cost
    return None


def can_learn(rec: dict, skill: int | None) -> bool:
    req = rec.get("required_skill")
    return skill is None or req is None or skill >= req


class Pricer:
    """Works out what each item costs you and what it sells for.

    Ingredient cost = the cheapest of: AH market price, vendor price (for items you mark as
    vendor-sold), or crafting it yourself from a recipe you can make (e.g. ore -> bar).
    """

    def __init__(self, prices, recipes_by_item, vendor_prices, price_field="market",
                 can_craft=lambda rec: True):
        self.prices = prices
        self.recipes_by_item = recipes_by_item
        self.vendor = vendor_prices
        self.field = price_field
        self.can_craft = can_craft
        self._memo: dict[int, tuple] = {}

    def ah(self, item_id):
        p = self.prices.get(item_id) or self.prices.get(str(item_id))
        return p[self.field] if p else None

    def cost(self, item_id, _stack=()):
        """(copper per unit, how) or (None, 'no price')."""
        if item_id in self._memo:
            return self._memo[item_id]
        options = []
        a = self.ah(item_id)
        if a:
            options.append((a, "AH"))
        v = self.vendor.get(item_id) or self.vendor.get(str(item_id))
        if v:
            options.append((v, "vendor"))
        if item_id not in _stack:
            rec = self.recipes_by_item.get(item_id)
            if rec and self.can_craft(rec):
                c = self.recipe_cost(rec, _stack + (item_id,))
                if c["total"] is not None:
                    options.append((c["total"] / rec.get("qty", 1), "craft"))
        best = min(options, default=(None, "no price"))
        if not _stack:
            self._memo[item_id] = best
        return best

    def recipe_cost(self, rec, _stack=()):
        total, parts, missing = 0, [], []
        for rid, n, *rest in rec["reagents"]:
            unit, how = self.cost(rid, _stack + (rec["item_id"],))
            name = rest[0] if rest else str(rid)
            if unit is None:
                missing.append(name)
                parts.append((rid, name, n, None, how))
            else:
                total += unit * n
                parts.append((rid, name, n, unit, how))
        return {"total": None if missing else total, "parts": parts, "missing": missing}


def evaluate(recipes, prices, vendor_prices, faction="Horde", skills=None, known=None,
             price_field="market", only_craftable=False, owned=None, vendor_sell=None,
             sale_rates=None, listing_hours=24):
    """One row per recipe with cost, sell value, profit and margin (all in copper).

    known:       if given, only these crafted-item IDs count as craftable (filter + make-vs-buy).
    owned:       recipes you already have; their plan start-up cost is 0.
    vendor_sell: {item id: vendor sell price}, for the listing deposit.
    sale_rates:  {item id: share of listings that sell}, for the deposits expected to be lost.
    Profit = sale after the cut - craft cost - deposits expected to be lost per sale.
    """
    vendor_sell = vendor_sell or {}
    sale_rates = sale_rates or {}
    skills = skills or {}
    owned = set(owned or ()) | set(known or ())
    cut = AH_CUT.get(faction, 0.05)
    by_item = {r["item_id"]: r for r in recipes}

    def can_craft(rec):
        if known is not None:
            return rec["item_id"] in known
        return can_learn(rec, skills.get(rec["profession"]))

    pricer = Pricer(prices, by_item, vendor_prices, price_field, can_craft)
    rows = []
    for rec in recipes:
        craftable = can_craft(rec)
        if only_craftable and not craftable:
            continue
        c = pricer.recipe_cost(rec)
        p = prices.get(rec["item_id"]) or prices.get(str(rec["item_id"]))
        sell_unit = p[price_field] if p else None
        qty = rec.get("qty", 1)
        revenue = sell_unit * qty * (1 - cut) if sell_unit else None
        iid = rec["item_id"]
        dep = deposit(vendor_sell.get(iid), qty, faction, listing_hours)
        rate = sale_rates.get(iid)
        loss = deposit_loss(dep, rate)
        profit = (revenue - c["total"] - loss
                  if (revenue is not None and c["total"] is not None) else None)
        # Start-up cost: the plan's AH price, if you don't have the recipe yet.
        plan_id = rec.get("plan_item_id")
        plan_price = None
        if plan_id and rec["item_id"] not in owned:
            pp = prices.get(plan_id) or prices.get(str(plan_id))
            plan_price = pp[price_field] if pp else None
        startup = plan_price or 0
        breakeven = None
        if startup and profit and profit > 0:
            breakeven = int(-(-startup // profit))  # crafts needed to pay the plan back
        rows.append({
            "recipe": rec,
            "cost": c["total"],
            "parts": c["parts"],
            "missing": c["missing"],
            "sell_unit": sell_unit,
            "revenue": revenue,
            "deposit": dep,
            "sale_rate": rate,
            "deposit_loss": loss,
            "profit": profit,
            "margin": (profit / c["total"]) if (profit is not None and c["total"]) else None,
            "listed": p["qty"] if p else 0,
            "listings": p["listings"] if p else 0,
            "startup": startup,
            "plan_on_ah": plan_price is not None,
            "plan_owned": bool(plan_id) and rec["item_id"] in owned,
            "breakeven": breakeven,
            "can_learn": can_learn(rec, skills.get(rec["profession"])),
            "craftable": craftable,
        })
    rows.sort(key=lambda r: (r["profit"] is None, -(r["profit"] or 0)))
    return rows


def gold_short(copper) -> str:
    """Compact money for tables: '21g 80s', '65s 05c', '37c'."""
    if copper is None:
        return "—"
    sign = "-" if copper < 0 else ""
    c = int(round(abs(copper)))
    g, s, c = c // 10000, (c // 100) % 100, c % 100
    if g:
        return f"{sign}{g:,}g {s:02d}s"
    if s:
        return f"{sign}{s}s {c:02d}c"
    return f"{sign}{c}c"


def gold(copper) -> str:
    if copper is None:
        return "—"
    sign = "-" if copper < 0 else ""
    c = int(round(abs(copper)))
    g, s, c = c // 10000, (c // 100) % 100, c % 100
    if g:
        return f"{sign}{g}g {s:02d}s {c:02d}c"
    if s:
        return f"{sign}{s}s {c:02d}c"
    return f"{sign}{c}c"


# ---------------------------------------------------------------- sales detection
# Blizzard's API shows what is listed, never what sold. ForgeLedger infers sales by comparing
# consecutive hourly snapshots of the same house:
#   * A listing that shrank (part of a commodity stack bought) is a sale of the difference.
#   * A listing that vanished is a sale only if it could NOT have expired in the gap, judged by
#     its time-left bucket (VERY_LONG = 12h+ left, LONG = 2h+, MEDIUM = 30m+, SHORT = unknown),
#   * and only if it was priced like something a buyer would pick: buyers take the cheapest
#     first, so nothing cheaper may still be listed (gear: within 15% of the cheapest left).
# Cancelled auctions that pass both tests are still counted, so treat numbers as estimates.
MIN_HOURS_LEFT = {"VERY_LONG": 12.0, "LONG": 2.0, "MEDIUM": 0.5, "SHORT": 0.0}
MAX_GAP_HOURS = 6.0


def snapshot(raw: list[dict], tracked: set[int]) -> list[list]:
    """Compact listings for tracked items: [auction_id, item_id, qty, unit_price, time_left, gear]."""
    out = []
    for a in raw:
        item_id = (a.get("item") or {}).get("id")
        if item_id not in tracked or a.get("id") is None:
            continue
        qty = a.get("quantity") or 1
        unit = a.get("unit_price")
        gear = unit is None
        if unit is None and a.get("buyout") is not None:
            unit = round(a["buyout"] / qty)
        if not unit:
            continue  # bid-only listings can't be priced
        out.append([a["id"], item_id, int(qty), int(unit), a.get("time_left") or "SHORT", gear])
    return out


def detect_sales(prev: list[list], cur: list[list], gap_hours: float) -> dict[int, list[tuple]]:
    """{item_id: [(units, unit_price), ...]} sold between two snapshots."""
    if not prev or gap_hours <= 0 or gap_hours > MAX_GAP_HOURS:
        return {}
    now = {a[0]: a for a in cur}
    cheapest: dict[int, int] = {}
    for a in cur:
        cheapest[a[1]] = min(cheapest.get(a[1], a[3]), a[3])
    sold: dict[int, list[tuple]] = {}
    for aid, item, qty, unit, left, gear in prev:
        still = now.get(aid)
        if still is not None:
            if still[2] < qty:  # partial buy of a commodity stack
                sold.setdefault(item, []).append((qty - still[2], unit))
            continue
        if MIN_HOURS_LEFT.get(left, 0.0) < gap_hours:
            continue  # might simply have expired
        low = cheapest.get(item)
        if low is not None:
            if gear and unit > low * 1.15:
                continue
            if not gear and unit > low:
                continue
        sold.setdefault(item, []).append((qty, unit))
    return sold


def demand(sales_log: list[list], observed_hours: float, now: float, days: int = 7) -> dict:
    """Summarise [ts, units, unit_price] sale events over the last `days` days."""
    cutoff = now - days * 86400
    recent = [s for s in sales_log if s[0] >= cutoff]
    units = sum(s[1] for s in recent)
    hours = min(observed_hours, days * 24)
    avg = round(sum(s[1] * s[2] for s in recent) / units) if units else None
    return {
        "units": units,
        "per_day": (units / hours * 24) if hours >= 1 else None,
        "avg_price": avg,
        "last_sale": max((s[0] for s in recent), default=None),
        "hours": hours,
    }
