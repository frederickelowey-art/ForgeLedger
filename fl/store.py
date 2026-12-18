"""Local data: settings, recipe database, price snapshots."""
from __future__ import annotations

import hashlib
import json
import re
import os
import time
from pathlib import Path

from . import engine, seemeta, umbral, zephras
from .blizzard import BlizzardClient

PROFESSIONS = {"Blacksmithing": 164, "Mining": 186}

# Reagents usually bought from a trade-supplies vendor. Their price comes from Blizzard's
# item data (purchase_price). Edit this list in Settings if Forever sells them differently.
DEFAULT_VENDOR_ITEMS = {
    2880: "Weak Flux",
    3466: "Strong Flux",
    3857: "Coal",
    18567: "Elemental Flux",
}


def data_dir() -> Path:
    base = os.environ.get("FORGELEDGER_HOME")
    if base:
        p = Path(base)
    elif os.name == "nt":
        p = Path(os.environ.get("APPDATA", Path.home())) / "ForgeLedger"
    else:
        p = Path.home() / ".forgeledger"
    p.mkdir(parents=True, exist_ok=True)
    return p


def _load(name, default):
    f = data_dir() / name
    try:
        return json.loads(f.read_text("utf-8"))
    except (OSError, ValueError):
        return default


def _save(name, obj):
    f = data_dir() / name
    tmp = f.with_suffix(".tmp")
    tmp.write_text(json.dumps(obj, indent=1), "utf-8")
    tmp.replace(f)


# ------------------------------------------------------------------ settings
DEFAULT_SETTINGS = {
    "client_id": "",
    "client_secret": "",
    "region": "us",
    "house_id": None,
    "house_name": "",
    "faction": "Horde",
    "skills": {"Blacksmithing": None, "Mining": 300},
    "use_known_recipes": False,
    "known": [],
    "price_field": "recent",
    "listing_hours": 24,
    "sales_share": 0.5,  # share of an item's daily sales you expect to win
    "sell_hours": 8,     # the trade window: how long you'll wait for a session's crafts to sell
    "auto_refresh_minutes": 0,
    "update_repo": "frederickelowey-art/ForgeLedger",
    "character": "",
    "use_umbral": True,
    "character_synced": None,
    "update_token": "",
    "vendor_items": {str(k): v for k, v in DEFAULT_VENDOR_ITEMS.items()},
}


def load_settings() -> dict:
    s = dict(DEFAULT_SETTINGS)
    s.update(_load("settings.json", {}))
    if not s.get("pricing_v2"):  # 1.7.0: "Recent" (1/3/7-day blend) replaces the old default
        if s.get("price_field") in (None, "market"):
            s["price_field"] = "recent"
        s["pricing_v2"] = True
    if not s.get("update_repo"):
        s["update_repo"] = DEFAULT_SETTINGS["update_repo"]
    return s


def save_settings(s: dict):
    _save("settings.json", s)


def client(settings) -> BlizzardClient:
    return BlizzardClient(settings["client_id"], settings["client_secret"], settings["region"])


# ------------------------------------------------------------------ recipes
def load_recipes() -> dict:
    return _load("recipes.json", {"updated": None, "recipes": [], "items": {}, "notes": []})


