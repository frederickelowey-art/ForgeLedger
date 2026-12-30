"""Local data: settings, recipe database, price snapshots."""
from __future__ import annotations

import hashlib
import json
import re
import os
import time
import urllib.error
from pathlib import Path

from . import engine, everlook, orespots, seemeta, tkgg, umbral, whatstraining, zephras
from .blizzard import BlizzardClient

PROFESSIONS = dict(zephras.PROFESSIONS)  # name -> skill line id (Blizzard, Zephras)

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
    # only settings.json is meant to be read by people; the padding doubled the big files (1.93.0)
    tmp.write_text(json.dumps(obj, indent=1) if name == "settings.json" else
                   json.dumps(obj, separators=(",", ":")), "utf-8")
    tmp.replace(f)


# ------------------------------------------------------------------ item index (Market tab)
ITEM_INDEX = "item_index.json"
ITEM_INDEX_DAYS = 7


def load_item_index() -> dict:
    """{"updated": t, "items": {id: [name, quality, class, subclass]}} from Blizzard's item search."""
    return _load(ITEM_INDEX, {"updated": 0, "items": {}})


ITEM_INDEX_V = 2   # 2: [name, quality, class, subclass, vendor sell price]


def item_index_due(settings: dict) -> bool:
    if not settings.get("client_id"):
        return False
    idx = load_item_index()
    if (idx.get("v") or 1) < ITEM_INDEX_V:      # an older index lacks fields added since (sell price, 1.45.0)
        return True
    return time.time() - (idx.get("updated") or 0) > ITEM_INDEX_DAYS * 86400


def update_item_index(settings: dict, progress=print) -> dict:
    from .blizzard import BlizzardClient
    bz = BlizzardClient(settings["client_id"], settings["client_secret"], settings.get("region", "us"))
    items = bz.item_index(progress)
    if not items:
        raise RuntimeError("Blizzard's item search returned nothing.")
    data = {"updated": time.time(), "v": ITEM_INDEX_V, "items": items}
    _save(ITEM_INDEX, data)
    return data


