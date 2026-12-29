"""The ForgeLedger in-game addon: installing it, and collecting the auction house scans it saves.

The addon (addon/ForgeLedger in this repo) reads every auction on the house with the game's
whole-house read and keeps, per item, the price ladder "unit:units:auctions,...". The game writes
that to WTF/Account/<account>/SavedVariables/ForgeLedger.lua only on /reload, logout or quit; an
addon has no other way to write a file. The app watches that file. When the game has written it:

  1. read the scans (a file that doesn't parse, or is still being written, is left alone),
  2. fold scans of the user's auction house into prices.json (current prices and price history),
  3. delete the file and its .bak copy, so the scans only live on in the app's folder,
  4. write the newest scan time it took into the addon's Collected.lua, so the addon drops those
     scans from memory at its next load (it would otherwise write them again at logout).

Nothing here is downloaded; the addon is copied from the app's own folder.
"""
from __future__ import annotations

import json
import os
import re
import shutil
import statistics
import time
from pathlib import Path

from . import engine, grind, ledger, store, veins, whatstraining
from .updater import APP_DIR

NAME = "ForgeLedger"
SOURCE = APP_DIR / "addon" / NAME
COLLECTED = "Collected.lua"
SAVED = f"{NAME}.lua"
SETTLE = 3  # seconds a saved file must stay unchanged before it's read (the game may still be writing)


# ------------------------------------------------------------------ reading Lua saved variables
class LuaError(ValueError):
    pass


_TOKEN = re.compile(r"""
    \s+ | --\[\[.*?\]\] | --[^\n]* |
    (?P<str>"(?:\\.|[^"\\])*") |
    (?P<num>-?(?:0[xX][0-9a-fA-F]+|\d+\.?\d*(?:[eE][-+]?\d+)?|\.\d+(?:[eE][-+]?\d+)?)) |
    (?P<name>[A-Za-z_][A-Za-z0-9_]*) |
    (?P<sym>[{}\[\]=,;])
""", re.S | re.X)

_ESC = {"n": "\n", "t": "\t", "r": "\r", "\\": "\\", '"': '"', "'": "'", "\n": "\n",
        "a": "\a", "b": "\b", "f": "\f", "v": "\v"}


def _unquote(s: str) -> str:
    out, i = [], 1
    while i < len(s) - 1:
        c = s[i]
        if c != "\\":
            out.append(c)
            i += 1
            continue
        nxt = s[i + 1]
        if nxt.isdigit():
            m = re.match(r"\d{1,3}", s[i + 1:])
            out.append(chr(int(m.group())))
            i += 1 + len(m.group())
        else:
            out.append(_ESC.get(nxt, nxt))
            i += 2
    return "".join(out)


def _tokens(text: str):
    pos = 0
    for m in _TOKEN.finditer(text):
        if m.start() != pos:
            raise LuaError(f"unexpected text at {pos}")
        pos = m.end()
        kind = m.lastgroup
        if kind:
            yield kind, m.group(kind)
    if pos != len(text):
        raise LuaError(f"unexpected text at {pos}")


def parse_saved(text: str) -> dict:
    """The globals in a WoW SavedVariables file: NAME = value lines, where a value is a string,
    number, true/false/nil or a table. Tables with only keys 1..n come back as lists."""
    toks = list(_tokens(text))
    i = 0

    def value():
        nonlocal i
        kind, v = toks[i]
        i += 1
        if kind == "str":
            return _unquote(v)
        if kind == "num":
            return int(v, 16) if v.lower().startswith(("0x", "-0x")) else (
                float(v) if any(c in v for c in ".eE") else int(v))
        if kind == "name" and v in ("true", "false", "nil"):
            return {"true": True, "false": False, "nil": None}[v]
        if (kind, v) == ("sym", "{"):
            return table()
        raise LuaError(f"unexpected {v!r}")

    def table():
        nonlocal i
        out, n = {}, 0
        while True:
            kind, v = toks[i]
            if (kind, v) == ("sym", "}"):
                i += 1
                break
            if (kind, v) == ("sym", "["):
                i += 1
                key = value()
                if toks[i] != ("sym", "]") or toks[i + 1] != ("sym", "="):
                    raise LuaError("bad table key")
                i += 2
                out[key] = value()
            elif kind == "name" and toks[i + 1] == ("sym", "="):
                i += 2
                out[v] = value()
            else:
                n += 1
                out[n] = value()
            if toks[i] in (("sym", ","), ("sym", ";")):
                i += 1
        if out and all(isinstance(k, int) for k in out) and sorted(out) == list(
                range(1, len(out) + 1)):
            return [out[k] for k in range(1, len(out) + 1)]
        return out

    found = {}
    try:
        while i < len(toks):
            kind, name = toks[i]
            if kind != "name" or toks[i + 1] != ("sym", "="):
                raise LuaError(f"expected NAME = at token {i}")
            i += 2
            found[name] = value()
    except IndexError:
        raise LuaError("the file ends in the middle of a value") from None
    return found