def update_recipes(settings, progress=print, bz=None, seemeta_opener=None) -> dict:
    """Build the recipe database: SeeMeta for skill levels and sources, Blizzard for the
    crafted quantity, official reagent lists and item names/vendor prices."""
    notes = []
    recipes = []
    for prof in PROFESSIONS:
        progress(f"Reading {prof} recipes and skill levels from SeeMeta…")
        got = seemeta.fetch(prof, opener=seemeta_opener)
        progress(f"{prof}: {len(got)} recipes from SeeMeta")
        if not got:
            raise RuntimeError(f"Couldn't read any {prof} recipes from SeeMeta. "
                               "The page layout may have changed.")
        recipes.extend(got)

    bz = bz or client(settings)
    by_item = {r["item_id"]: r for r in recipes}
    matched = 0
    for prof, pid in PROFESSIONS.items():
        progress(f"Reading {prof} recipes from Blizzard's API…")
        try:
            official = bz.profession_recipes(pid, progress)
        except Exception as e:  # keep SeeMeta data if Blizzard's recipe API is down
            notes.append(f"Blizzard {prof} recipes unavailable: {e}")
            continue
        for o in official:
            r = by_item.get(o["item_id"])
            if not r:
                continue
            matched += 1
            r["recipe_id"] = o["recipe_id"]
            r["recipe_name"] = o.get("name")
            r["qty"] = o["qty"] or 1
            names = {x[0]: (x[2] if len(x) > 2 else "") for x in r["reagents"]}
            off = sorted((rid, n) for rid, n in o["reagents"])
            mine = sorted((x[0], x[1]) for x in r["reagents"])
            if off and off != mine:
                notes.append(f"{r['name']}: reagents differ between SeeMeta and Blizzard; "
                             "using Blizzard's.")
                r["reagents"] = [[rid, n, names.get(rid, "")] for rid, n in o["reagents"]]
    for r in recipes:
        r.setdefault("qty", 1)
    progress(f"Matched {matched} recipes to Blizzard's data")

    # Item names, quality and vendor prices for everything involved.
    items = load_recipes().get("items", {})
    ids = {r["item_id"] for r in recipes} | {x[0] for r in recipes for x in r["reagents"]}
    ids |= {int(k) for k in settings.get("vendor_items", {})}
    todo = [i for i in ids if str(i) not in items]
    for n, iid in enumerate(todo, 1):
        if n % 25 == 0:
            progress(f"Item details {n}/{len(todo)}…")
        try:
            it = bz.item(iid)
        except Exception:
            continue
        if it:
            items[str(iid)] = it
    for r in recipes:
        it = items.get(str(r["item_id"]))
        if it and it.get("name"):
            r["name"] = it["name"]
        for x in r["reagents"]:
            ri = items.get(str(x[0]))
            if ri and ri.get("name"):
                if len(x) > 2:
                    x[2] = ri["name"]
                else:
                    x.append(ri["name"])

    old_casts = {r["item_id"]: (r.get("cast"), r.get("cast_checked"))
                 for r in load_recipes().get("recipes", [])}
    for r in recipes:  # keep craft times already read; update_cast_times fills the rest
        cast, checked = old_casts.get(r["item_id"], (None, None))
        if cast is not None or checked:
            r["cast"], r["cast_checked"] = cast, checked
    db = {"updated": time.time(), "recipes": recipes, "items": items, "notes": notes}
    _save("recipes.json", db)
    progress(f"Saved {len(recipes)} recipes")
    return db


CAST_RETRY = 7 * 86400  # look again for a craft time Zephras didn't have, after a week


def casts_missing(db: dict | None = None, now: float | None = None) -> list[dict]:
    """Recipes with no craft time yet that are due a look."""
    db = db or load_recipes()
    now = now or time.time()
    return [r for r in db.get("recipes", []) if r.get("cast") is None
            and now - (r.get("cast_checked") or 0) >= CAST_RETRY]


def update_cast_times(progress=print, client=None) -> int:
    """Read missing craft times from Zephras: the profession pages first (trainer recipes),
    then one item page per remaining recipe. Saves as it goes. Returns how many were found."""
    db = load_recipes()
    todo = casts_missing(db)
    if not todo:
        return 0
    zc = client or zephras.ZephrasClient()
    found = 0
    progress("Reading craft times from Zephras…")
    table = {}
    for prof in sorted({r["profession"] for r in todo} & set(zephras.PROFESSIONS)):
        table.update(zc.profession(prof))
    for r in todo:
        if r["item_id"] in table:
            r["cast"], r["cast_checked"] = table[r["item_id"]], time.time()
            found += 1
    _save("recipes.json", db)
    rest = [r for r in todo if r.get("cast") is None]
    for n, r in enumerate(rest, 1):
        try:
            r["cast"] = zc.item_cast(r["item_id"])
        except zephras.ZephrasError as e:
            progress(f"Craft times paused: {e}")
            break
        r["cast_checked"] = time.time()
        found += r["cast"] is not None
        if n % 20 == 0 or n == len(rest):
            _save("recipes.json", db)
            progress(f"Craft times {n}/{len(rest)}…")
    _save("recipes.json", db)
    progress(f"Craft times: {found} found, {len(casts_missing(db))} still missing")
    return found