# ------------------------------------------------------------------ settings
DEFAULT_SETTINGS = {
    "client_id": "",
    "client_secret": "",
    "region": "us",
    "house_id": None,
    "house_name": "",
    "faction": "Horde",
    "skills": {p: None for p in zephras.PROFESSIONS},
    "use_known_recipes": False,
    "known": [],
    "price_field": "smart",
    "listing_hours": 24,
    "sales_share": 0.5,  # share of an item's daily sales you expect to win
    "sell_hours": 8,     # the trade window: how long you'll wait for a session's crafts to sell
    "auto_refresh_minutes": 0,
    "update_repo": "frederickelowey-art/ForgeLedger",
    "character": "",
    "use_umbral": True,
    "use_everlook": True,
    "use_hourly": True,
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
    if not s.get("pricing_v3"):  # 1.30.0 (owner's ask): the lowest listing replaces the blend as default
        if s.get("price_field") in (None, "recent", "market"):
            s["price_field"] = "min"
        s["pricing_v3"] = True
    if not s.get("pricing_v4"):  # 1.31.0 (owner's ask): smart (cheapest where it makes sense) is the default
        if s.get("price_field") == "min":
            s["price_field"] = "smart"
        s["pricing_v4"] = True
    s["skills"] = {**{p: None for p in PROFESSIONS}, **(s.get("skills") or {})}
    if "characters" not in s:  # 1.11: a saved list replaces the comma-separated field
        s["characters"] = [c.strip() for c in re.split(r"[,;]", s.get("character") or "")
                           if c.strip()]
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
    previous = load_recipes().get("recipes", [])
    for prof in PROFESSIONS:
        progress(f"Reading {prof} recipes and skill levels from SeeMeta…")
        try:
            got = seemeta.fetch(prof, opener=seemeta_opener)
        except Exception as e:  # one profession's page failing shouldn't lose the others
            got, why = [], f"{type(e).__name__}: {e}"
        else:
            why = "the page layout may have changed"
        progress(f"{prof}: {len(got)} recipes from SeeMeta")
        if not got:
            old = [r for r in previous if r["profession"] == prof]
            notes.append(f"Couldn't read {prof} recipes from SeeMeta ({why}); "
                         + (f"kept the {len(old)} from last time." if old else "none loaded."))
            got = old
        recipes.extend(got)
    if not recipes:
        raise RuntimeError("Couldn't read any recipes from SeeMeta. The page layout may have "
                           "changed.")

    bz = bz or client(settings)
    bz_cache = load_recipes().get("bz_recipes", {})  # Blizzard recipe details, by recipe id
    by_item = {r["item_id"]: r for r in recipes}
    matched = 0
    for prof, pid in PROFESSIONS.items():
        progress(f"Reading {prof} recipes from Blizzard's API…")
        try:
            official = bz.profession_recipes(pid, progress, cache=bz_cache)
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

    keep = ("cast", "cast_checked", "cooldown", "cd_checked")
    old_casts = {(r["profession"], r["item_id"]): {k: r.get(k) for k in keep}
                 for r in load_recipes().get("recipes", [])}
    for r in recipes:  # keep craft times already read; update_cast_times fills the rest
        old = old_casts.get((r["profession"], r["item_id"]))
        if old and (old["cast"] is not None or old["cast_checked"]):
            r.update(old)
    db = {"updated": time.time(), "recipes": recipes, "items": items, "notes": notes,
          "bz_recipes": bz_cache}
    _save("recipes.json", db)
    progress(f"Saved {len(recipes)} recipes")
    return db


CAST_RETRY = 7 * 86400  # look again for a craft time Zephras didn't have, after a week


def casts_missing(db: dict | None = None, now: float | None = None) -> list[dict]:
    """Recipes with no craft time yet that are due a look, and recipes whose cooldown hasn't
    been read (cooldowns were added in 1.10; "cd_checked" marks a recipe read since)."""
    db = db or load_recipes()
    now = now or time.time()
    return [r for r in db.get("recipes", []) if not r.get("cd_checked") or (
        r.get("cast") is None and now - (r.get("cast_checked") or 0) >= CAST_RETRY)]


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
    def put(r, got):
        r["cast"] = got["cast"] if got else r.get("cast")
        r["cooldown"] = got["cooldown"] if got else None
        r["cast_checked"] = r["cd_checked"] = time.time()

    for r in todo:
        if r["item_id"] in table:
            put(r, table[r["item_id"]])
            found += 1
    _save("recipes.json", db)
    rest = [r for r in todo if not r.get("cd_checked")
            or (r.get("cast") is None and r["item_id"] not in table)]
    for n, r in enumerate(rest, 1):
        try:
            got = zc.item_cast(r["item_id"])
        except zephras.ZephrasError as e:
            progress(f"Craft times paused: {e}")
            break
        put(r, got)
        found += got is not None
        if n % 20 == 0 or n == len(rest):
            _save("recipes.json", db)
            progress(f"Craft times {n}/{len(rest)}…")
    _save("recipes.json", db)
    progress(f"Craft times: {found} found, {len(casts_missing(db))} still missing")
    return found


VENDOR_RETRY = 14 * 24 * 3600  # re-check whether base reagents are sold by vendors


def base_reagents(db: dict) -> set[int]:
    """Reagents no recipe in the list makes: bought from the AH or a vendor, or gathered.
    Includes the reagents of leveling-only recipes (enchants), saved as "level_reagents"."""
    made = {r["item_id"] for r in db.get("recipes", [])} | set(db.get("level_made", []))
    used = {x[0] for r in db.get("recipes", []) for x in r["reagents"]}
    return (used | set(db.get("level_reagents", []))) - made


def vendor_due(db: dict | None = None, now: float | None = None) -> list[int]:
    """Base reagents whose vendor status (from Zephras) is unknown or stale."""
    db = db or load_recipes()
    now = now or time.time()
    items = db.get("items", {})
    return sorted(i for i in base_reagents(db)
                  if now - (items.get(str(i), {}).get("vendor_checked") or 0) >= VENDOR_RETRY)


def update_vendor_flags(progress=print, client=None) -> int:
    """Mark base reagents a vendor sells without limited stock (Zephras's player-recorded
    "Sold by" lists), e.g. vials, thread, dye, salt, spices, flux. Their cost is then the
    vendor price from Blizzard's item data. Saves as it goes; returns how many are sold."""
    db = load_recipes()
    todo = vendor_due(db)
    if not todo:
        return 0
    zc = client or zephras.ZephrasClient()
    items = db.setdefault("items", {})
    progress(f"Checking which of {len(todo)} reagents vendors sell (Zephras)…")
    for n, iid in enumerate(todo, 1):
        try:
            seller = zephras.vendor_seller(zc.item_sources(iid))
        except zephras.ZephrasError as e:
            progress(f"Vendor check paused: {e}")
            break
        it = items.setdefault(str(iid), {})
        it["vendor"], it["vendor_from"], it["vendor_checked"] = bool(seller), seller, time.time()
        if n % 20 == 0:
            _save("recipes.json", db)
            progress(f"Vendor check {n}/{len(todo)}…")
    _save("recipes.json", db)
    return sum(1 for i in base_reagents(db) if items.get(str(i), {}).get("vendor"))


def vendor_prices(settings: dict, items: dict) -> dict[int, int]:
    """{item id: vendor price in copper}: the Settings list plus reagents Zephras shows a vendor
    selling, priced from Blizzard's item data."""
    ids = {int(k) for k in settings.get("vendor_items", {})}
    ids |= {int(k) for k, it in items.items() if it.get("vendor")}
    return {i: items[str(i)]["buy_price"] for i in ids
            if items.get(str(i), {}).get("buy_price")}


LEVELING_RETRY = 7 * 24 * 3600  # Zephras's recipe pages change with game patches


def load_leveling() -> dict:
    """{"updated", "recipes": {profession: [zephras.parse_leveling rows]}}"""
    d = _load("leveling.json", {})
    for rows in d.get("recipes", {}).values():
        for r in rows:                      # rows saved before 1.95.0: a level taken from Classic is no Forever level
            if r.pop("orange_classic", False):
                r["orange"] = None
    return d


def leveling_due(now: float | None = None) -> bool:
    lv = load_leveling()
    have = set(lv.get("recipes", {}))
    return bool(set(PROFESSIONS) - have) or \
        (now or time.time()) - (lv.get("updated") or 0) >= LEVELING_RETRY


def load_ores() -> dict:
    """{"updated", "lists": {source: ...}} (fl/orespots.py); a list from before 1.95.0 held Classic's places: not used."""
    d = _load("ores.json", {})
    return d if d.get("lists") else {}


def ores_due(now: float | None = None) -> bool:
    """Daily; hourly until Everloot's records have been read once."""
    d = load_ores()
    every = 86400 if not d or ((d["lists"].get("Everloot") or {"full": True}).get("full")) else 3700
    return (now or time.time()) - (d.get("updated") or 0) >= every


def update_ores(progress=print, sources=None, now=None) -> dict:
    """The places players saw ore in Forever (the lists grow); one that can't be read stays as it was."""
    progress("Reading where ore comes up…")
    now = now or time.time()
    old = load_ores()
    lists, day = dict(old.get("lists") or {}), dict(old.get("day") or {})
    failed = []
    for name, fetch in (sources or {orespots.SOURCE: lambda _old: orespots.fetch(), "EG Link": orespots.eg_link,
                                    "Everloot": orespots.everloot}).items():
        if name != "Everloot" and name in lists and now - (day.get(name) or 0) < 86000:
            continue
        try:
            lists[name], day[name] = fetch(lists.get(name)), now
        except Exception as e:
            failed.append(f"{name}: {e}")
    if failed:
        log_error("Ore places", "\n".join(failed))
    if not lists:
        raise RuntimeError("; ".join(failed))
    ores = {"updated": now, "day": day, "lists": lists}
    _save("ores.json", ores)
    return ores


def update_leveling(settings, progress=print, client=None, bz=None) -> dict:
    """Read every profession's recipes with their skill-up levels from Zephras (one page each,
    enchants included), then Blizzard's item details for reagents and vendor-sold plans the
    recipe list doesn't have yet (names, quality, vendor price). Saves leveling.json."""
    zc = client or zephras.ZephrasClient()
    old = load_leveling()
    lv = {"updated": time.time(), "recipes": dict(old.get("recipes", {}))}
    for prof in PROFESSIONS:
        progress(f"Reading {prof} skill-up levels (Zephras)…")
        try:
            rows = zc.leveling(prof)
        except zephras.ZephrasError as e:
            progress(f"{prof}: {e}; keeping what was read before")
            continue
        if rows:
            lv["recipes"][prof] = rows
    _save("leveling.json", lv)

    db = load_recipes()
    items = db.setdefault("items", {})
    rows = [r for v in lv["recipes"].values() for r in v]
    reagents = {x[0] for r in rows for x in r["reagents"]}
    made = {r["item"] for r in rows if r["item"]}
    db["level_reagents"], db["level_made"] = sorted(reagents), sorted(made)
    wt = whatstraining.load(settings)
    plans = {r["plan"] for r in rows if r.get("plan")} | \
        {e["teach"] for e in wt["spells"].values() if e.get("teach")}
    want = [i for i in sorted(reagents | made | plans) if str(i) not in items]
    if want:
        bz = bz or client_or_none(settings)
    if want and bz:
        progress(f"Item details for {len(want)} leveling reagents and plans (Blizzard)…")
        for n, iid in enumerate(want, 1):
            if n % 50 == 0:
                progress(f"Item details {n}/{len(want)}…")
                _save("recipes.json", db)
            try:
                it = bz.item(iid)
            except Exception:
                continue
            if it:
                items[str(iid)] = it
    _save("recipes.json", db)
    return lv


def client_or_none(settings):
    try:
        return client(settings) if settings.get("client_id") else None
    except Exception:
        return None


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


def log_error(what: str, trace: str):
    """Append an error with its traceback to errors.log (the app runs without a console)."""
    try:
        path = data_dir() / "errors.log"
        if path.exists() and path.stat().st_size > 500_000:
            path.replace(data_dir() / "errors.old.log")
        with open(path, "a", encoding="utf-8") as f:
            f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} {what}\n{trace}\n")
    except OSError:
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