# ------------------------------------------------------------------ install
_dirs = {"t": 0, "key": None, "dirs": []}


def wow_dirs(settings=None) -> list[Path]:
    """Forever installs (folders holding Interface/ and WTF/), looked up at most every 10 min
    (the app checks for saved scans every few seconds)."""
    key = (settings or {}).get("wow_dir")
    if _dirs["key"] == key and time.time() - _dirs["t"] < 600:
        return list(_dirs["dirs"])
    out = _find_dirs(settings)
    _dirs.update(t=time.time(), key=key, dirs=out)
    return list(out)


def _find_dirs(settings) -> list[Path]:
    out = []
    for p in whatstraining.forever_dirs(settings):
        if p not in out:
            out.append(p)
    # forever_dirs only lists installs with the What's Training addon; look for plain ones too
    for p in _candidates(settings):
        if (p / "Interface" / "AddOns").is_dir() and p not in out:
            out.append(p)
    return out


def _candidates(settings):
    base = []
    if settings and settings.get("wow_dir"):
        base.append(Path(settings["wow_dir"]))
    try:
        import winreg
        for key in (r"SOFTWARE\WOW6432Node\Blizzard Entertainment\World of Warcraft",
                    r"SOFTWARE\Blizzard Entertainment\World of Warcraft"):
            try:
                with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, key) as k:
                    base.append(Path(winreg.QueryValueEx(k, "InstallPath")[0]))
            except OSError:
                pass
    except ImportError:
        pass
    for p in base:
        yield from (p, p / "_forever_", p.parent / "_forever_")


def install(settings=None, source: Path = SOURCE) -> list[Path]:
    """Copy the addon into every Forever install, or update it in place. Collected.lua and
    Data.lua are the app's notes to the addon and are only copied when missing.
    -> the folders written to."""
    if not source.is_dir():
        return []
    done = []
    for wow in wow_dirs(settings):
        dest = wow / "Interface" / "AddOns" / NAME
        dest.mkdir(parents=True, exist_ok=True)
        for f in source.iterdir():
            if not f.is_file():
                continue
            target = dest / f.name
            if f.name in (COLLECTED, "Data.lua") and target.exists():
                continue  # the app's notes to the addon, written by collect() and write_data()
            if not target.exists() or target.read_bytes() != f.read_bytes():
                shutil.copyfile(f, target)
        done.append(dest)
    return done


def addon_version(source: Path = SOURCE) -> str | None:
    try:
        m = re.search(r"^## Version:\s*(\S+)", (source / f"{NAME}.toc").read_text("utf-8"), re.M)
        return m.group(1) if m else None
    except OSError:
        return None


# ------------------------------------------------------------------ collect
def saved_files(settings=None) -> list[Path]:
    out = []
    for wow in wow_dirs(settings):
        out += sorted((wow / "WTF" / "Account").glob(f"*/SavedVariables/{SAVED}"))
    return out


def ladder_rows(text: str) -> list[tuple[int, int, int]]:
    """"unit:units:auctions,..." -> [(unit, units, auctions)]."""
    rows = []
    for part in text.split(","):
        bits = part.split(":")
        if len(bits) != 3:
            raise ValueError(f"bad ladder step {part!r}")
        unit, units, n = (int(b) for b in bits)
        if unit > 0 and units > 0 and n > 0:
            rows.append((unit, units, n))
    return rows


def scan_listings(scan: dict) -> list[tuple[int, int, int]]:
    """A scan's ladders as (item, unit, quantity) listings, the shape engine.aggregate takes.
    A ladder step of k auctions becomes k listings sharing its units, so listing counts match."""
    out = []
    items = scan.get("items") or {}
    for iid, text in (items.items() if isinstance(items, dict) else enumerate(items, 1)):
        if not isinstance(text, str) or not text:
            continue
        for unit, units, n in ladder_rows(text):
            each, extra = divmod(units, n)
            for k in range(n):
                q = each + (1 if k < extra else 0)
                if q:
                    out.append((int(iid), unit, q))
    return out


def browse_listings(scan: dict, base: dict) -> list[tuple[int, int, int]]:
    """A browse scan (1.48.0: each item's cheapest price and units listed, no levels above) as listings, put over
    the last full reading's ladder (`base`: {item id str: aggregated price}): its levels above the new cheapest are
    kept while the units add up, the rest of the units sit at the cheapest. An item the full reading lacked has
    all its units at the cheapest. Items the browse scan didn't see aren't listed now (it covers the whole house)."""
    out = []
    for iid, text in (scan.get("items") or {}).items():
        if not isinstance(text, str) or not text:
            continue
        bits = text.split(":")
        try:
            low, units = int(bits[0]), int(bits[1])
        except (ValueError, IndexError):
            raise ValueError(f"bad browse entry {text!r}")
        if low <= 0 or units <= 0:
            continue
        above, left = [], units
        for unit, qty in (base.get(str(iid)) or {}).get("ladder") or []:
            if unit <= low or left <= 1:
                continue
            take = min(qty, left - 1)          # at least one unit stays at the cheapest
            above.append((int(iid), int(unit), int(take)))
            left -= take
        out.append((int(iid), low, left))
        out += above
    return out


