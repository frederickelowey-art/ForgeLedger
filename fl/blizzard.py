"""Blizzard Game Data API client for WoW Forever.

Forever has no realms. Auction houses hang off "rulesets" in the dynamic-forever-{region}
namespace, and game data (items, recipes, professions) lives in static-forever-{region}.
This API is not officially documented for Forever yet; the shapes here follow what the
community has observed since launch (Nov 2026).
"""
from __future__ import annotations

import base64
import json
import time
import urllib.error
import urllib.parse
import urllib.request

USER_AGENT = "ForgeLedger/1.0 (personal WoW Forever crafting tool)"


class BlizzardError(Exception):
    pass


class BlizzardClient:
    def __init__(self, client_id: str, client_secret: str, region: str = "us", opener=None):
        if not client_id or not client_secret:
            raise BlizzardError("Add your Blizzard client ID and secret in Settings first.")
        self.client_id = client_id.strip()
        self.client_secret = client_secret.strip()
        self.region = region.lower()
        self.api = f"https://{self.region}.api.blizzard.com"
        self.dynamic = f"dynamic-forever-{self.region}"
        self.static = f"static-forever-{self.region}"
        self.profile = f"profile-forever-{self.region}"
        self._token = None
        self._token_expiry = 0.0
        # `opener(url, headers, data) -> (status, bytes)`; swapped out in tests.
        self._open = opener or _http

    # ---------------------------------------------------------------- auth
    def token(self) -> str:
        if self._token and time.time() < self._token_expiry - 60:
            return self._token
        basic = base64.b64encode(f"{self.client_id}:{self.client_secret}".encode()).decode()
        status, body = self._open(
            "https://oauth.battle.net/token",
            {"Authorization": f"Basic {basic}",
             "Content-Type": "application/x-www-form-urlencoded"},
            b"grant_type=client_credentials",
        )
        if status != 200:
            raise BlizzardError(f"Sign-in to Blizzard's API failed ({status}). "
                                "Check the client ID and secret.")
        data = json.loads(body)
        self._token = data["access_token"]
        self._token_expiry = time.time() + float(data.get("expires_in", 3600))
        return self._token

    def get(self, path_or_href: str, namespace: str, retries: int = 3):
        """GET a path or absolute href. Returns parsed JSON, or None on 404."""
        url = path_or_href if path_or_href.startswith("http") else self.api + path_or_href
        parts = urllib.parse.urlsplit(url)
        query = dict(urllib.parse.parse_qsl(parts.query))
        query["namespace"] = namespace
        query["locale"] = "en_US"
        url = urllib.parse.urlunsplit(parts._replace(query=urllib.parse.urlencode(query)))
        for attempt in range(retries + 1):
            status, body = self._open(url, {"Authorization": f"Bearer {self.token()}"}, None)
            if status == 404:
                return None
            if status == 200:
                return json.loads(body)
            if status in (429, 500, 502, 503, 504) and attempt < retries:
                time.sleep(1.5 * (attempt + 1))
                continue
            raise BlizzardError(f"GET {parts.path} returned {status}")
        return None

    # ---------------------------------------------------------------- auctions
    def houses(self) -> tuple[int, list[dict]]:
        """Return (ruleset_id, [{id, name}]) for every auction house."""
        idx = self.get("/data/wow/ruleset/index", self.dynamic) or {}
        rulesets = idx.get("rulesets") or []
        ruleset_id = rulesets[0]["id"] if rulesets else 1
        # The trailing slash matters on this endpoint.
        body = self.get(f"/data/wow/ruleset/{ruleset_id}/auctions/", self.dynamic) or {}
        houses = []
        for h in body.get("auctions") or []:
            name = h.get("name") or (h.get("key") or {}).get("name") or f"House {h.get('id')}"
            houses.append({"id": h["id"], "name": name, "faction": faction_from_name(name)})
        if not houses:
            raise BlizzardError("Blizzard returned no auction houses. The Forever API may have changed.")
        houses.sort(key=lambda h: h["id"])
        # Number houses within each faction (1st Horde house, 2nd Horde house, ...).
        seen: dict[str, int] = {}
        for h in houses:
            seen[h["faction"]] = seen.get(h["faction"], 0) + 1
            h["group"] = seen[h["faction"]]
        return ruleset_id, houses

    def house_listings(self, ruleset_id: int, house_id: int) -> list[dict]:
        """All raw listings (gear + commodities) for one house."""
        house = self.get(f"/data/wow/ruleset/{ruleset_id}/auctions/{house_id}", self.dynamic)
        if not house:
            return []
        raw = self._resolve(house.get("auctions"))
        commodities = self._resolve(house.get("commodities"))
        if not commodities:
            c = self.get(f"/data/wow/ruleset/{ruleset_id}/auctions/{house_id}/commodities",
                         self.dynamic) or {}
            commodities = c.get("auctions") or []
        return raw + commodities

    def _resolve(self, field):
        if not field:
            return []
        if isinstance(field, list):
            return field
        if isinstance(field, dict) and field.get("href"):
            body = self.get(field["href"], self.dynamic) or {}
            return body.get("auctions") or []
        return []

    # ---------------------------------------------------------------- game data
    def profession_recipes(self, profession_id: int, progress=None, cache=None) -> list[dict]:
        """Every recipe of one profession: id, name, crafted item, quantity, reagents.
        cache: {str(recipe id): entry} from an earlier run; only recipes not in it are fetched
        (one request each), and new ones are added to it."""
        cache = {} if cache is None else cache
        prof = self.get(f"/data/wow/profession/{profession_id}", self.static) or {}
        out = []
        for tier in prof.get("skill_tiers") or []:
            t = self.get(f"/data/wow/profession/{profession_id}/skill-tier/{tier['id']}",
                         self.static) or {}
            for cat in t.get("categories") or []:
                for rc in cat.get("recipes") or []:
                    hit = cache.get(str(rc["id"]))
                    if hit:
                        out.append({**hit, "category": cat.get("name")})
                        continue
                    r = self.get(f"/data/wow/recipe/{rc['id']}", self.static)
                    if not r:
                        continue
                    item = (r.get("crafted_item") or r.get("horde_crafted_item")
                            or r.get("alliance_crafted_item") or {})
                    cq = r.get("crafted_quantity") or {}
                    qmin = cq.get("value", cq.get("minimum", 1)) or 1
                    qmax = cq.get("value", cq.get("maximum", qmin)) or qmin
                    out.append({
                        "recipe_id": r["id"],
                        "name": r.get("name"),
                        "category": cat.get("name"),
                        "item_id": item.get("id"),
                        "qty": (qmin + qmax) / 2,
                        "reagents": [[x["reagent"]["id"], x["quantity"]]
                                     for x in r.get("reagents") or []],
                    })
                    cache[str(r["id"])] = {k: v for k, v in out[-1].items() if k != "category"}
                    if progress:
                        progress(f"Blizzard recipes: {len(out)}")
        return out

    # ---------------------------------------------------------------- characters
    def character_professions(self, character: str):
        """Professions, skill and known recipes of a Forever character.

        Forever has no realms: characters are addressed as "name-surname" in the
        profile-forever-{region} namespace. Returns
        {profession_name: {"skill": int|None, "max": int|None, "known": [(recipe_id, name)]}}
        """
        slug = character_slug(character)
        body = self.get(f"/profile/wow/character/{urllib.parse.quote(slug)}/professions",
                        self.profile)
        if body is None:
            raise BlizzardError(f"Blizzard doesn't know a character called '{character}'. Use "
                                "the full name with surname, e.g. Hamilcar-Valka. Characters "
                                "can also take a while to appear after you first log out.")
        out = {}
        for entry in (body.get("primaries") or []) + (body.get("secondaries") or []):
            name = (entry.get("profession") or {}).get("name")
            if not name:
                continue
            skill = entry.get("skill_points")
            mx = entry.get("max_skill_points")
            known = []
            for tier in entry.get("tiers") or []:
                if skill is None or (tier.get("skill_points") or 0) > (skill or 0):
                    skill = tier.get("skill_points", skill)
                    mx = tier.get("max_skill_points", mx)
                for r in tier.get("known_recipes") or []:
                    known.append((r.get("id"), r.get("name")))
            for r in entry.get("known_recipes") or []:
                known.append((r.get("id"), r.get("name")))
            out[name] = {"skill": skill, "max": mx, "known": known}
        return out

    def item(self, item_id: int):
        it = self.get(f"/data/wow/item/{item_id}", self.static)
        if not it:
            return None
        return {
            "id": it["id"],
            "name": it.get("name"),
            "quality": (it.get("quality") or {}).get("type"),
            "buy_price": it.get("purchase_price"),
            "vendor_sell": it.get("sell_price"),
            "level": it.get("level"),
        }


    def item_index(self, progress=None) -> dict[str, list]:
        """Every item in Forever's game data: {id: [name, quality, class, subclass]}, from the item search
        (1000 a page, ordered by id, each page starting after the last id: ~18 requests). Items the
        game's API lacks (a few thousand old ones) aren't there; the addon's scans name those."""
        out: dict[str, list] = {}
        start = 0
        while True:
            q = urllib.parse.quote(f"[{start},]")
            r = self.get(f"/data/wow/search/item?orderby=id&_pageSize=1000&_page=1&id={q}", self.static)
            res = (r or {}).get("results") or []
            for x in res:
                d = x.get("data") or {}
                if "id" not in d:
                    continue
                out[str(d["id"])] = [_en(d.get("name")), (d.get("quality") or {}).get("type"),
                                     _en((d.get("item_class") or {}).get("name")),
                                     _en((d.get("item_subclass") or {}).get("name")),
                                     d.get("sell_price")]    # vendor sell price (deposits; 1.45.0)
            if progress:
                progress(f"Item names: {len(out):,}")
            if len(res) < 1000:
                return out
            start = int(res[-1]["data"]["id"]) + 1


def _en(v):
    return v.get("en_US") if isinstance(v, dict) else v


def character_slug(character: str) -> str:
    """'Hamilcar Valka' / 'Hamilcar-Valka' -> 'hamilcar-valka'."""
    parts = character.strip().replace("-", " ").split()
    return "-".join(p.lower() for p in parts)


def faction_from_name(name: str) -> str:
    n = (name or "").lower()
    if "alliance" in n:
        return "Alliance"
    if "horde" in n:
        return "Horde"
    if "blackwater" in n or "neutral" in n:
        return "Blackwater"
    return "Unknown"


def _http(url, headers, data):
    req = urllib.request.Request(url, data=data, headers={"User-Agent": USER_AGENT, **headers})
    try:
        with urllib.request.urlopen(req, timeout=60) as res:
            return res.status, res.read()
    except urllib.error.HTTPError as e:
        return e.code, e.read()
