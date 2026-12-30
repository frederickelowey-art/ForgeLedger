"""Craft times (cast times) and plan sources for WoW Forever recipes, from Zephras (zephras.com).

Zephras reads the Forever client's game files. Blizzard's API has no cast times, and SeeMeta
doesn't list them. Zephras's robots.txt allows every public page; this reads two profession
pages and, for recipes learned from plans (whose cast time isn't on those pages), the crafted
item's page, whose "Created by" table names the recipe and its cast time. Results are cached in
recipes.json, so each item is read once.

Where a plan comes from (vendors, quests, drops) is on the plan item's page, in the tab panels of
its "comes from and what uses it" section. Zephras records vendors and drops from what players
upload, so a new-in-Forever plan may have nothing recorded yet.

Parsed by the text the game uses ("3 sec cast", "1 min cast") and Zephras's record links
(/forever/enUS/spell/ID/, /forever/enUS/item/ID/), not by CSS class names.
"""
from __future__ import annotations

import html
import re
import time
import urllib.error
import urllib.request

BASE = "https://zephras.com/forever/enUS"
HOME = "https://zephras.com/forever/enUS/"
CREDIT = "Craft times: Zephras"
# every Forever profession with crafts (skill line ids, the same in Blizzard's API)
PROFESSIONS = {
    "Alchemy": 171, "Blacksmithing": 164, "Enchanting": 333, "Engineering": 202,
    "Leatherworking": 165, "Tailoring": 197, "Mining": 186, "Cooking": 185, "First Aid": 129,
}
USER_AGENT = "ForgeLedger (personal WoW Forever crafting tool)"
PAUSE = 0.4  # seconds between item pages, to be gentle

ROW_RE = re.compile(r"<tr[^>]*>(.*?)</tr>", re.S)
CELL_RE = re.compile(r"<td[^>]*>(.*?)</td>", re.S)
SPELL_RE = re.compile(r'href="/forever/enUS/spell/(\d+)/"')
ITEM_RE = re.compile(r'href="/forever/enUS/item/(\d+)/"')
CAST_RE = re.compile(r">\s*(\d+(?:\.\d+)?)\s+(sec|min)\s+cast\s*<")
COOLDOWN_RE = re.compile(r">\s*(\d+(?:\.\d+)?)\s+(sec|min|hours?|days?)\s+cooldown\s*<")
UNIT = {"sec": 1, "min": 60, "hour": 3600, "hours": 3600, "day": 86400, "days": 86400}
PANEL_RE = re.compile(r'<section[^>]*\bid="([\w-]+)"[^>]*role="tabpanel"[^>]*>(.*?)</section>', re.S)
H2_RE = re.compile(r"<h2[^>]*>(.*?)</h2>", re.S)
P_RE = re.compile(r"<p[^>]*>(.*?)</p>", re.S)
A_RE = re.compile(r"<a[^>]*>(.*?)</a>(.*)", re.S)
SPAN_RE = re.compile(r"<span[^>]*>(.*?)</span>", re.S)
SKIP_PANELS = {"classic"}  # "Compared with Classic": not a source
BOILERPLATE = ("The vendor seen most often", "No player has looted")


class ZephrasError(Exception):
    pass


class NotFound(ZephrasError):
    """Zephras has no page for it (e.g. an item not in the readable game files)."""


def _http(url: str) -> str:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            return res.read().decode("utf-8", "replace")
    except urllib.error.HTTPError as e:
        kind = NotFound if e.code == 404 else ZephrasError
        raise kind(f"Zephras returned {e.code} for {url.split('/enUS')[-1]}") from None
    except urllib.error.URLError as e:
        raise ZephrasError(f"Couldn't reach Zephras: {e.reason}") from None


def cast_seconds(html: str):
    m = CAST_RE.search(html)
    if not m:
        return None
    return float(m.group(1)) * (60 if m.group(2) == "min" else 1)


def cooldown_seconds(fragment: str):
    """A recipe's cooldown ("95 hours cooldown", e.g. Mooncloth, transmutes), or None."""
    m = COOLDOWN_RE.search(fragment)
    return float(m.group(1)) * UNIT[m.group(2)] if m else None


