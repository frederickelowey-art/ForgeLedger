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
        # the cheapest price levels, for buying a quantity and spotting stray cheap listings
        ladder: list[list[int]] = []
        held = 0
        for unit, qty in rows:
            if ladder and ladder[-1][0] == unit:
                ladder[-1][1] += qty
            elif len(ladder) >= LADDER_LEVELS or held >= total * LADDER_SHARE:
                break
            else:
                ladder.append([unit, qty])
            held += qty
        out[item_id] = {"min": rows[0][0], "market": round(cost / taken),
                        "qty": total, "listings": len(rows), "ladder": ladder}
    return out


LADDER_LEVELS = 12   # price levels kept per item (cheapest first)...
LADDER_SHARE = 0.5   # ...until they hold half the units listed
STRAY_SHARE = 0.05   # cheapest listings holding under 5% of the units...
STRAY_GAP = 0.85     # ...and more than 15% below the next price level are strays


def sell_price(p: dict):
    """The "smart" price basis (owner's ask, 1.31.0), selling side: what an item sells for now is
    the cheapest listing (you undercut it), unless that's a few stray units well below the rest
    (under STRAY_SHARE of the units, over 15% below the next level); then the price where real
    supply starts. Without a ladder (older data), the cheapest listing."""
    lad = p.get("ladder")
    if not lad:
        return p.get("min") or p.get("market")
    total = p.get("qty") or sum(q for _, q in lad)
    held = 0
    for i, (unit, qty) in enumerate(lad):
        held += qty
        nxt = lad[i + 1][0] if i + 1 < len(lad) else None
        if nxt and held < total * STRAY_SHARE and unit < STRAY_GAP * nxt:
            continue
        return unit
    return lad[-1][0]