SOURCE_RETRY = 3 * 24 * 3600  # Zephras's vendor/drop records grow as players upload


def cached_sources(plan_id, now: float | None = None):
    """Where a plan comes from, if looked up recently: parse_sources() output plus "checked",
    or {"missing": True, ...} if Zephras has no page. None if it's due a (re)look."""
    hit = _load("sources.json", {}).get(str(plan_id))
    if hit and (now or time.time()) - hit.get("checked", 0) < SOURCE_RETRY:
        return hit
    return None


def fetch_sources(plan_id, client=None) -> dict:
    """Look a plan up on Zephras and cache it in sources.json. Raises ZephrasError."""
    found = (client or zephras.ZephrasClient(pause=0)).item_sources(int(plan_id))
    hit = {**(found or {"lists": [], "notes": []}), "missing": found is None,
           "checked": time.time()}
    cache = _load("sources.json", {})
    cache[str(plan_id)] = hit
    _save("sources.json", cache)
    return hit


# ------------------------------------------------------------------ prices
def load_prices() -> dict:
    return _load("prices.json", {"updated": None, "house_id": None, "items": {}, "history": {}})


class Busy(Exception):
    pass


class _Lock:
    """Stops the app and the background collector from updating prices at the same time."""

    def __init__(self, name="update.lock", stale=600):
        self.path, self.stale = data_dir() / name, stale

    def __enter__(self):
        try:
            fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except FileExistsError:
            try:
                age = time.time() - self.path.stat().st_mtime
            except OSError:
                age = 0
            if age < self.stale:
                raise Busy("Another price update is running.") from None
            self.path.unlink(missing_ok=True)
            fd = os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        os.close(fd)
        return self

    def __exit__(self, *exc):
        self.path.unlink(missing_ok=True)


def update_prices(settings, progress=print, bz=None) -> dict:
    with _Lock():
        return _update_prices(settings, progress, bz)


def _update_prices(settings, progress=print, bz=None) -> dict:
    bz = bz or client(settings)
    if not settings.get("house_id"):
        raise RuntimeError("Pick your auction house in Settings first.")
    ruleset_id, houses = bz.houses()
    progress(f"Downloading auction house {settings['house_id']}…")
    raw = bz.house_listings(ruleset_id, int(settings["house_id"]))
    if not raw:
        raise RuntimeError("That auction house returned no listings.")
    flat = engine.normalize(raw)
    items = engine.aggregate(flat)
    now = time.time()

    old = load_prices()
    history = old.get("history", {}) if old.get("house_id") == settings["house_id"] else {}
    tracked = {r["item_id"] for r in load_recipes()["recipes"]}
    tracked |= {x[0] for r in load_recipes()["recipes"] for x in r["reagents"]}
    cutoff = now - 14 * 86400
    for iid in tracked:
        p = items.get(iid)
        if not p:
            continue
        h = [x for x in history.get(str(iid), []) if x[0] >= cutoff]
        h.append([int(now), p["min"], p["market"], p["qty"]])
        history[str(iid)] = h
    # ---- sales: compare with the previous different snapshot of this house
    tracked |= {r["plan_item_id"] for r in load_recipes()["recipes"] if r.get("plan_item_id")}
    snap = engine.snapshot(raw, tracked)
    digest = hashlib.sha1(json.dumps(snap, sort_keys=True).encode()).hexdigest()
    prev = _load("snapshot.json", {})
    same_house = prev.get("house_id") == settings["house_id"]
    sales = old.get("sales", {}) if same_house else {}
    observed = old.get("observed", []) if same_house else []
    new_sales = 0
    if same_house and prev.get("hash") == digest:
        pass  # Blizzard hasn't published a new snapshot yet; keep the older one as the baseline
    else:
        gap = (now - prev["t"]) / 3600 if same_house and prev.get("t") else 0
        if 0 < gap <= engine.MAX_GAP_HOURS:
            sold = engine.detect_sales(prev.get("data", []), snap, gap)
            for iid, events in sold.items():
                log = sales.setdefault(str(iid), [])
                for units, unit in events:
                    log.append([int(now), units, unit])
                    new_sales += units
            observed.append([int(now), round(gap, 3)])
        _save("snapshot.json", {"t": now, "house_id": settings["house_id"], "hash": digest,
                                "data": snap})
    keep = now - 30 * 86400
    sales = {k: [s for s in v if s[0] >= keep] for k, v in sales.items()}
    sales = {k: v for k, v in sales.items() if v}
    observed = [o for o in observed if o[0] >= keep]

    data = {"updated": now, "house_id": settings["house_id"], "ruleset_id": ruleset_id,
            "items": {str(k): v for k, v in items.items()}, "history": history,
            "sales": sales, "observed": observed}
    _save("prices.json", data)
    progress(f"Prices saved: {len(items)} items, {len(raw)} listings, "
             f"{new_sales} units sold since the last scan")
    if settings.get("use_umbral", True):
        try:
            update_umbral(settings, tracked, progress)
        except Exception as e:  # history is a bonus; never fail the price update over it
            progress(f"Umbral Market history skipped: {e}")
    return data