def load_state() -> dict:
    return store._load("addon.json", {"collected": 0, "scans": []})


def same_house(scan_items: dict, api_items: dict) -> tuple[bool, str]:
    """Does a scan look like the auction house the API prices come from? Compares market values
    of the items both have: most should agree within a few percent (prices drift, not jump)."""
    common = [k for k in scan_items if str(k) in api_items and api_items[str(k)].get("market")]
    if not api_items:
        return True, "no API prices to compare with"
    if len(common) < max(50, len(scan_items) * 0.3):
        return False, f"only {len(common)} of its {len(scan_items)} items are on your auction house"
    ratios = [scan_items[k]["market"] / api_items[str(k)]["market"] for k in common]
    med = statistics.median(ratios)
    close = sum(1 for r in ratios if 0.8 <= r <= 1.25) / len(ratios)
    if not 0.85 <= med <= 1.18 or close < 0.5:
        return False, (f"its prices don't match your auction house (median ×{med:.2f}, "
                       f"{close:.0%} within 25%)")
    return True, f"{len(common)} items, median ×{med:.2f} of the API price"


def _stable(path: Path) -> os.stat_result | None:
    try:
        st = path.stat()
    except OSError:
        return None
    return st if time.time() - st.st_mtime >= SETTLE else None


def pending(settings=None) -> list[Path]:
    """Saved files the game has finished writing, waiting to be collected. A file the app
    rewrote itself (only the ledger left in it, see strip_scans) waits until the game writes it
    again."""
    kept = load_state().get("kept", {})
    out = []
    for p in saved_files(settings):
        st = _stable(p)
        if st and kept.get(str(p)) != [st.st_mtime, st.st_size]:
            out.append(p)
    return out


_GLOBAL = re.compile(r"^([A-Za-z_]\w*)\s*=", re.M)


def strip_scans(text: str) -> str | None:
    """The saved file without ForgeLedgerDB (the scans and crafts the app takes): the other
    account-wide globals, ForgeLedgerAccount (the tooltips' inventory and buy/sell history), must
    stay, since the game reads them back at login. None when nothing else is in it.

    The game writes each global from column 0 ("Name = {"), and table keys inside as
    ["key"] = ..., so a line starting with a bare name starts the next global."""
    starts = [(m.start(), m.group(1)) for m in _GLOBAL.finditer(text)]
    keep = []
    for i, (at, name) in enumerate(starts):
        end = starts[i + 1][0] if i + 1 < len(starts) else len(text)
        if name != "ForgeLedgerDB":
            keep.append(text[at:end].rstrip() + "\n")
    return "\n".join(keep) if keep else None


CRAFTS = "crafts.json"  # the addon's recorded crafts, in the app's data folder


def craft_rows(raw) -> list[dict]:
    """The addon's "time:spell:line:before:after:difficulty:overtime" strings, since addon 1.46.0 with
    ":skill cap:game build" (kept as "max" and "build") and since 1.47.0 ":character" ("char"), -> dicts (bad ones are skipped). difficulty: the game's 0 orange, 1 yellow, 2 green, 3 gray, -1 unknown;
    overtime -1 when the addon couldn't read it."""
    if isinstance(raw, dict):
        raw = list(raw.values())
    out = []
    for c in raw:
        bits = str(c).split(":")
        if len(bits) not in (7, 9, 10):
            continue
        try:
            t, spell, line, before, after, d, ot = (int(b) for b in bits[:7])
            cap = int(bits[7]) if len(bits) > 7 else 0
        except ValueError:
            continue
        out.append({"t": t, "spell": spell, "line": line, "before": before, "after": after,
                    "difficulty": d, "overtime": ot, **({"max": cap, "build": bits[8]} if cap else {}),
                    **({"char": bits[9]} if len(bits) == 10 else {})})
    return out