def buy_price(p: dict, n: float = 1):
    """The "smart" basis, buying side: the average unit price of actually buying n units, cheapest
    listings first (one unit: the cheapest listing, strays included: you can buy them). Units past
    the kept ladder cost the higher of its last level and the market value."""
    lad = p.get("ladder")
    cheapest = p.get("min") or p.get("market")
    n = int(-(-n // 1)) if n else 1
    if not lad or n <= 1:
        return cheapest
    left, cost = n, 0
    for unit, qty in lad:
        take = min(qty, left)
        cost += take * unit
        left -= take
        if not left:
            break
    if left:
        cost += left * max(lad[-1][0], p.get("market") or 0)
    return cost / n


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

    def ah(self, item_id, n=1):
        p = self.prices.get(item_id) or self.prices.get(str(item_id))
        if not p:
            return None
        if self.field == "smart":
            return buy_price(p, n)
        return p[self.field]

    def cost(self, item_id, _stack=(), n=1):
        """(copper per unit, how) or (None, 'no price'); n = units bought (the "smart" basis
        prices buying that many)."""
        key = (item_id, n)
        if key in self._memo:
            return self._memo[key]
        options = []
        a = self.ah(item_id, n)
        if a:
            options.append((a, "AH"))
        v = self.vendor.get(item_id) or self.vendor.get(str(item_id))
        if v:
            options.append((v, "vendor"))
        if item_id not in _stack:
            rec = self.recipes_by_item.get(item_id)
            if rec and self.can_craft(rec):
                c = self.recipe_cost(rec, _stack + (item_id,),
                                     crafts=max(1, -(-n // rec.get("qty", 1))))
                if c["total"] is not None:
                    options.append((c["total"] / rec.get("qty", 1), "craft"))
        best = min(options, default=(None, "no price"))
        if not _stack:
            self._memo[key] = best
        return best

    def recipe_cost(self, rec, _stack=(), crafts=1):
        """Reagent cost of one craft, buying for `crafts` crafts at once."""
        total, parts, missing = 0, [], []
        for rid, n, *rest in rec["reagents"]:
            unit, how = self.cost(rid, _stack + (rec["item_id"],), n * crafts if crafts > 1 else n)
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
             sale_rates=None, listing_hours=24, crafts=None):
    """One row per recipe with cost, sell value, profit and margin (all in copper).

    known:       if given, only these crafted-item IDs count as craftable (filter + make-vs-buy).
    owned:       recipes you already have; their plan start-up cost is 0.
    vendor_sell: {item id: vendor sell price}, for the listing deposit.
    sale_rates:  {item id: share of listings that sell}, for the deposits expected to be lost.
    crafts:      {item id: crafts in a session}: with the "smart" basis, reagents are priced at
                 buying that many crafts' worth (walking up the listings).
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
        c = pricer.recipe_cost(rec, crafts=max(1, (crafts or {}).get(rec["item_id"]) or 1))
        p = prices.get(rec["item_id"]) or prices.get(str(rec["item_id"]))
        if not p:
            sell_unit = None
        elif price_field == "smart":
            sell_unit = sell_price(p)
        else:
            sell_unit = p[price_field]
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
            plan_price = (buy_price(pp) if price_field == "smart" else pp[price_field]) if pp else None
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
            "unlisted": bool(p and p.get("unlisted")),   # none listed now: priced at the recent average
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


def merge_sales(log: list[list], oldest: float) -> list[list]:
    """One row per scan and price, from `oldest` on: units at one price in one scan add up (1.93.0; it was a row a listing,
    735,000 of them in 12 days)."""
    out: dict[tuple, list] = {}
    for t, units, unit in log:
        if t >= oldest:
            row = out.setdefault((t, unit), [t, 0, unit])
            row[1] += units
    return list(out.values())


def thin_history(rows: list[list], oldest: float) -> list[list]:
    """[t, min, market, qty] points from `oldest` on, without repeats within the hour: Blizzard publishes hourly and the
    collector runs every 20 minutes. The last point always stays."""
    out: list[list] = []
    for i, r in enumerate(rows):
        if r[0] < oldest:
            continue
        if out and i < len(rows) - 1 and r[1:] == out[-1][1:] and 0 <= r[0] - out[-1][0] < 3000:
            continue
        out.append(r)
    return out


# a vanished listing that comes back as a new listing of the same quantity at this share of its price counts as
# cancelled and reposted, not sold (owner, 1.47.6: cancel-and-repost made Runecloth Bags "sell" 334 a day)
REPOST_BAND = (0.80, 1.05)
REPOST_MIN = 3


def detect_sales(prev: list[list], cur: list[list], gap_hours: float, reposts: bool = True) -> dict[int, list[tuple]]:
    """{item_id: [(units, unit_price), ...]} sold between two snapshots."""
    if not prev or gap_hours <= 0 or gap_hours > MAX_GAP_HOURS:
        return {}
    now = {a[0]: a for a in cur}
    cheapest: dict[int, int] = {}
    for a in cur:
        cheapest[a[1]] = min(cheapest.get(a[1], a[3]), a[3])
    # new listings (ids the last snapshot didn't have), per item and quantity, to match reposts against
    fresh: dict[tuple, list[int]] = {}
    if reposts:
        old = {a[0] for a in prev}
        for a in cur:
            if a[0] not in old:
                fresh.setdefault((a[1], a[2]), []).append(a[3])
        for v in fresh.values():
            v.sort()
    sold: dict[int, list[tuple]] = {}
    matched: dict[int, list[tuple]] = {}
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
        back = fresh.get((item, qty))
        if back:
            lo, hi = unit * REPOST_BAND[0], unit * REPOST_BAND[1]
            hit = next((i for i, u in enumerate(back) if lo <= u <= hi), None)
            if hit is not None:
                back.pop(hit)      # each new listing explains one vanished listing at most
                matched.setdefault(item, []).append((qty, unit))
                continue
        sold.setdefault(item, []).append((qty, unit))
    # one or two matches are as likely a sale plus someone else's new listing: only a bulk repost (REPOST_MIN or
    # more listings of the item coming back in one gap) is taken as cancelled
    for item, events in matched.items():
        if len(events) < REPOST_MIN:
            sold.setdefault(item, []).extend(events)
    return sold


def demand(sales_log: list[list], observed_hours: float, now: float, days: int = 7, fill: float | None = None) -> dict:
    """Summarise [ts, units, unit_price] sale events over the last `days` days. fill: sold a day according to EverlookDB;
    it counts for the hours our scans missed (owner's ask, 1.93.0), ours for the hours they saw ("own_per_day")."""
    cutoff = now - days * 86400
    recent = [s for s in sales_log if s[0] >= cutoff]
    units = sum(s[1] for s in recent)
    hours = min(observed_hours, days * 24)
    avg = round(sum(s[1] * s[2] for s in recent) / units) if units else None
    own = (units / hours * 24) if hours >= 1 else None
    return {
        "units": units,
        "per_day": own if fill is None else units / days + fill * (1 - hours / (days * 24)),
        "own_per_day": own,
        "avg_price": avg,
        "last_sale": max((s[0] for s in recent), default=None),
        "hours": hours,
    }


# ------------------------------------------------------------------ time and liquidity
# How much gold an hour of crafting makes, choosing for each reagent whether to buy it or craft
# it yourself (e.g. smelt your own bars), and how much of it the market will actually buy.
WINDOWS = (15, 30, 45, 60)  # minutes


def _pareto(opts: list[dict], keep: int = 8) -> list[dict]:
    """Options no other option beats on both cost and time, cheapest first."""
    out = []
    for o in sorted(opts, key=lambda o: (o["cost"], o["secs"])):
        if not out or o["secs"] < out[-1]["secs"] - 1e-9:
            out.append(o)
    return out[:keep]


def _scaled(d: dict, k: float) -> dict:
    return {i: n * k for i, n in d.items()}


def _merge(a: dict, b: dict) -> dict:
    out = dict(a)
    for i, n in b.items():
        out[i] = out.get(i, 0) + n
    return out


class TimePlanner:
    """Buy-or-craft options for each item, as (cost, crafting seconds) per unit.

    buy_price(item) -> copper or None: what buying one costs (AH or vendor, no crafting).
    casts: {crafted item id: cast seconds}; a recipe without one can't be crafted here.
    """

    def __init__(self, recipes_by_item, buy_price, can_craft, casts):
        self.by_item = recipes_by_item
        self.buy_price = buy_price
        self.can_craft = can_craft
        self.casts = casts
        self._memo: dict[int, list] = {}

    def unit_options(self, item_id, _stack=()) -> list[dict]:
        if item_id in self._memo:
            return self._memo[item_id]
        opts = []
        price = self.buy_price(item_id)
        if price:
            opts.append({"cost": price, "secs": 0.0, "buys": {item_id: 1}, "crafts": {}})
        rec = self.by_item.get(item_id)
        if rec and item_id not in _stack and self.can_craft(rec) and \
                self.casts.get(item_id) is not None:
            qty = rec.get("qty", 1) or 1
            for o in self.recipe_options(rec, _stack + (item_id,)):
                opts.append({"cost": o["cost"] / qty, "secs": o["secs"] / qty,
                             "buys": _scaled(o["buys"], 1 / qty),
                             "crafts": _merge(_scaled(o["crafts"], 1 / qty), {item_id: 1 / qty})})
        opts = _pareto(opts)
        if not _stack:
            self._memo[item_id] = opts
        return opts

    def recipe_options(self, rec, _stack=()) -> list[dict]:
        """Options for one craft of `rec` (its own cast included), cheapest first."""
        combos = [{"cost": 0.0, "secs": float(self.casts.get(rec["item_id"]) or 0),
                   "buys": {}, "crafts": {}}]
        for rid, n, *_ in rec["reagents"]:
            sub = self.unit_options(rid, _stack + (rec["item_id"],))
            if not sub:
                return []
            combos = _pareto([{"cost": c["cost"] + n * s["cost"], "secs": c["secs"] + n * s["secs"],
                               "buys": _merge(c["buys"], _scaled(s["buys"], n)),
                               "crafts": _merge(c["crafts"], _scaled(s["crafts"], n))}
                              for c in combos for s in sub])
        return combos


def attach_time_options(rows, planner: TimePlanner) -> None:
    """Adds to each evaluate() row: "options" (each with profit and secs per craft, one per
    buy-or-craft choice worth considering) and "gph" (best gold per hour of crafting).
    Time is cast times only: the craft's own and those of anything you make for it."""
    for r in rows:
        rec = r["recipe"]
        r["options"], r["gph"] = [], None
        if r["revenue"] is None or planner.casts.get(rec["item_id"]) is None:
            continue
        for o in planner.recipe_options(rec):
            profit = r["revenue"] - o["cost"] - r["deposit_loss"]
            r["options"].append({**o, "profit": profit})
        best = max((o["profit"] / o["secs"] for o in r["options"] if o["secs"] > 0),
                   default=None)
        r["gph"] = best * 3600 if best is not None else None


def _hull(options: list[dict]) -> list[dict]:
    """Profitable options on the upper hull of (seconds, profit) from the origin: each next
    one adds profit at a lower rate per extra second than the one before."""
    pts = sorted((o for o in options if o["profit"] > 0 and o["secs"] > 0),
                 key=lambda o: o["secs"])
    hull: list[dict] = []
    for o in pts:
        while hull:
            t0, p0 = (hull[-2]["secs"], hull[-2]["profit"]) if len(hull) > 1 else (0.0, 0.0)
            t1, p1 = hull[-1]["secs"], hull[-1]["profit"]
            if (p1 - p0) * (o["secs"] - t0) <= (o["profit"] - p0) * (t1 - t0):
                hull.pop()  # o makes hull[-1] redundant
            else:
                break
        if not hull or o["profit"] > hull[-1]["profit"]:
            hull.append(o)
    return hull


def plan_window(rows, minutes: float, caps: dict) -> dict:
    """Most gold from `minutes` of crafting, across recipes and their buy-or-craft options.

    caps: {item id: units the market will take} (rows without one are left out).
    Greedy over hull segments (best gold per second first): optimal for the continuous problem,
    then whole crafts. Returns {"gold", "secs", "steps": [{row, option, n}]}.
    """
    segs = []
    for r in rows:
        cap = caps.get(r["recipe"]["item_id"]) or 0
        hull = _hull(r.get("options") or [])
        prev_t = prev_p = 0.0
        for level, o in enumerate(hull):
            dt, dp = o["secs"] - prev_t, o["profit"] - prev_p
            segs.append((dp / dt, r, level, dt, cap, hull))
            prev_t, prev_p = o["secs"], o["profit"]
    segs.sort(key=lambda s: -s[0])
    left = minutes * 60.0
    units: dict[int, list[float]] = {}  # id(row) -> units that reached each hull level
    for rate, r, level, dt, cap, hull in segs:
        if left <= 0:
            break
        got = units.setdefault(id(r), [0.0] * len(hull))
        limit = cap if level == 0 else got[level - 1]
        n = min(limit, left / dt)
        if n <= 0:
            continue
        got[level] = n
        left -= n * dt
    steps, gold, secs = [], 0.0, 0.0
    rows_by_id = {id(r): r for r in rows}
    for rid, got in units.items():
        r = rows_by_id[rid]
        hull = _hull(r["options"])
        whole = [int(g + 1e-6) for g in got]
        for level in range(len(hull)):
            n = whole[level] - (whole[level + 1] if level + 1 < len(hull) else 0)
            if n > 0:
                o = hull[level]
                steps.append({"row": r, "option": o, "n": n})
                gold += n * o["profit"]
                secs += n * o["secs"]
    steps.sort(key=lambda s: -s["n"] * s["option"]["profit"])
    return {"gold": gold, "secs": secs, "steps": steps}


def demand_cap(per_day, share: float, days: float) -> int:
    """Units of an item the market will take from you while you wait `days` to sell."""
    if not per_day:
        return 0
    return int(per_day * share * days)


def craft_cap(per_day, share: float, hours: float, qty: float = 1, cooldown=None) -> int:
    """Crafts worth making in a session: the items that sell in the trade window (sold/day x
    your share x hours/24) divided by items per craft (a bronze smelt makes 2 bars, ammo 200),
    and no more than a cooldown allows (Mooncloth, transmutes: one per cooldown, at least 1)."""
    units = demand_cap(per_day, share, hours / 24)
    n = int(units // (qty or 1))
    if cooldown:
        n = min(n, max(1, int(hours * 3600 // cooldown)))
    return n


def hours_to_sell(per_day):
    """About how long until the next sale at market price (you're first in line)."""
    return 24.0 / per_day if per_day else None


# ---------------------------------------------------------------- profession leveling
# Working Overtime: a point multiplies the chance by 4% more. Whether the talent really works is measured
# (fl/craftlog.py): callers pass the character's rank while the evidence says it does, 0 while it doesn't.
OVERTIME_EFFECT = 0.04


def skillup_chance(skill: int, yellow: int, gray: int, overtime: int = 0) -> float:
    """Chance one craft raises the skill: certain while orange (below yellow), then falling in
    a straight line to nothing at gray, (gray - skill) / (gray - yellow), the formula players
    measured in Classic. Working Overtime (`overtime` points) multiplies it by 1 + OVERTIME_EFFECT a point."""
    if skill >= gray:
        return 0.0
    if skill < yellow or gray <= yellow:
        return 1.0
    bonus = max(0, min(5, overtime or 0)) * OVERTIME_EFFECT
    return min(1.0, (gray - skill) / (gray - yellow) * (1 + bonus))


def learn_level(rec: dict) -> int:
    """Skill a recipe can be learned at: "learn_at" when known (What's Training, or 1 for
    recipes that come with the profession), else its orange level, else its yellow one."""
    for k in ("learn_at", "orange", "yellow"):
        if rec.get(k) is not None:
            return rec[k]
    return 1


def level_route(recipes: list[dict], start: int, target: int, overtime: int = 0) -> dict:
    """The cheapest way from skill `start` to `target`.

    recipes: {"key", "orange", "yellow", "gray", "each": copper per craft, "learn": one-time
    copper (trainer fee, plan price; 0 if known)}; recipes with each=None are skipped.
    Each step uses one recipe for a run of skill points; a point at skill s takes 1/chance(s)
    crafts on average (overtime: Working Overtime points). Dynamic programming over skill
    points; a recipe's one-time cost is paid once per run (a route that comes back to a recipe
    pays again, which rarely matters).
    Returns {"steps": [{"rec", "from", "to", "crafts", "reagents_cost", "learn"}], "total",
    "crafts", "stuck_at": skill no recipe can raise, or None}.
    """
    usable = [r for r in recipes if r.get("each") is not None and r["gray"] > start
              and learn_level(r) < target]
    INF = float("inf")
    best = {start: 0.0}
    back = {}
    # per recipe: running prefix cost P (sum of each/chance) and best (best[a] - P[a], a)
    run = {id(r): [0.0, None] for r in usable}
    reached = start
    for b in range(start + 1, target + 1):
        s = b - 1  # the point gained by going s -> b
        if s not in best:
            break
        cand = (INF, None, None)
        for r in usable:
            st = run[id(r)]
            if s < learn_level(r) or s >= r["gray"]:
                st[1] = None  # the run is broken; it must restart later
                continue
            here = best[s] - st[0]
            if st[1] is None or here < st[1][0]:
                st[1] = (here, s)
            st[0] += r["each"] / skillup_chance(s, r["yellow"], r["gray"], overtime)
            total = st[1][0] + st[0] + (r.get("learn") or 0)
            if total < cand[0]:
                cand = (total, r, st[1][1])
        if cand[1] is None:
            break
        best[b] = cand[0]
        back[b] = (cand[1], cand[2])
        reached = b
    steps, b = [], reached
    while b > start:
        r, a = back[b]
        crafts = sum(1 / skillup_chance(s, r["yellow"], r["gray"], overtime)
                     for s in range(a, b))
        steps.append({"rec": r, "from": a, "to": b, "crafts": crafts,
                      "reagents_cost": crafts * r["each"], "learn": r.get("learn") or 0})
        b = a
    steps.reverse()
    merged = []
    for st in steps:  # the same recipe in back-to-back runs is one step
        if merged and merged[-1]["rec"] is st["rec"] and merged[-1]["to"] == st["from"]:
            m = merged[-1]
            m["to"], m["crafts"] = st["to"], m["crafts"] + st["crafts"]
            m["reagents_cost"] += st["reagents_cost"]
        else:
            merged.append(st)
    steps = merged
    return {"steps": steps, "total": best[reached], "crafts": sum(s["crafts"] for s in steps),
            "stuck_at": reached if reached < target else None}


def level_choices(recipes: list[dict], target: int, overtime: int = 0) -> dict[int, tuple]:
    """The cheapest way to `target` from every skill below it, in one pass: level_route's
    model run backwards. -> {skill a: (recipe, b)}: craft that recipe from a to b, then look up
    b. Skills that can't reach the target are missing. For the in-game addon, which follows the
    chain from the character's own skill."""
    INF = float("inf")
    # each recipe's fixed numbers, worked out once (this runs for 9 professions x 4 caps x 6
    # Overtime ranks every time prices change, on the app's window thread)
    usable = [(r, learn_level(r), r["yellow"], r["gray"], r["each"], r.get("learn") or 0)
              for r in recipes if r.get("each") is not None and learn_level(r) < target]
    g = {target: 0.0}
    cur_v = [INF] * len(usable)
    cur_b = [None] * len(usable)
    out = {}
    for a in range(target - 1, 0, -1):
        nxt = g.get(a + 1, INF)
        best_total, best_r, best_b = INF, None, None
        for k, (r, learn_at, yellow, gray, each, learn) in enumerate(usable):
            if a < learn_at or a >= gray:
                cur_v[k], cur_b[k] = INF, None
                continue
            v, b = cur_v[k], cur_b[k]
            if nxt < v:
                v, b = nxt, a + 1
            if b is None:
                continue
            v += each / skillup_chance(a, yellow, gray, overtime)
            cur_v[k], cur_b[k] = v, b
            total = v + learn
            if total < best_total:
                best_total, best_r, best_b = total, r, b
        if best_r is not None:
            g[a] = best_total
            out[a] = (best_r, best_b)
    return out


def route_from_choices(choices: dict, start: int, target: int) -> list[tuple]:
    """[(recipe, from, to)] following level_choices from `start`; stops where no choice is."""
    steps, a = [], start
    while a < target and a in choices:
        r, b = choices[a]
        if steps and steps[-1][0] is r and steps[-1][2] == a:
            steps[-1] = (r, steps[-1][1], b)
        else:
            steps.append((r, a, b))
        a = b
    return steps