ADDON_FRESH = 30 * 60  # how long an in-game scan's prices beat Blizzard's hourly snapshot


# ------------------------------------------------------------------ the neutral (Blackwater) house
# Recorded on its own, never used for prices (owner's ask, 1.44.0: for spotting cross-market trades later).
# Blizzard's API has a Blackwater house per group, as for each faction (#116 for group 1, ...): the one in the
# same group as your house, unless settings["neutral_house_id"] says otherwise. In-game reads at a neutral house
# come in too (fl/addon.py). Same shape as prices.json, plus daily lows of every item for 60 days.
NEUTRAL = "prices_neutral.json"
NEUTRAL_EVERY = 45 * 60          # Blizzard publishes hourly
NEUTRAL_DAYS = 60
SALES_DAYS = 14                  # sales kept per house; the rates use the last 7 days
NEUTRAL_SNAPSHOT = "snapshot_neutral.json"


def load_neutral() -> dict:
    return _load(NEUTRAL, {"updated": None, "house_id": None, "items": {}, "history": {}, "daily": {}})


def save_neutral(data: dict) -> None:
    _save(NEUTRAL, data)


def neutral_house(settings, houses: list[dict]) -> dict | None:
    want = settings.get("neutral_house_id")
    if want:
        return next((h for h in houses if h["id"] == int(want)), None)
    mine = next((h for h in houses if h["id"] == int(settings.get("house_id") or 0)), None)
    if not mine:
        return None
    return next((h for h in houses if h["faction"] == "Blackwater" and h.get("group") == mine.get("group")), None)


