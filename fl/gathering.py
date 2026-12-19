"""Gathering: is it worth refining what you gather (ore into bars, hides and leather into cured
hides and better leather), or should you sell it raw?

Per craft: what the raw inputs would fetch on the AH (after the cut and the deposits expected
to be lost), against what the refined product fetches the same way, minus reagents you'd have
to buy (Coal, Salt, Flux: vendor or AH, whichever is cheaper). Pure functions, no network.
"""
from __future__ import annotations

from . import engine

GROUPS = {"Mining": "Mining", "Skinning": "Leatherworking"}
RAW_WORDS = ("Leather", "Hide", "Scraps", "Salt")
MINED = ("Coal", "Pitchblende")  # mined, but not named "... Ore" / "... Stone"
SHORT = {"Leatherworking": "LW", "Blacksmithing": "BS", "Engineering": "Eng"}


def is_mined(item_id, name_of, crafted=frozenset()) -> bool:
    """Raw from a mining node: ore, stone (Rough to Dense; not crafted stones like Rough
    Grinding Stone), Coal, Pitchblende."""
    n = name_of(item_id) or ""
    return item_id not in crafted and (n.endswith(" Ore") or n.endswith(" Stone") or n in MINED)


def is_refining(rec: dict, name_of, crafted=frozenset()) -> str | None:
    """'Mining' for smelting (ore or bars into a bar) and any craft made only from mined
    materials (sharpening stones, blasting powder from stone); 'Skinning' for curing hides
    and combining leather (Leatherworking recipes); None for anything else."""
    name = name_of(rec["item_id"]) or rec.get("name") or ""
    if rec["profession"] == "Mining" and name.endswith(" Bar"):
        return "Mining"
    if rec["reagents"] and all(is_mined(r[0], name_of, crafted) for r in rec["reagents"]):
        return "Mining"
    if rec["profession"] == "Mining":
        return None
    if rec["profession"] == "Leatherworking" and "Enchanted" not in name and \
            (name.startswith("Cured ") or name.endswith(" Leather")) and \
            len(rec["reagents"]) <= 2 and \
            all(any(w in (name_of(r[0]) or "") for w in RAW_WORDS) for r in rec["reagents"]):
        return "Skinning"
    return None


def net_sale(unit, qty, vendor_sell, sale_rate, faction="Horde", hours=24):
    """Copper you keep from selling qty units at unit each: after the AH cut and the listing
    deposits expected to be lost before it sells."""
    if not unit:
        return None
    return unit * qty * (1 - engine.AH_CUT.get(faction, 0.05)) - \
        lost_deposits(qty, vendor_sell, sale_rate, faction, hours)


def lost_deposits(qty, vendor_sell, sale_rate, faction="Horde", hours=24) -> float:
    """Listing deposits expected to be lost per sale of qty units (engine.deposit_loss, the
    same figure the Crafts tab subtracts from profit)."""
    return engine.deposit_loss(engine.deposit(vendor_sell, qty, faction, hours), sale_rate)


def compare(recipes, prices, vendor_prices, name_of, faction="Horde", price_field="recent",
            vendor_sell=None, sale_rates=None, listing_hours=24, skills=None):
    """One row per refining recipe.

    Each reagent is either yours to sell (no vendor sells it: ore, hides, bars, leather) and
    counts at what it would sell for, or bought (a vendor sells it: Coal, Salt, Flux) and
    counts at the cheaper of vendor and AH. gain = product's sale - raw's sale - bought.
    """
    vendor_sell = vendor_sell or {}
    sale_rates = sale_rates or {}
    skills = skills or {}

    def price(iid):
        p = prices.get(iid) or prices.get(str(iid))
        if not p:
            return None
        if price_field == "smart":
            return engine.sell_price(p)   # raw and refined goods are sold: strays skipped
        return p.get(price_field) or p.get("market")

    crafted = frozenset(r["item_id"] for r in recipes)
    rows = []
    for rec in recipes:
        group = is_refining(rec, name_of, crafted)
        if not group:
            continue
        raw_net, bought, parts, missing = 0.0, 0.0, [], []
        for rid, n, *rest in rec["reagents"]:
            name = name_of(rid) or (rest[0] if rest else str(rid))
            vend = vendor_prices.get(rid) or vendor_prices.get(str(rid))
            ah = price(rid)
            if vend:
                unit = min(vend, ah) if ah else vend
                bought += unit * n
                parts.append({"id": rid, "name": name, "n": n, "kind": "buy", "unit": unit,
                              "value": unit * n, "how": "AH" if ah and ah < vend else "vendor"})
                continue
            v = net_sale(ah, n, vendor_sell.get(rid), sale_rates.get(rid), faction,
                         listing_hours)
            if v is None:
                missing.append(name)
            else:
                raw_net += v
            parts.append({"id": rid, "name": name, "n": n, "kind": "raw", "unit": ah,
                          "value": v, "rate": sale_rates.get(rid),
                          "dep_loss": lost_deposits(n, vendor_sell.get(rid), sale_rates.get(rid),
                                                    faction, listing_hours)})
        qty = rec.get("qty") or 1
        out_unit = price(rec["item_id"])
        out_net = net_sale(out_unit, qty, vendor_sell.get(rec["item_id"]),
                           sale_rates.get(rec["item_id"]), faction, listing_hours)
        out_loss = lost_deposits(qty, vendor_sell.get(rec["item_id"]),
                                 sale_rates.get(rec["item_id"]), faction, listing_hours)
        if out_net is None:
            missing.append(name_of(rec["item_id"]) or rec.get("name"))
        gain = None if missing else out_net - raw_net - bought
        raw_units = sum(p["n"] for p in parts if p["kind"] == "raw") or 1
        prof = rec["profession"]
        have = skills.get(prof)
        rows.append({
            "recipe": rec, "group": group, "parts": parts, "missing": missing,
            "raw_net": raw_net, "bought": bought, "out_unit": out_unit, "out_net": out_net,
            "qty": qty, "gain": gain, "out_loss": out_loss,
            "out_rate": sale_rates.get(rec["item_id"]), "per_raw": None if gain is None else gain / raw_units,
            "margin": (gain / (raw_net + bought)) if gain is not None and raw_net + bought
            else None,
            "need": (prof, rec.get("required_skill") or 1),
            "can": not skills or (have or 0) >= (rec.get("required_skill") or 1),
        })
    rows.sort(key=lambda r: (r["group"], r["recipe"]["profession"] != "Mining",
                             r["recipe"]["profession"], r["need"][1]))
    return rows


def liquidity(row: dict, per_day) -> dict:
    """How fast one craft's worth sells, refined vs raw. per_day(item id) -> units sold a day
    or None. Raw side = the slowest raw input, in crafts' worth (units a day ÷ units per craft);
    refined side = product units a day ÷ units a craft makes. ratio > 1: refining makes the
    material easier to sell; < 1: harder."""
    raw = [p for p in row["parts"] if p["kind"] == "raw"]
    rates = [per_day(p["id"]) for p in raw]
    raw_crafts = None if not raw or any(x is None for x in rates) else \
        min(x / p["n"] for x, p in zip(rates, raw))
    out = per_day(row["recipe"]["item_id"])
    out_crafts = None if out is None else out / (row.get("qty") or 1)
    ratio = None
    if raw_crafts is not None and out_crafts is not None:
        ratio = out_crafts / raw_crafts if raw_crafts > 0 else (float("inf") if out_crafts
                                                                else None)
    return {"raw_crafts": raw_crafts, "out_crafts": out_crafts, "ratio": ratio}