def collect(settings, progress=print) -> dict:
    """Take every scan the addon saved into the app's data, then delete the saved files.
    -> {"scans": taken, "skipped": [reasons], "auctions": n, "files": n}"""
    result = {"scans": 0, "skipped": [], "auctions": 0, "files": 0, "latest": None, "crafts": 0,
              "ledger": False, "sessions": 0, "neutral": 0, "veins": 0}
    files = pending(settings)
    if not files:
        return result
    with store._Lock():
        state = load_state()
        prices = store.load_prices()
        tracked = store.tracked_items()
        faction = settings.get("faction", "Horde")
        newest = state.get("collected", 0)
        crafts = store._load(CRAFTS, [])
        for path in files:
            st = _stable(path)
            if not st:
                continue
            try:
                found = parse_saved(path.read_text("utf-8", errors="replace"))
            except (OSError, LuaError) as e:
                result["skipped"].append(f"{path.name}: couldn't read it yet ({e})")
                continue
            # the tooltips' inventory and buy/sell history, and the gold log (Ledger.lua): a copy for
            # the Ledger tab (the file keeps it; the game reads it back at login)
            account = found.get("ForgeLedgerAccount")
            if isinstance(account, dict):
                ledger.save(account)
                result["ledger"] = True
            # recorded crafts (Leveling.lua), for measuring Working Overtime
            for c in craft_rows((found.get("ForgeLedgerDB") or {}).get("crafts") or []):
                if c["t"] > state.get("collected", 0):
                    crafts.append(c)
                    newest = max(newest, c["t"])
                    result["crafts"] += 1
            # mined veins with their layer (Minimap.lua, 1.86.0): merged by the vein's own id, so a row the game
            # writes again changes nothing
            mined = veins.rows((found.get("ForgeLedgerDB") or {}).get("veins"))
            if mined:
                result["veins"] += veins.add(mined)
                newest = max(newest, max(v["last"] for v in mined))
            # ended farming sessions (Farm.lua), for the Grind spots tab
            fresh = [s for s in grind.taken_rows((found.get("ForgeLedgerDB") or {}).get("farm"))
                     if s["t1"] > state.get("collected", 0)]
            if fresh:
                result["sessions"] += grind.add(fresh)
                newest = max(newest, max(s["t1"] for s in fresh))
            scans = (found.get("ForgeLedgerDB") or {}).get("scans") or []
            if isinstance(scans, dict):
                scans = list(scans.values())
            for scan in sorted(scans, key=lambda s: s.get("t") or 0):
                t = int(scan.get("t") or 0)
                if t <= state.get("collected", 0):
                    continue  # taken before; the game wrote it again from memory
                newest = max(newest, t)
                if scan.get("faction") == "Neutral":
                    # a neutral (Blackwater) house: recorded on its own (owner's ask, 1.44.0), never your prices
                    why = _take_neutral(scan, tracked, state)
                    if why:
                        result["skipped"].append(why)
                    else:
                        result["neutral"] += 1
                    continue
                why = _take(scan, prices, tracked, faction, state, progress)
                if why:
                    result["skipped"].append(why)
                else:
                    result["scans"] += 1
                    result["auctions"] += int(scan.get("read") or 0)
                    result["latest"] = t
            # gone from the game folder: only the app's copy is left. If the game rewrote the
            # file while we read it, leave the new one for next time.
            try:
                now = path.stat()
            except OSError:
                now = None
            if now and (now.st_mtime, now.st_size) == (st.st_mtime, st.st_size):
                rest = strip_scans(path.read_text("utf-8", errors="replace"))
                if rest is None:
                    path.unlink(missing_ok=True)
                    state.get("kept", {}).pop(str(path), None)
                else:
                    tmp = path.with_suffix(".tmp")
                    tmp.write_text(rest, "utf-8")
                    os.replace(tmp, path)
                    done = path.stat()
                    state.setdefault("kept", {})[str(path)] = [done.st_mtime, done.st_size]
                Path(str(path) + ".bak").unlink(missing_ok=True)
                result["files"] += 1
        if newest > state.get("collected", 0):
            state["collected"] = newest
            for wow in wow_dirs(settings):
                dest = wow / "Interface" / "AddOns" / NAME
                if dest.is_dir():
                    (dest / COLLECTED).write_text(
                        "-- The ForgeLedger app rewrites this file after it collects scans: scans up "
                        "to this time are in the app now.\n"
                        f"ForgeLedgerCollected = {newest}\n", "utf-8")
        state["scans"] = state.get("scans", [])[-200:]
        if result["crafts"]:
            store._save(CRAFTS, crafts[-50000:])
        store._save("addon.json", state)
        if result["scans"]:
            store._save("prices.json", prices)
    return result