def fold_neutral(data: dict, items: dict, t: float, source: str, tracked) -> None:
    """Add one reading of the neutral house (aggregated items) to data, in place."""
    t = int(t)
    if t > (data.get("updated") or 0):
        data["items"] = {str(k): v for k, v in items.items()}
        data["updated"], data["source"] = t, source
    history = data.setdefault("history", {})
    cutoff = t - 14 * 86400
    for iid in tracked:
        p = items.get(iid)
        if p:
            h = [x for x in history.get(str(iid), []) if x[0] != t]
            h.append([t, p["min"], p["market"], p["qty"]])
            history[str(iid)] = engine.thin_history(sorted(h, key=lambda x: x[0]), cutoff)
    daily = data.setdefault("daily", {})
    day = t // 86400 * 86400
    oldest = day - (NEUTRAL_DAYS - 1) * 86400
    for iid, p in items.items():
        rows = [x for x in daily.get(str(iid), []) if x[0] >= oldest]
        cur = next((x for x in rows if x[0] == day), None)
        if cur:
            cur[1] = min(cur[1], p["min"])
            cur[2], cur[3] = p["market"], p["qty"]
        else:
            rows.append([day, p["min"], p["market"], p["qty"]])
        daily[str(iid)] = sorted(rows, key=lambda x: x[0])
    for k in [k for k, v in daily.items() if not v or v[-1][0] < oldest]:
        del daily[k]


def update_neutral(settings, bz, ruleset_id, houses, progress=print, force=False) -> dict | None:
    house = neutral_house(settings, houses)
    if not house:
        return None
    data = load_neutral()
    if (not force and data.get("house_id") == house["id"] and data.get("fetched")
            and time.time() - data["fetched"] < NEUTRAL_EVERY):
        return data
    raw = bz.house_listings(ruleset_id, house["id"])
    if not raw:
        return None
    items = engine.aggregate(engine.normalize(raw))
    if data.get("house_id") not in (None, house["id"]):     # another house chosen: start its record afresh
        data = {"updated": None, "items": {}, "history": {}, "daily": {}}
    # sales, as for your house (1.45.0, for the Arbitrage tab): listings that vanished between two different
    # snapshots and couldn't have expired; every item, since any could be traded across
    snap = engine.snapshot(raw, set(items))
    digest = hashlib.sha1(json.dumps(snap, sort_keys=True).encode()).hexdigest()
    prev = _load(NEUTRAL_SNAPSHOT, {})
    same = prev.get("house_id") == house["id"]
    sales = data.get("sales", {}) if same else {}
    observed = data.get("observed", []) if same else []
    now = time.time()
    if not (same and prev.get("hash") == digest):
        gap = (now - prev["t"]) / 3600 if same and prev.get("t") else 0
        if 0 < gap <= engine.MAX_GAP_HOURS:
            for iid, events in engine.detect_sales(prev.get("data", []), snap, gap).items():
                log = sales.setdefault(str(iid), [])
                for units, unit in events:
                    log.append([int(now), units, unit])
            observed.append([int(now), round(gap, 3)])
        _save(NEUTRAL_SNAPSHOT, {"t": now, "house_id": house["id"], "hash": digest, "data": snap})
    keep = now - SALES_DAYS * 86400
    data["sales"] = {k: v for k, v in ((k, engine.merge_sales(v, keep)) for k, v in sales.items()) if v}
    data["observed"] = [o for o in observed if o[0] >= keep]
    data["house_id"], data["house_name"] = house["id"], f"{house['name']} (#{house['id']}, group {house.get('group')})"
    data["fetched"] = int(time.time())
    fold_neutral(data, items, time.time(), "api", tracked_items())
    save_neutral(data)
    progress(f"Neutral house {house['id']}: {len(items)} items recorded (kept apart)")
    return data


