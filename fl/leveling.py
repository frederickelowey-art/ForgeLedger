"""The cheapest way to level a profession: which recipes to craft at which skill, how many, and
what it costs (reagents at today's prices plus trainer fees, plans and rank training).

Recipes and their orange/yellow/green/gray levels come from Zephras (leveling.json, enchants
included); trainer fees, plan items, bound plans and faction limits from the What's Training
addon when it's installed; prices from the app's AH data and vendor prices.
"""
from __future__ import annotations

import math

from . import engine


def wt_entry(row: dict, wt: dict, by_item: dict):
    """What's Training's entry for a Zephras row: by spell, else plan item, else crafted item."""
    if row.get("spell") and row["spell"] in wt["spells"]:
        return wt["spells"][row["spell"]]
    if row.get("plan") and row["plan"] in wt["by_teach"]:
        return wt["by_teach"][row["plan"]]
    return by_item.get(row.get("item")) if row.get("item") else None


def craft_recipes(level_rows: dict, main_recipes: list[dict]) -> dict[int, dict]:
    """Recipes by the item they make, for make-vs-buy: the recipe list plus leveling-only rows
    (e.g. Mote of Magic, Copper Rod) in the shape engine.Pricer expects."""
    out = {r["item_id"]: r for r in main_recipes}
    for prof, rows in level_rows.items():
        for r in rows:
            if r.get("item") and r["item"] not in out:
                out[r["item"]] = {"item_id": r["item"], "profession": prof, "name": r["name"],
                                  "reagents": r["reagents"], "qty": r.get("makes") or 1,
                                  "required_skill": engine.learn_level(r)}
    return out


def candidates(prof: str, rows: list[dict], wt: dict, pricer, items: dict, prices: dict,
               known_items: set, known_names: set, faction="Horde",
               trainer_only=False, cooldown_items=frozenset()) -> tuple[list[dict], list[dict]]:
    """(usable recipes for engine.level_route, recipes left out with the reason)."""
    other = "Alliance" if faction == "Horde" else "Horde"
    by_item = {e["creates"]: dict(e, spell=s) for s, e in wt["spells"].items()
               if e.get("creates")}
    out, skipped = [], []
    for row in rows:
        e = wt_entry(row, wt, by_item)
        learn_at = e["skill"] if e and e.get("skill") is not None else None
        if learn_at is None and row["src"] == "with-the-skill" and row.get("orange") is None:
            learn_at = None  # Zephras alone doesn't say; engine falls back to yellow
        rec = dict(row, profession=prof, key=f"{prof}:{row.get('spell') or row.get('plan')}",
                   learn_at=learn_at, orange=learn_at if row.get("orange") is None and (learn_at or 0) < row["yellow"]
                   and learn_at else row.get("orange"), spell=row.get("spell") or (e or {}).get("spell"))
        sources = set(e["sources"]) if e else set()
        # transmutes all have cooldowns (Iron to Gold: 1 hour, Zephras); plan rows don't show it
        if row.get("cooldown") or row.get("item") in cooldown_items or \
                row["name"].startswith("Transmute"):
            skipped.append((rec, "has a cooldown"))  # transmutes, Mooncloth: can't be spammed
            continue
        how, learn = None, None
        if (row.get("item") in known_items) or row["name"].lower() in known_names:
            how, learn = "Known", 0
        elif row["src"] == "with-the-skill" or (e and e.get("autoLearned")):
            how, learn = "With the skill", 0
        elif row["src"] == "trainer" or "trainer" in sources:
            if e and e.get("faction") == other and sources <= {"trainer", "quest"}:
                skipped.append((rec, f"{other} only"))
                continue
            fee = e.get("cost") if e else None
            how, learn = ("Trainer" if fee is not None else "Trainer · fee not listed"), fee or 0
        elif not trainer_only:
            plan = row.get("plan") or (e or {}).get("teach")
            options = []
            if plan:
                bound = bool(e and e.get("bound"))
                p = prices.get(str(plan)) or prices.get(plan)
                if p and not bound:
                    options.append((p.get("recent") or p.get("market"), "Plan on AH"))
                vendor_ok = ("vendor" in sources or row["src"] == "vendor") and \
                    not (e and e.get("vendor_faction") == other)
                buy = (items.get(str(plan)) or {}).get("buy_price")
                if vendor_ok and buy:
                    seller = row["source"].replace("Vendor", "", 1).strip() \
                        if row["src"] == "vendor" else ""
                    options.append((buy, f"Plan from vendor{' · ' + seller if seller else ''}"))
            if options:
                learn, how = min(options, key=lambda o: o[0])
            else:
                skipped.append((rec, "plan not on the AH or a vendor"))
                continue
        else:
            skipped.append((rec, "trainer recipes only"))
            continue
        cost = 0
        parts = []
        for rid, n, *rest in row["reagents"]:
            unit, src = pricer.cost(rid)
            if unit is None:
                cost = None
                parts.append((rid, rest[0] if rest else str(rid), n, None, src))
                break
            cost += unit * n
            parts.append((rid, rest[0] if rest else str(rid), n, unit, src))
        if cost is None:
            skipped.append((rec, "a reagent has no price"))
            continue
        rec.update(each=cost, learn=learn, how=how, parts=parts)
        out.append(rec)
    return out, skipped