def _take_neutral(scan, tracked, state) -> str | None:
    """Fold a neutral house's read into prices_neutral.json. -> why it was skipped, or None."""
    t = int(scan["t"])
    when = time.strftime("%d %b %H:%M", time.localtime(t))
    note = {"t": t, "realm": scan.get("realm"), "faction": "Neutral", "auctions": scan.get("read"),
            "taken": int(time.time())}
    data = store.load_neutral()
    if scan.get("kind") == "browse":
        note["kind"] = "browse"
    try:
        items = engine.aggregate(browse_listings(scan, data.get("items") or {}) if scan.get("kind") == "browse"
                                 else scan_listings(scan))
    except ValueError as e:
        items, note["skipped"] = {}, f"unreadable ({e})"
    if items and not note.get("skipped"):
        ok, how = same_house(items, data.get("items", {}))
        note["check"] = how
        if ok:
            store.fold_neutral(data, items, t, "addon", tracked)
            store.save_neutral(data)
            note["neutral"] = len(items)
        else:
            note["skipped"] = f"neutral house: {how}"
    elif not note.get("skipped"):
        note["skipped"] = "no buyout auctions"
    state.setdefault("scans", []).append(note)
    return f"neutral scan of {when}: {note['skipped']}" if note.get("skipped") else None


def _take(scan, prices, tracked, faction, state, progress) -> str | None:
    """Fold one scan into prices (in place). -> why it was skipped, or None."""
    t = int(scan["t"])
    when = time.strftime("%d %b %H:%M", time.localtime(t))
    note = {"t": t, "realm": scan.get("realm"), "faction": scan.get("faction"),
            "auctions": scan.get("read"), "taken": int(time.time())}
    if scan.get("faction") and scan["faction"] != faction:
        note["skipped"] = f"{scan['faction']} auction house; yours is {faction}"
        state.setdefault("scans", []).append(note)
        return f"scan of {when}: {note['skipped']}"
    if scan.get("kind") == "browse":
        note["kind"] = "browse"
    try:
        listings = (browse_listings(scan, prices.get("items") or {}) if scan.get("kind") == "browse"
                    else scan_listings(scan))
    except ValueError as e:
        note["skipped"] = f"unreadable ({e})"
        state.setdefault("scans", []).append(note)
        return f"scan of {when}: {note['skipped']}"
    items = engine.aggregate(listings)
    if not items:
        note["skipped"] = "no buyout auctions"
        state.setdefault("scans", []).append(note)
        return f"scan of {when}: empty"
    ok, how = same_house(items, prices.get("items", {}))
    note["check"] = how
    if not ok:
        note["skipped"] = how
        state.setdefault("scans", []).append(note)
        return f"scan of {when}: {how}"
    history = prices.setdefault("history", {})
    cutoff = time.time() - 14 * 86400
    for iid in tracked:
        p = items.get(iid)
        if not p:
            continue
        h = [x for x in history.get(str(iid), []) if x[0] >= cutoff]
        h.append([t, p["min"], p["market"], p["qty"]])
        h.sort(key=lambda x: x[0])
        history[str(iid)] = h
    # current prices: the newest reading wins, whether it came from the API or the game
    if t > (prices.get("updated") or 0):
        prices["items"] = {str(k): v for k, v in items.items()}
        prices["updated"] = t
        prices["source"] = "addon"
    note["items"] = len(items)
    state.setdefault("scans", []).append(note)
    progress(f"In-game {'browse scan' if scan.get('kind') == 'browse' else 'scan'} of {when}: "
             f"{scan.get('read', 0):,} {'units' if scan.get('kind') == 'browse' else 'auctions'}, {len(items):,} items")
    return None


# ------------------------------------------------------------------ data for the in-game window
DATA = "Data.lua"
TARGETS = (75, 150, 225, 300)  # the rank caps: the window levels to one of these


def _lua_str(s) -> str:
    s = str(s).replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "")
    return f'"{s}"'