def parse_profession(html: str) -> dict[int, dict]:
    """{crafted item id: {"cast": seconds, "cooldown": seconds or None}} for recipe rows that
    show their spell (trainer recipes)."""
    out = {}
    for row in ROW_RE.finditer(html):
        cells = CELL_RE.findall(row.group(1))
        if len(cells) < 2 or not SPELL_RE.search(cells[0]):
            continue
        item = ITEM_RE.search(cells[1])
        secs = cast_seconds(cells[0])
        if item and secs is not None:
            out.setdefault(int(item.group(1)), {"cast": secs,
                                                "cooldown": cooldown_seconds(cells[0])})
    return out


LEVEL_ROW_RE = re.compile(r'<tr data-category="[^"]*" data-src="([^"]*)"[^>]*>(.*?)</tr>', re.S)
STEP_RE = re.compile(r'class="skill-(orange|yellow|green|gray)( is-classic)?"><span '
                     r'class="visually-hidden">\w+ </span>(\d+)')
REAGENT_RE = re.compile(r'<a href="/forever/enUS/item/(\d+)/" class="reagent[^"]*">(.*?)</a>', re.S)
COUNT_RE = re.compile(r'class="reagent-count"[^>]*>(\d+)<')
HIDDEN_RE = re.compile(r'class="visually-hidden">([^<]*)<')
PLAN_PREFIX_RE = re.compile(r"^(Plans|Pattern|Formula|Recipe|Schematic|Manual|Design)\s*:\s*")
MAKES_RE = re.compile(r'class="(?:item-count|loot-count|reagent-count)"[^>]*>(\d+)<')


def parse_leveling(page: str) -> list[dict]:
    """Every recipe row on a profession page, enchants included, for skill leveling:
    {"spell", "name", "item" (None for enchants), "makes", "reagents": [[id, n, name]],
     "orange", "yellow", "green", "gray" (skill levels; orange None when the recipe is learned
     already yellow, or when Zephras only has Classic's level: that one isn't used),
     "src" (trainer, with-the-skill, vendor, quest, drop, world-drop, not-recorded-yet),
     "source" (e.g. "Trainer", "Vendor: Happy Camper (Durotar)"), "cast" (seconds)}."""
    out = []
    for src, row in LEVEL_ROW_RE.findall(page):
        cells = CELL_RE.findall(row)
        if len(cells) < 5:
            continue
        spell = SPELL_RE.search(cells[0])
        plan = None if spell else ITEM_RE.search(cells[0])  # plan recipes link the plan item
        if not spell and not plan:
            continue
        name = _text(re.sub(r'<span class="tip".*', "", cells[0], flags=re.S))
        name = PLAN_PREFIX_RE.sub("", name)
        item = ITEM_RE.search(cells[1])
        makes = MAKES_RE.search(re.sub(r'<span class="tip".*', "", cells[1], flags=re.S))
        reagents = []
        for rid, body in REAGENT_RE.findall(cells[2]):
            count = COUNT_RE.search(body)
            hidden = HIDDEN_RE.search(body)
            rname = html.unescape(hidden.group(1)).split(" \u00d7")[0].split(" \ufffd")[0] \
                if hidden else rid
            rname = re.sub(r"\s*[^\w)'\s-]\d+$", "", rname).strip()
            reagents.append([int(rid), int(count.group(1)) if count else 1, rname])
        steps = {k: int(v) for k, c, v in STEP_RE.findall(cells[3]) if not c}     # never Classic's (owner's rule)
        if "gray" not in steps:
            continue
        src_text = _text(cells[4])
        if "(Classic-based)" in src_text:
            src, src_text = "not-recorded-yet", "Not recorded in Forever yet"
        out.append({
            "spell": int(spell.group(1)) if spell else None,
            "plan": int(plan.group(1)) if plan else None, "name": name,
            "item": int(item.group(1)) if item else None,
            "makes": int(makes.group(1)) if makes else 1,
            "reagents": reagents,
            "orange": steps.get("orange"), "yellow": steps.get("yellow", steps["gray"]),
            "green": steps.get("green", steps["gray"]), "gray": steps["gray"],
            "src": src, "source": src_text,
            "cast": cast_seconds(cells[0]),
            "cooldown": cooldown_seconds(cells[0]),
        })
    return out