def load_umbral() -> dict:
    return _load("umbral.json", {"ts": None, "house": None, "tsm": {}, "week": {}})


UMBRAL_EVERY = 55 * 60  # their data changes hourly; their terms ask for about hourly at most
UMBRAL_RETRY = 10 * 60  # after a failed fetch


def tracked_items() -> set[int]:
    """Every item ForgeLedger prices: crafted items, reagents and plans."""
    recipes = load_recipes()["recipes"]
    tracked = {r["item_id"] for r in recipes}
    tracked |= {x[0] for r in recipes for x in r["reagents"]}
    tracked |= {r["plan_item_id"] for r in recipes if r.get("plan_item_id")}
    return tracked


def umbral_due(settings, now: float | None = None) -> bool:
    """True when Umbral data is switched on but missing, stale or for another house."""
    if not (settings.get("use_umbral", True) and settings.get("house_id")):
        return False
    now = now or time.time()
    data = load_umbral()
    if data.get("error_ts") and now - data["error_ts"] < UMBRAL_RETRY:
        return False
    return (data.get("house") != int(settings["house_id"]) or not data.get("ts")
            or now - data["ts"] >= UMBRAL_EVERY)


def refresh_umbral(settings, progress=print, client=None) -> dict:
    """Fetch Umbral Market data on its own, without waiting for a price update."""
    with _Lock():
        return update_umbral(settings, tracked_items(), progress, client)


def update_umbral(settings, tracked, progress=print, client=None, force=False) -> dict:
    """7-day price history and TSM sales data for the tracked items, from Umbral Market.
    Refreshed at most every 55 minutes (their data changes hourly). A failure is recorded
    in umbral.json (keeping the last good data) so the app can say why it has none."""
    old = load_umbral()
    house = int(settings["house_id"])
    if not force and old.get("house") == house and old.get("ts") and \
            time.time() - old["ts"] < UMBRAL_EVERY:
        return old
    try:
        return _fetch_umbral(settings, tracked, progress, client, house)
    except Exception as e:
        _save("umbral.json", {**old, "error": str(e), "error_ts": time.time(),
                              "error_house": house})
        raise