def ranks_needed(ranks: list[dict], start: int, target: int) -> list[dict]:
    """Ranks to train on the way: each rank lifts the cap of the one before it (75, 150, 225),
    so it's needed when that cap is at or above your skill and below the target."""
    out, prev = [], 75
    for r in ranks:
        if start <= prev < target:
            out.append(dict(r, prev_cap=prev))
        prev = r["cap"]
    return out


BUFFER = 0.5  # spares: the average crafts plus half the usual swing (sd), as the addon's "auto" (Leveling.lua)


def spare(step: dict, overtime: int = 0) -> int:
    """Crafts to buy for beyond the average (rounded up) of a route step: a slight buffer for bad luck. A point at
    chance p takes 1/p crafts on average, with variance (1 - p) / p^2; orange steps need none."""
    rec, var = step["rec"], 0.0
    for s in range(step["from"], step["to"]):
        p = engine.skillup_chance(s, rec["yellow"], rec["gray"], overtime)
        var += (1 - p) / (p * p)
    return max(0, math.ceil(step["crafts"] + BUFFER * math.sqrt(var) - 1e-9) - math.ceil(step["crafts"] - 1e-9))


def plan(prof, rows, wt, pricer, items, prices, known_items, known_names, start, target,
         faction="Horde", trainer_only=False, cooldown_items=frozenset(), overtime=0) -> dict:
    """Route, rank training and shopping list for one profession."""
    recs, skipped = candidates(prof, rows, wt, pricer, items, prices, known_items, known_names,
                               faction, trainer_only, cooldown_items)
    route = engine.level_route(recs, start, target, overtime)
    ranks = ranks_needed(wt.get("ranks", {}).get(_line(prof), []), start, target)
    shopping: dict[int, dict] = {}
    for st in route["steps"]:
        n = math.ceil(st["crafts"] - 1e-9)
        st["n"] = n
        st["spare"] = spare(st, overtime)
        for rid, name, per, unit, src in st["rec"]["parts"]:
            s = shopping.setdefault(rid, {"id": rid, "name": name, "qty": 0, "unit": unit,
                                          "how": src})
            s["qty"] += per * (n + st["spare"])
    reagents = sum(s["qty"] * s["unit"] for s in shopping.values())
    learn = sum(st["learn"] for st in route["steps"])
    rank_fees = sum(r["cost"] or 0 for r in ranks)
    return {"route": route, "ranks": ranks, "shopping": sorted(
                shopping.values(), key=lambda s: -s["qty"] * s["unit"]),
            "reagents": reagents, "learn": learn, "rank_fees": rank_fees,
            "total": reagents + learn + rank_fees,
            "crafts": sum(st["n"] for st in route["steps"]), "skipped": skipped,
            "candidates": len(recs)}


def _line(prof):
    from .zephras import PROFESSIONS
    return PROFESSIONS[prof]