def parse_item(html: str):
    """{"cast", "cooldown"} of the recipe in an item page's "Created by" table, or None. The
    cooldown is read from the same table row as the cast time."""
    i = html.find("Created by")
    while i != -1:
        part = html[i:i + 20000]
        for row in ROW_RE.finditer(part):
            secs = cast_seconds(row.group(1))
            if secs is not None:
                return {"cast": secs, "cooldown": cooldown_seconds(row.group(1))}
        secs = cast_seconds(part)  # no table rows: the cast time anywhere in the section
        if secs is not None:
            return {"cast": secs, "cooldown": None}
        i = html.find("Created by", i + 10)
    return None


def _text(fragment: str) -> str:
    t = re.sub(r"<[^>]+>", " ", fragment)
    return html.unescape(re.sub(r"\s+", " ", t)).strip()


def _cell(fragment: str) -> str:
    """A table cell as text; a link with a subtitle reads "Sumi (Blacksmithing Supplier)"."""
    m = A_RE.search(fragment)
    if not m:
        return _text(fragment)
    extra = [_text(x) for x in SPAN_RE.findall(m.group(2))]
    extra = [x for x in extra if x]
    return _text(m.group(1)) + (f" ({', '.join(extra)})" if extra else "")


def parse_sources(page: str) -> dict:
    """Where an item comes from, from its page's tab panels:
    {"lists": [{"title": "Sold by", "rows": [["Sumi (Blacksmithing Supplier)", "Orgrimmar",
    "30 silver"], ...]}, ...], "notes": ["A world drop: ..."]}. Empty lists: nothing recorded."""
    lists, notes = [], []
    for pid, body in PANEL_RE.findall(page):
        if pid in SKIP_PANELS:
            continue
        h = H2_RE.search(body)
        title = re.sub(r"\s*\d+$", "", _text(h.group(1))) if h else pid.replace("-", " ").title()
        rows = []
        for row in ROW_RE.finditer(body.split("<tbody", 1)[-1] if "<tbody" in body else ""):
            cells = [_cell(c) for c in CELL_RE.findall(row.group(1))]
            if any(cells):
                rows.append(cells)
        if rows:
            lists.append({"title": title, "rows": rows})
        for p in P_RE.findall(body):
            t = _text(p)
            if t and not t.startswith(BOILERPLATE) and t not in notes:
                notes.append(t)
    return {"lists": lists, "notes": notes}


class ZephrasClient:
    def __init__(self, opener=None, pause=PAUSE):
        self._get = opener or _http
        self.pause = pause

    def profession(self, name: str) -> dict[int, dict]:
        return parse_profession(self._get(f"{BASE}/profession/{PROFESSIONS[name]}/"))

    def leveling(self, name: str) -> list[dict]:
        return parse_leveling(self._get(f"{BASE}/profession/{PROFESSIONS[name]}/"))

    def item_cast(self, item_id: int):
        if self.pause:
            time.sleep(self.pause)
        try:
            return parse_item(self._get(f"{BASE}/item/{item_id}/"))
        except NotFound:
            return None

    def item_sources(self, item_id: int):
        """parse_sources() for an item, or None if Zephras has no page for it."""
        if self.pause:
            time.sleep(self.pause)
        try:
            return parse_sources(self._get(f"{BASE}/item/{item_id}/"))
        except NotFound:
            return None


def vendor_seller(sources) -> str | None:
    """The first vendor that sells an item without limited stock (e.g. "Sumi (Blacksmithing
    Supplier)"), from parse_sources() output, or None."""
    if not sources:
        return None
    limited = {row[0].split(" (")[0] for lst in sources["lists"]
               if lst["title"].lower().startswith("sold in limited") for row in lst["rows"]}
    for lst in sources["lists"]:
        if lst["title"].lower() == "sold by":
            for row in lst["rows"]:
                if row and row[0].split(" (")[0] not in limited:
                    return row[0]
    return None


def item_url(item_id: int) -> str:
    return f"{BASE}/item/{item_id}/"