def update_prices(settings, progress=print, bz=None, past=True) -> dict:
    """past: also fill in older sales hours and missed prices, a minute or so (the app leaves that to the collector when
    it's on)."""
    with _Lock():
        data = _update_prices(settings, progress, bz)
    if past and _load(WATCH, {}):                        # after the lock: nobody waits for it
        try:
            neutral = load_neutral()
            houses = [(settings["house_id"], data, tracked_items(), settings.get("faction") or "Horde")]
            if neutral.get("house_id"):
                houses.append((neutral["house_id"], neutral, None, "Neutral"))
            for house, own, followed, faction in houses:
                if settings.get("use_everlook", True):
                    update_hour_prices(settings, house, faction, progress)
                if settings.get("use_hourly", True):
                    update_past(settings, house, own, followed, progress)
        except Exception as e:
            progress(f"Missed hours skipped: {e}")
    return data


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
        history[str(iid)] = engine.thin_history(
            history.get(str(iid), []) + [[int(now), p["min"], p["market"], p["qty"]]], cutoff)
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
    keep = now - SALES_DAYS * 86400
    sales = {k: engine.merge_sales(v, keep) for k, v in sales.items()}
    sales = {k: v for k, v in sales.items() if v}
    observed = [o for o in observed if o[0] >= keep]

    data = {"updated": now, "house_id": settings["house_id"], "ruleset_id": ruleset_id,
            "items": {str(k): v for k, v in items.items()}, "history": history,
            "sales": sales, "observed": observed}
    # an in-game scan from the addon is live; Blizzard's snapshot can be up to an hour old, so
    # current prices stay the scan's for ADDON_FRESH (history and sales still take the snapshot)
    if (old.get("source") == "addon" and old.get("house_id") == settings["house_id"]
            and now - (old.get("updated") or 0) < ADDON_FRESH):
        data.update(items=old["items"], updated=old["updated"], source="addon")
    _save("prices.json", data)
    progress(f"Prices saved: {len(items)} items, {len(raw)} listings, "
             f"{new_sales} units sold since the last scan")
    neutral = None
    try:
        neutral = update_neutral(settings, bz, ruleset_id, houses, progress)
    except Exception as e:  # a record for later; never fail the price update over it
        progress(f"Neutral house skipped: {e}")
    if settings.get("use_umbral", True):
        try:
            update_umbral(settings, tracked, progress)
        except Exception as e:  # history is a bonus; never fail the price update over it
            progress(f"Umbral Market history skipped: {e}")
    if settings.get("use_everlook", True):
        try:
            update_sold(settings, progress)
        except Exception as e:
            progress(f"EverlookDB sales skipped: {e}")
    if settings.get("use_hourly", True):
        try:
            update_hourly(settings, settings["house_id"], data, tracked, progress)
            if neutral and neutral.get("house_id"):
                update_hourly(settings, neutral["house_id"], neutral, None, progress)
        except Exception as e:
            progress(f"Missed hours skipped: {e}")
    return data


SOLD_EVERY = 20 * 3600          # once a day; each download replaces the last
SOLD_RETRY = 2 * 3600


def load_sold(house) -> dict:
    """{"ts", "hours", "sold": {item id: a day}} of your house (everlook.fetch), {} without one. For dropped gear's
    tooltips only: a weekly average, so it takes no part in the sales rates (owner, 1.94.0)."""
    return (_load("sold.json", {}).get("houses") or {}).get(str(house)) or {}


def update_sold(settings, progress=print, fetch=everlook.fetch) -> None:
    """What sells a day at your house, every item (fl/everlook.py). After a failure the last list stays, and it's tried
    again after SOLD_RETRY."""
    house, now = str(int(settings["house_id"])), time.time()
    old = load_sold(house)
    if now - (old.get("ts") or 0) < SOLD_EVERY or now - (old.get("tried") or 0) < SOLD_RETRY:
        return
    try:
        new = {"ts": now, **fetch(settings.get("region", "us"), int(house), settings.get("faction", "Horde"))}
        progress(f"EverlookDB: sales a day for {len(new['sold'])} items")
    except Exception as e:
        new = {**old, "tried": now}
        progress(f"EverlookDB sales skipped: {e}")
    _save("sold.json", {"houses": {house: new}})