def leveling_lua(profs: list[dict], names: dict, made: float, prices_at: float | None,
                 overtime: int, faction: str, ot_ranks=(0,), works: bool = False) -> str:
    """Data.lua for the addon's Leveling window.

    profs: [{"name", "line": skill line id, "recipes": candidates from leveling.candidates (each
    with "each", "learn", "how", "parts"), "ranks": What's Training ranks, "left": count left
    out}]. Per profession, Working Overtime rank and target cap, routes[ot][target][a] =
    "recipe index:b" for every skill a below the target (engine.level_choices), so the addon
    follows the chain from the character's skill with the character's own Overtime rank.
    `overtime`: the rank used when the addon can't read it. `ot_ranks`: the ranks to write (the addon
    uses the next lower one for others); `works`: whether the talent counts (craftlog.track's "use")."""
    ot_ranks = sorted({0, *ot_ranks}) if works else (0,)
    out = ["-- Written by the ForgeLedger app; it's rewritten when prices change. Don't edit.",
           "ForgeLedgerData = {",
           f"made = {int(made)},", f"prices = {int(prices_at or 0)},",
           f"overtime = {int(overtime)},", f"otWorks = {str(bool(works)).lower()},", f"faction = {_lua_str(faction)},", "profs = {"]
    used_items: dict = {}
    for p in profs:
        recs = p["recipes"]
        routes = {}
        used = []
        index = {}
        for ot in ot_ranks:
            for t in TARGETS:
                ch = engine.level_choices(recs, t, ot)
                cells = []
                for a in range(1, t):
                    if a in ch:
                        r, b = ch[a]
                        if id(r) not in index:
                            used.append(r)
                            index[id(r)] = len(used)
                        cells.append(f"{index[id(r)]}:{b}")
                    else:
                        cells.append("")
                routes[(ot, t)] = ",".join(cells)
        out.append(f"[{int(p['line'])}] = {{")
        out.append(f"name = {_lua_str(p['name'])}, left = {int(p.get('left') or 0)},")
        out.append("ranks = {")
        for r in p.get("ranks") or []:
            out.append(f"{{name = {_lua_str(r['rank'])}, at = {int(r.get('at') or 0)}, "
                       f"cap = {int(r['cap'])}, cost = {int(r.get('cost') or 0)}}},")
        out.append("},")
        out.append("recipes = {")
        for r in used:
            parts = []
            for rid, name, n, unit, src in r.get("parts") or []:
                used_items[rid] = names.get(rid) or name
                parts.append(f"{int(rid)}:{n:g}:{int(round(unit or 0))}:{src or ''}")
            cols = ", ".join(f"{k} = {int(r[k2])}" for k, k2 in
                             (("o", "orange"), ("y", "yellow"), ("g", "green"), ("x", "gray"))
                             if r.get(k2) is not None)
            out.append(f"{{n = {_lua_str(r['name'])}, i = {int(r.get('item') or 0)}, "
                       f"l = {int(engine.learn_level(r))}, {cols}, "
                       f"e = {int(round(r['each']))}, c = {int(round(r.get('learn') or 0))}, "
                       f"h = {_lua_str(r.get('how') or '')}, "
                       + (f"s = {int(r['spell'])}, " if r.get("spell") else "") +
                       f"p = {_lua_str(';'.join(parts))}}},")
        out.append("},")
        out.append("routes = {")
        for ot in ot_ranks:
            out.append(f"[{ot}] = {{")
            for t in TARGETS:
                out.append(f"[{t}] = {_lua_str(routes[(ot, t)])},")
            out.append("},")
        out.append("},")
        out.append("},")
    out.append("},")
    out.append("items = {")
    for iid in sorted(used_items):
        if used_items[iid]:
            out.append(f"[{int(iid)}] = {_lua_str(used_items[iid])},")
    out.append("},")
    out.append("}")
    return "\n".join(out) + "\n"


def write_data(text: str, settings=None) -> list[Path]:
    """Put Data.lua in every installed copy of the addon (the game reads it at login or /reload)."""
    done = []
    for wow in wow_dirs(settings):
        dest = wow / "Interface" / "AddOns" / NAME
        if not dest.is_dir():
            continue
        tmp = dest / (DATA + ".tmp")
        tmp.write_text(text, "utf-8")
        os.replace(tmp, dest / DATA)
        done.append(dest / DATA)
    return done


# ------------------------------------------------------------------ crafts page
CRAFT_FIELDS = {  # app row key -> Lua key; numbers, nil when the app has none
    "line": "L", "item": "i", "qty": "q", "req": "r", "cost": "c", "sell": "s",
    "profit": "pr", "margin": "m", "gph": "gh", "make": "mk", "pday": "pd", "sold": "sd",
    "hours": "h", "startup": "su", "breakeven": "be", "listed": "ls", "plan": "pl"}
CRAFT_FLAGS = {"known": "k", "quick": "qk", "grind": "gr", "plan_on_ah": "pa"}
_SRC = {"AH": "ah", "vendor": "vendor", "craft": "craft"}


def _lua_num(v):
    if isinstance(v, bool):
        return "1" if v else "0"
    if isinstance(v, int) or (isinstance(v, float) and v.is_integer() and abs(v) > 100):
        return str(int(v))
    return f"{v:.4g}" if abs(v) < 100 else str(round(v))