def _fetch_umbral(settings, tracked, progress, client, house) -> dict:
    um = client or umbral.UmbralClient(settings.get("region", "us"))
    progress("Reading 7-day history and sales data from Umbral Market…")
    meta = um.find_house(house)
    if not meta:
        raise RuntimeError(f"Umbral Market doesn't list auction house {house}")
    items = um.house_items(meta["set"], meta["faction"])
    days, hist = um.house_history(house)
    tsm, week = {}, {}
    for iid in tracked:
        it = items.get(iid)
        if it and it.get("sold_per_day") is not None:
            tsm[str(iid)] = {"sold_per_day": it.get("sold_per_day"),
                             "sale_rate": it.get("sale_rate"), "avg_sale": it.get("avg_sale")}
        if iid in hist:
            s = umbral.summarise_days(days, hist[iid], 7)
            if s:
                week[str(iid)] = s
    data = {"ts": time.time(), "house": house, "label": f"{meta['label']} {meta['faction']}",
            "tsm": tsm, "week": week}
    _save("umbral.json", data)
    progress(f"Umbral Market: sales data for {len(tsm)} items, 7-day history for {len(week)}")
    return data


def observed_hours(prices: dict, now: float, days: int = 7) -> float:
    cutoff = now - days * 86400
    return sum(g for t, g in prices.get("observed", []) if t >= cutoff)


def demand_for(prices: dict, item_id, now: float | None = None, days: int = 7) -> dict:
    now = now or time.time()
    return engine.demand(prices.get("sales", {}).get(str(item_id), []),
                         observed_hours(prices, now, days), now, days)


def sync_character(settings, progress=print, bz=None) -> dict:
    """Read skill levels and known recipes for the character in Settings from Blizzard.
    Updates settings (skills, known) and returns a summary."""
    character = (settings.get("character") or "").strip()
    if not character:
        raise RuntimeError("Enter your character as name-surname in Settings first.")
    bz = bz or client(settings)
    progress(f"Reading {character}'s professions from Blizzard…")
    profs = bz.character_professions(character)
    recipes = load_recipes().get("recipes", [])
    by_recipe_id = {r.get("recipe_id"): r["item_id"] for r in recipes if r.get("recipe_id")}
    by_name = {}
    for r in recipes:
        for n in (r.get("recipe_name"), r.get("name")):
            if n:
                by_name[n.lower()] = r["item_id"]
                by_name[re.sub(r"^(smelt|plans:)\s+", "", n.lower())] = r["item_id"]

    summary = {"skills": {}, "known": 0, "unmatched": [], "professions": sorted(profs)}
    known = set(settings.get("known", []))
    for prof in PROFESSIONS:
        p = profs.get(prof)
        if not p:
            continue
        if p["skill"] is not None:
            settings["skills"][prof] = int(p["skill"])
            summary["skills"][prof] = int(p["skill"])
        if not p["known"]:
            continue  # nothing listed: keep manual checkmarks rather than wiping them
        mine = {r["item_id"] for r in recipes if r["profession"] == prof}
        found = set()
        for rid, name in p["known"]:
            item = by_recipe_id.get(rid)
            if item is None and name:
                low = name.lower()
                item = by_name.get(low) or by_name.get(re.sub(r"^(smelt|plans:)\s+", "", low))
            if item is None:
                summary["unmatched"].append(name or str(rid))
            else:
                found.add(item)
        known = (known - mine) | found
        summary["known"] += len(found)
    settings["known"] = sorted(known)
    settings["character_synced"] = time.time()
    save_settings(settings)
    progress(f"Synced {summary['known']} known recipes")
    return summary


def match_house(bz, item_id: int, seen_price_copper: int, progress=print):
    """Which house lists item_id at the lowest price you see in game? Returns ranked houses."""
    ruleset_id, houses = bz.houses()
    out = []
    for h in houses:
        progress(f"Checking {h['name']}…")
        flat = [x for x in engine.normalize(bz.house_listings(ruleset_id, h["id"]))
                if x[0] == item_id]
        lowest = min((u for _, u, _ in flat), default=None)
        out.append({**h, "lowest": lowest,
                    "diff": abs(lowest - seen_price_copper) if lowest else None})
    out.sort(key=lambda h: (h["diff"] is None, h["diff"] or 0))
    return out