# ---- the hours our scans missed (fl/tkgg.py), kept in our own format: sales rows [time, units, unit price] and observed
# hours, per house in hourly.json for HOURLY_DAYS. "slots": {hour: [snapshot time, kind]}, kind 1 = we missed it (it fills
# every item), 0 = we scanned it (it fills only items we don't follow), -1 = tk.gg has nothing either. "gone": {item:
# [times]} for items that had sold lately but were sold out at the download: those hours are unknown for them.
HOURLY = "hourly.json"
HOURLY_DAYS = 8
HOURLY_EVERY = 20 * 3600        # a day's download, with some overlap
HOURLY_LEAST = 3 * 3600         # sooner when hours were missed since (the PC was off); they ask for an hour at least


def load_hourly(house) -> dict:
    return _load(HOURLY, {}).get(str(house)) or {}


def _scanned(observed: list, t: int) -> bool:
    """Did our own scans cover the hour up to the snapshot of time t? Our times are when we read a snapshot, minutes
    after it was made, so they're set back to it first."""
    got = 0
    for end, gap in observed:
        end -= (end - t) % 3600
        got += max(0, min(end, t) - max(end - gap * 3600, t - 3600))
    return got >= 1800


def hourly_due(data: dict, observed: list, now: float) -> bool:
    last = max(data.get("ts") or 0, data.get("tried") or 0)
    if now - last < HOURLY_LEAST:
        return False
    if now - (data.get("ts") or 0) >= HOURLY_EVERY:
        return True
    first = data["ts"] - 24 * 3600                       # the latest snapshot time, stepped back to now - 24 h
    t = max((s[0] for s in data["slots"].values()), default=first)
    t += (now - 1800 - t) // 3600 * 3600                 # the newest snapshot they can have by now
    return any(str(int(x // 3600)) not in data["slots"] and not _scanned(observed, x)
               for x in (t - 3600 * k for k in range(24)))


def update_hourly(settings, house, own: dict, followed=None, progress=print, fetch=tkgg.fetch, now=None) -> None:
    """Fill the hours our scans of a house missed. own: its record (prices.json / prices_neutral.json). followed: the items
    our scans follow there, None for all."""
    now = now or time.time()
    data, observed = load_hourly(house), own.get("observed") or []
    if not hourly_due(data, observed, now):
        return
    keep = now - HOURLY_DAYS * 86400
    slots = {h: s for h, s in (data.get("slots") or {}).items() if s[0] >= keep}
    sales = {i: r for i, r in ((i, [x for x in r if x[0] >= keep]) for i, r in (data.get("sales") or {}).items()) if r}
    gone = {i: r for i, r in ((i, [x for x in r if x >= keep]) for i, r in (data.get("gone") or {}).items()) if r}
    new = {"ts": data.get("ts"), "tried": now}
    try:
        got = fetch(settings.get("region", "us"), int(house))
        fresh = []
        for k, t in enumerate(got["times"]):
            h = str(int(t // 3600))
            if h in slots and slots[h][1] != -1:
                continue
            kind = -1 if not got["known"][k] else 0 if _scanned(observed, t) else 1
            slots[h] = [t, kind]
            if kind == 1 or (kind == 0 and followed is not None):
                fresh.append((k, t, kind))
        absent = {i for i in {*(own.get("sales") or {}), *sales} if int(i) not in got["ids"]}
        for k, t, kind in fresh:
            for iid, (unit, units) in got["sold"].items():
                if units[k] and (kind == 1 or iid not in followed):
                    sales.setdefault(str(iid), []).append([t, units[k], unit])
            for i in absent:
                if kind == 1 or int(i) not in followed:
                    gone.setdefault(i, []).append(t)
        new["ts"] = now
        progress(f"auctionhouse.tk.gg: {sum(k == 1 for *_, k in fresh)} missed hours filled (house {house})")
    except Exception as e:
        progress(f"Missed hours of house {house} skipped: {e}")
    _save(HOURLY, {**_load(HOURLY, {}), str(house): {**new, "slots": slots, "sales": sales, "gone": gone}})


# Days before the first download (1.96.0, owner's ask): item by item, for what you craft, hold or see in Arbitrage (WATCH,
# written by the app). past.json: {house: {"snaps": {hour: snapshot time}, "items": {id: {"ts", "hours": [times it covers],
# "sales": rows}}}}. It covers only hours that neither our scans nor hourly.json have, so nothing counts twice.
WATCH = "watch.json"
PAST = "past.json"
PAST_ITEMS = 20                 # item histories with each price update
PAST_PAUSE = 1.0
PAST_AGAIN = 2 * 86400
PAST_KEEP = 800                 # items kept in the file
PAST_LEAST = 6                  # missing hours worth a request


def save_watch(watch: dict) -> None:
    """{house id: [item ids]}, the ones that matter most first."""
    watch = {str(h): list(ids) for h, ids in watch.items()}
    if watch != _load(WATCH, {}):
        _save(WATCH, watch)


def load_watch(house) -> list[int]:
    return _load(WATCH, {}).get(str(house)) or []


def load_past(house) -> dict:
    return _load(PAST, {}).get(str(house)) or {}


def update_past(settings, house, own: dict, followed=None, progress=print, fetch=tkgg.history, now=None,
                limit=PAST_ITEMS, pause=PAST_PAUSE) -> None:
    now = now or time.time()
    ids, hourly, data = load_watch(house), load_hourly(house), load_past(house)
    slots = hourly.get("slots") or {}
    if not ids or not slots:
        return
    keep, watched = now - HOURLY_DAYS * 86400, set(ids)
    held = sorted(data.get("items") or {}, key=lambda i: (int(i) in watched, data["items"][i]["ts"]))[-PAST_KEEP:]
    items = {i: {"ts": r["ts"], "hours": [t for t in r["hours"] if t >= keep], "sales": [x for x in r["sales"] if x[0] >= keep]}
             for i, r in ((i, data["items"][i]) for i in held)}
    snaps = {h: t for h, t in (data.get("snaps") or {}).items() if t >= keep}
    last = max(s[0] for s in slots.values())
    grid = [last - 3600 * k for k in range(1, 7 * 24 + 24) if now - 7 * 86400 <= last - 3600 * k < now - 86400]
    ours = {t for t in grid if _scanned(own.get("observed") or [], t)}

    def holes(iid):
        """The hours of the last week nothing covers for this item."""
        mine = followed is None or iid in followed
        have = {int(t // 3600) for t in (items.get(str(iid)) or {}).get("hours", ())}
        gone = {int(t // 3600) for t in (hourly.get("gone") or {}).get(str(iid), ())}
        out = []
        for t in grid:
            h = int(t // 3600)
            if h in have or (mine and t in ours):
                continue
            if (slots.get(str(h)) or [0, -1])[1] >= 0 and h not in gone:
                continue
            out.append(h)
        return out
    todo = [i for i in ids if now - (items.get(str(i)) or {"ts": 0})["ts"] >= PAST_AGAIN]
    todo.sort(key=lambda i: str(i) in items)             # never read first, else in the app's order
    todo = [i for i in todo if len(holes(i)) >= PAST_LEAST]
    sells = hourly.get("sales") or {}
    if todo and sells and sum(str(int(t // 3600)) in snaps for t in grid) < 0.9 * len(grid):
        # which hours they have a snapshot of, from the item that sold in most hours: it's always listed
        try:
            best = int(max(sells, key=lambda i: len(sells[i])))
            snaps.update({str(int(t // 3600)): t for t in fetch(settings.get("region", "us"), int(house), best)["times"]})
        except Exception as e:
            progress(f"Older sales hours stopped: {e}")
            return
        if pause:
            time.sleep(pause)
    done = 0
    for iid in todo:
        if done >= limit:
            break
        want = set(holes(iid))
        if done and pause:
            time.sleep(pause)
        done += 1
        try:
            got = fetch(settings.get("region", "us"), int(house), iid)
        except urllib.error.HTTPError as e:
            if e.code != 404:                            # 404: they don't know the item
                progress(f"Older sales hours stopped: {e}")
                break
            got = {"times": [], "sold": [], "trades": [], "since": None}
        except Exception as e:
            progress(f"Older sales hours stopped: {e}")
            break
        snaps.update({str(int(t // 3600)): t for t in got["times"]})
        listed = {int(t // 3600): t for t in got["times"]}
        rec = items.setdefault(str(iid), {"ts": now, "hours": [], "sales": []})
        rec["ts"] = now
        for h in want:
            if h in listed:
                t, rows = listed[h], got["sold"]
            elif str(h) in snaps and got["times"] and (got["since"] is None or snaps[str(h)] >= got["since"]):
                t, rows = snaps[str(h)], got["trades"]   # not listed at that snapshot: nothing sold, or the last ones did
            else:
                continue
            rec["hours"].append(t)
            rec["sales"] += [x for x in rows if x[0] == t]
        rec["hours"].sort()
        rec["sales"].sort()
    if done:
        progress(f"auctionhouse.tk.gg: older hours of {done} items read (house {house})")
        _save(PAST, {**_load(PAST, {}), str(house): {"snaps": snaps, "items": items}})


# The prices of hours our scans missed (1.96.0, owner's ask), from EverlookDB's hourly history (everlook.history), for the
# same items: hourprices.json {house: {"ts", "tried", "items": {id: [[t, lowest, market, units]]}}}, 7 days, replaced daily.
HOURPRICES = "hourprices.json"


def update_hour_prices(settings, house, faction: str, progress=print, fetch=everlook.history, now=None) -> None:
    now = now or time.time()
    every = _load(HOURPRICES, {})
    data, ids = every.get(str(house)) or {}, load_watch(house)
    if not ids or now - (data.get("ts") or 0) < SOLD_EVERY or now - (data.get("tried") or 0) < SOLD_RETRY:
        return
    new = {**data, "tried": now}
    try:
        got = fetch(settings.get("region", "us"), int(house), faction, ids)
        new = {"ts": now, "tried": now, "items": {str(i): [r for r in rows if r[0] >= now - 7 * 86400] for i, rows in got.items()}}
        progress(f"EverlookDB: hourly prices of {len(got)} items (house {house})")
    except Exception as e:
        progress(f"EverlookDB's hourly prices skipped: {e}")
    _save(HOURPRICES, {**every, str(house): new})


def with_hour_prices(settings, history: dict, house) -> dict:
    """A house's price history with the hours we have no reading for filled in; ours always stays."""
    d = (_load(HOURPRICES, {}).get(str(house)) or {}) if house and settings.get("use_everlook", True) else {}
    cut, out = time.time() - 7 * 86400, dict(history)
    for i, rows in (d.get("items") or {}).items():
        own = history.get(i) or []
        k, more = 0, []
        for r in rows:
            if r[0] < cut:
                continue
            while k < len(own) and own[k][0] < r[0]:
                k += 1
            if k == len(own) or own[k][0] >= r[0] + 3600:      # nobody read that hour's snapshot here
                more.append(r)
        if more:
            out[i] = sorted(own + more, key=lambda x: x[0])
    return out


def with_hourly(settings, prices: dict, house) -> dict:
    """A house's sales and observed hours with the missed hours filled in, for demand_for / observed_hours / sale_scans."""
    d = load_hourly(house) if house and settings.get("use_hourly", True) else {}
    if not d.get("slots"):
        return prices
    sales, past = dict(prices.get("sales") or {}), load_past(house).get("items") or {}
    for rows_of in (d["sales"], {i: r["sales"] for i, r in past.items()}):
        for i, rows in rows_of.items():
            if rows:
                sales[i] = sales.get(i, []) + rows
    return {"sales": sales, "gone": d["gone"], "past": {i: r["hours"] for i, r in past.items() if r["hours"]},
            "observed": (prices.get("observed") or []) + [[t, 1.0] for t, kind in d["slots"].values() if kind == 1],
            "around": [[t, 1.0] for t, kind in d["slots"].values() if kind >= 0]}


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


def demand_for(prices: dict, item_id, now: float | None = None, days: int = 7, scanned: bool = True) -> dict:
    """prices: a house's record, or with_hourly's. scanned False: our scans don't follow this item, only tk.gg does."""
    now = now or time.time()
    hours = observed_hours(prices if scanned else {"observed": prices.get("around") or []}, now, days)
    cut = now - days * 86400
    hours -= sum(1 for t in (prices.get("gone") or {}).get(str(item_id), ()) if t >= cut)
    hours += sum(1 for t in (prices.get("past") or {}).get(str(item_id), ()) if t >= cut)
    return engine.demand(prices.get("sales", {}).get(str(item_id), []), hours, now, days)


def sale_scans(prices: dict, item_id, now: float, days: int = 7) -> int:
    """In how many different scans sales of an item were seen over the last `days` days."""
    return len({s[0] for s in prices.get("sales", {}).get(str(item_id), []) if s[0] >= now - days * 86400})


def characters(settings) -> list[str]:
    """The saved characters (main and alts); older settings kept them comma-separated."""
    saved = [c.strip() for c in settings.get("characters") or [] if c and c.strip()]
    if saved:
        return saved
    return [c.strip() for c in re.split(r"[,;]", settings.get("character") or "") if c.strip()]


def sync_character(settings, progress=print, bz=None) -> dict:
    """Read skill levels and known recipes for every character in Settings from Blizzard and
    combine them: each profession's highest skill, and every recipe any of them knows.
    Updates settings (skills, known) and returns a summary."""
    chars = characters(settings)
    if not chars:
        raise RuntimeError("Enter your character as name-surname in Settings first.")
    bz = bz or client(settings)
    profs = {}
    for character in chars:
        progress(f"Reading {character}'s professions from Blizzard…")
        for prof, p in bz.character_professions(character).items():
            have = profs.get(prof)
            if have is None:
                profs[prof] = {"skill": p["skill"], "known": list(p["known"] or [])}
                continue
            if p["skill"] is not None and (have["skill"] is None or p["skill"] > have["skill"]):
                have["skill"] = p["skill"]
            have["known"] += list(p["known"] or [])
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
    names = dict(settings.get("known_names") or {})
    for prof in PROFESSIONS:
        p = profs.get(prof)
        if not p:
            continue
        if p["known"]:  # by name too, for leveling (enchants make no item)
            names[prof] = sorted({n.lower() for _, n in p["known"] if n})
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
    settings["known_names"] = names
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