def crafts_lua(rows: list[dict], made: float, prices_at: float | None, share: float,
               trade_hours: float, umbral: bool) -> str:
    """ForgeLedgerCrafts for the addon's Crafts page: the app's Crafts tab, row by row, as the
    app worked it out (make-vs-buy, the cut, lost deposits, demand caps).

    rows: dicts with CRAFT_FIELDS / CRAFT_FLAGS keys plus "name" and "parts": [(item id, name,
    count, unit copper or None, how)] as engine.Pricer.recipe_cost gives them. Parts go out as
    "id:n:unit:src;..." (the shopping list's format; src ah / vendor / craft / none)."""
    out = ["ForgeLedgerCrafts = {", f"made = {int(made)},", f"prices = {int(prices_at or 0)},",
           f"share = {_lua_num(float(share))},", f"tradeHours = {_lua_num(float(trade_hours))},",
           f"umbral = {'true' if umbral else 'false'},", "rows = {"]
    names = {}
    for r in rows:
        cells = [f"n = {_lua_str(r['name'])}"]
        for k, lk in CRAFT_FIELDS.items():
            v = r.get(k)
            if v is not None:
                cells.append(f"{lk} = {_lua_num(v)}")
        for k, lk in CRAFT_FLAGS.items():
            if r.get(k):
                cells.append(f"{lk} = 1")
        parts = []
        for rid, name, n, unit, how in r.get("parts") or []:
            parts.append(f"{int(rid)}:{n:g}:{int(round(unit or 0))}:"
                         f"{_SRC.get(how, 'none') if unit is not None else 'none'}")
            if name and not str(name).isdigit():
                names[int(rid)] = name
        cells.append(f"p = {_lua_str(';'.join(parts))}")
        out.append("{" + ", ".join(cells) + "},")
    out.append("},")
    out.append("items = {")
    for iid in sorted(names):
        out.append(f"[{iid}] = {_lua_str(names[iid])},")
    out.append("},")
    out.append("}")
    return "\n".join(out) + "\n"


# ------------------------------------------------------------------ item tooltips
def prices_lua(items: dict, made: float, prices_at: float | None, basis: str, umbral: bool) -> str:
    """ForgeLedgerPrices for the addon's item tooltips: per item "value:min:sold per day:average
    sale:recent" (copper; sold per day with one decimal; empty when unknown). value is the app's
    price basis (min / recent / market / ...), min the cheapest listing at the last scan, recent the
    1/3/7-day blend (shown as a reference under the cheapest price).

    items: {item id: {"value", "min", "sold", "avg", "recent"}}."""
    out = ["ForgeLedgerPrices = {", f"made = {int(made)},", f"prices = {int(prices_at or 0)},",
           f"basis = {_lua_str(basis)},", f"umbral = {'true' if umbral else 'false'},", "items = {"]

    def cell(v, money=True):
        if v is None:
            return ""
        return str(int(round(v))) if money else f"{v:.1f}".rstrip("0").rstrip(".")
    for iid in sorted(items, key=int):
        p = items[iid]
        out.append(f"[{int(iid)}] = \"{cell(p.get('value'))}:{cell(p.get('min'))}:"
                   f"{cell(p.get('sold'), False)}:{cell(p.get('avg'))}:{cell(p.get('recent'))}\",")
    out.append("},")
    out.append("}")
    return "\n".join(out) + "\n"


def levels_lua(rows: list[dict]) -> str:
    """ForgeLedgerLevels for the Skill up panel in the profession window (UI.lua): "spell:yellow:gray:copper per
    craft;..." for every recipe with a known spell (rows from leveling.candidates, usable or left out)."""
    cells = {}
    for r in rows:
        if r.get("spell") and r.get("yellow") is not None and (r.get("gray") or 0) > r["yellow"]:
            each = int(round(r["each"])) if r.get("each") else ""
            cells[int(r["spell"])] = f"{int(r['spell'])}:{int(r['yellow'])}:{int(r['gray'])}:{each}"
    return "ForgeLedgerLevels = " + _lua_str(";".join(cells[k] for k in sorted(cells))) + "\n"


def refine_lua(rows: list[dict]) -> str:
    """ForgeLedgerRefine for raw materials' tooltips: the Gathering tab's refine-or-sell-raw rows,
    keyed by raw item (`raw`), with product names (`names`). Per raw item a list of "product:qty:gain:per craft of this raw:liquidity:
    bought:skill:profession" (gain in copper after the cut and lost deposits on both sides; liquidity =
    refined ÷ raw crafts sold a day, empty when unknown), highest gain per unit of the raw first."""
    by_raw: dict[int, list[tuple]] = {}
    names = {}
    for r in rows:
        if r.get("name"):
            names[int(r["item"])] = r["name"]
        liq = r.get("liq")
        liq = "" if liq is None or liq == float("inf") else f"{liq:.2f}"
        for rid, n in r.get("raw") or []:
            by_raw.setdefault(int(rid), []).append((
                r["gain"] / (n or 1), f"{int(r['item'])}:{r.get('qty') or 1:g}:{int(round(r['gain']))}:{n:g}:"
                f"{liq}:{int(round(r.get('bought') or 0))}:{int(r.get('skill') or 0)}:"
                f"{r.get('prof') or ''}"))
    out = ["ForgeLedgerRefine = {", "raw = {"]
    for rid in sorted(by_raw):
        cells = [c for _, c in sorted(by_raw[rid], key=lambda x: -x[0])]
        out.append(f"[{rid}] = {{ " + ", ".join(_lua_str(c) for c in cells) + " },")
    out.append("},")
    out.append("names = {")
    for iid in sorted(names):
        out.append(f"[{iid}] = {_lua_str(names[iid])},")
    out.append("},")
    out.append("}")
    return "\n".join(out) + "\n"


def daily_lows(own: list, daily: list, now: float, days: int = 21, ingame: str = "") -> list[tuple[int, int, int, bool]]:
    """One item's lowest price per day, newest first: [(day start, lowest unit, units listed, own scans?)].
    own: the app's scans [[t, min, market, qty], ...]; daily: Umbral's [[day, min, market, qty], ...].
    A day with own scans uses their lowest; other days Umbral's daily lowest. ingame: the addon's record
    ("day:unit:units,..."), which counts where it's lower or the only one."""
    out: dict[int, tuple[int, int, bool]] = {}
    for d, mn, _mkt, qty in daily or []:
        if mn:
            out[int(d) // 86400 * 86400] = (int(mn), int(qty or 0), False)
    mine: dict[int, tuple[int, int]] = {}
    for t, mn, _mkt, qty in own or []:
        if not mn:
            continue
        day = int(t) // 86400 * 86400
        if day not in mine or mn < mine[day][0]:
            mine[day] = (int(mn), int(qty or 0))
    for day, (mn, qty) in mine.items():
        out[day] = (mn, qty, True)
    for part in (ingame or "").split(","):
        b = part.split(":")
        if len(b) == 3 and all(x.isdigit() for x in b) and int(b[1]) > 0:
            day = int(b[0]) // 86400 * 86400
            if day not in out or int(b[1]) < out[day][0]:
                out[day] = (int(b[1]), int(b[2]), True)
    since = (int(now) // 86400 - days + 1) * 86400
    return [(d, *out[d]) for d in sorted(out, reverse=True) if d >= since]


def history_lua(items: dict) -> str:
    """ForgeLedgerHistory: item id -> "day:lowest:units:o|u,..." newest first (day = unix day start; o = the
    app's own scans, u = Umbral's daily lowest), for the in-game Sell page's Price history."""
    out = ["ForgeLedgerHistory = {"]
    for iid in sorted(items, key=int):
        rows = items[iid]
        if rows:
            cells = ",".join(f"{d}:{mn}:{q}:{'o' if own else 'u'}" for d, mn, q, own in rows)
            out.append(f"[{int(iid)}] = \"{cells}\",")
    out.append("}")
    return "\n".join(out) + "\n"


def names_lua(names: dict) -> str:
    """ForgeLedgerNames: item id -> name for every priced item the app has a name for, for the in-game Buy
    page's search box (it completes names as you type)."""
    out = ["ForgeLedgerNames = {"]
    for iid in sorted(names, key=int):
        if names[iid]:
            out.append(f"[{int(iid)}] = {_lua_str(names[iid])},")
    out.append("}")
    return "\n".join(out) + "\n"


def arb_lua(opps: list[dict], horde_at, neutral_at, neutral_hours: float, steady: float = 1.25) -> str:
    """ForgeLedgerArb for the in-game Arbitrage page (1.46.0): fl/arbitrage.py's trades, best first, each
    "id:route:units:buy avg:buy top:sell:net:profit:sold a day there:measured:vs 7-day low" (then deal, dip, spread and in how many
    scans sales were seen; route hn = buy on
    your faction's house and sell on the neutral one, nh the other way; copper; empty when unknown)."""
    def num(v, fmt="{:.0f}"):
        return "" if v is None else fmt.format(v)
    out = ["ForgeLedgerArb = {", f"t = {int(time.time())},", f"horde = {int(horde_at or 0)},",
           f"neutral = {int(neutral_at or 0)},", f"hours = {neutral_hours or 0:.1f},", f"steady = {steady:g},",
           "rows = {"]
    for o in opps:
        route = o.get("route") or ("hn" if o["buy"] != "Blackwater" else "nh")
        out.append(_lua_str(":".join([
            str(int(o["id"])), route, str(int(o["n"])), num(o["buy_avg"]), num(o["buy_top"]), num(o["sell"]),
            num(o["net"]), num(o["profit"]), num(o.get("per_day"), "{:.2f}"), "1" if o.get("measured") else "0",
            num(o.get("stable"), "{:.3f}"), str(int(o.get("deal") or 0)), num(o.get("dip"), "{:.3f}"),
            num(o.get("spread"), "{:.3f}"), num(o.get("seen"))])) + ",")
    out.append("},")
    out.append("}")
    return "\n".join(out) + "\n"


def characters_lua(names: list[str]) -> str:
    """The app's saved characters, for the mail window's Alts list (a character shows there without
    having logged in with the addon)."""
    names = [n for n in dict.fromkeys(str(n).strip() for n in names or []) if n]
    return "ForgeLedgerCharacters = { " + ", ".join(_lua_str(n) for n in names) + " }\n"
