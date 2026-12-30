"""Offline tests: fake Blizzard API + SeeMeta-shaped HTML. Run: python -m unittest discover tests"""
import json
import math
import os
import re
import tempfile
import time
import unittest
import urllib.error
from pathlib import Path

HERE = Path(__file__).parent
os.environ["FORGELEDGER_HOME"] = tempfile.mkdtemp()

from fl import engine, seemeta, store  # noqa: E402
from fl.blizzard import BlizzardClient  # noqa: E402

store.DEFAULT_SETTINGS["use_umbral"] = False  # no network in tests; Umbral is tested with a fake
store.DEFAULT_SETTINGS["use_everlook"] = store.DEFAULT_SETTINGS["use_hourly"] = False

HOUSES = [{"id": 110, "name": "Alliance Auction House"}, {"id": 111, "name": "Alliance Auction House"},
          {"id": 113, "name": "Horde Auction House"}, {"id": 114, "name": "Horde Auction House"},
          {"id": 116, "name": "Blackwater Auction House"}]

COMMODITIES = [  # house 113: thorium ore 30s-ish, bars 1g
    {"id": 1, "item": {"id": 10620}, "quantity": 40, "unit_price": 3000},
    {"id": 2, "item": {"id": 10620}, "quantity": 60, "unit_price": 3500},
    {"id": 3, "item": {"id": 12359}, "quantity": 20, "unit_price": 10000},
    {"id": 4, "item": {"id": 12359}, "quantity": 80, "unit_price": 12000},
    {"id": 5, "item": {"id": 2770}, "quantity": 100, "unit_price": 20},
    {"id": 6, "item": {"id": 2840}, "quantity": 100, "unit_price": 60},
    {"id": 7, "item": {"id": 7910}, "quantity": 3, "unit_price": 150000},
    {"id": 8, "item": {"id": 7909}, "quantity": 5, "unit_price": 20000},
]
GEAR = [{"id": 52, "item": {"id": 12682}, "quantity": 1, "buyout": 500000},  # Plans: Thorium Armor
        {"id": 50, "item": {"id": 12405}, "quantity": 1, "buyout": 400000},
        {"id": 51, "item": {"id": 12405}, "quantity": 1, "buyout": 450000}]

RECIPES = {  # Blizzard recipe id -> recipe body
    900: {"id": 900, "name": "Thorium Armor", "crafted_item": {"id": 12405},
          "reagents": [{"reagent": {"id": 12359, "name": "Thorium Bar"}, "quantity": 16},
                       {"reagent": {"id": 7910, "name": "Star Ruby"}, "quantity": 1},
                       {"reagent": {"id": 7909, "name": "Aquamarine"}, "quantity": 1}],
          "crafted_quantity": {"value": 1}},
    901: {"id": 901, "name": "Copper Rod", "crafted_item": {"id": 6217},
          "reagents": [{"reagent": {"id": 2840}, "quantity": 1}], "crafted_quantity": {"value": 1}},
    950: {"id": 950, "name": "Smelt Thorium", "crafted_item": {"id": 12359},
          "reagents": [{"reagent": {"id": 10620}, "quantity": 1}], "crafted_quantity": {"value": 1}},
    951: {"id": 951, "name": "Smelt Copper", "crafted_item": {"id": 2840},
          "reagents": [{"reagent": {"id": 2770}, "quantity": 1}], "crafted_quantity": {"value": 1}},
}


def fake_blizzard(url, headers, data):
    if "oauth" in url:
        return 200, b'{"access_token":"t","expires_in":86400}'
    path = re.sub(r"\?.*", "", url.split(".com", 1)[1])
    routes = {
        "/data/wow/ruleset/index": {"rulesets": [{"id": 1, "name": "PvP"}]},
        "/data/wow/ruleset/1/auctions/": {"auctions": HOUSES},
        "/data/wow/ruleset/1/auctions/113": {"auctions": GEAR,
                                             "commodities": {"href": "https://us.api.blizzard.com/data/wow/ruleset/1/auctions/113/commodities"}},
        "/data/wow/ruleset/1/auctions/113/commodities": {"auctions": COMMODITIES},
        "/data/wow/profession/164": {"skill_tiers": [{"id": 1, "name": "Blacksmithing"}]},
        "/data/wow/profession/164/skill-tier/1": {"categories": [{"name": "Armor", "recipes": [{"id": 900}, {"id": 901}]}]},
        "/data/wow/profession/186": {"skill_tiers": [{"id": 2, "name": "Mining"}]},
        "/data/wow/profession/186/skill-tier/2": {"categories": [{"name": "Smelting", "recipes": [{"id": 950}, {"id": 951}]}]},
    }
    if path == "/profile/wow/character/hamilcar-valka/professions":
        assert "namespace=profile-forever-us" in url
        return 200, json.dumps({"primaries": [
            {"profession": {"name": "Mining", "id": 186},
             "tiers": [{"skill_points": 300, "max_skill_points": 300,
                        "known_recipes": [{"id": 950, "name": "Smelt Thorium"},
                                          {"id": 951, "name": "Smelt Copper"}]}]},
            {"profession": {"name": "Blacksmithing", "id": 164},
             "tiers": [{"skill_points": 262, "max_skill_points": 300,
                        "known_recipes": [{"id": 900, "name": "Thorium Armor"},
                                          {"id": 99999, "name": "Some Unknown Plan"}]}]}],
            "secondaries": [{"profession": {"name": "Cooking"}}]}).encode()
    m = re.match(r"/data/wow/recipe/(\d+)$", path)
    if m:
        body = RECIPES.get(int(m.group(1)))
        return (200, json.dumps(body).encode()) if body else (404, b"")
    m = re.match(r"/data/wow/item/(\d+)$", path)
    if m:
        iid = int(m.group(1))
        names = {2880: ("Weak Flux", 100), 3857: ("Coal", 500), 3466: ("Strong Flux", 2000),
                 18567: ("Elemental Flux", 40000)}
        name, buy = names.get(iid, (f"Item {iid}", 0))
        return 200, json.dumps({"id": iid, "name": name, "quality": {"type": "COMMON"},
                                "purchase_price": buy, "sell_price": buy // 4}).encode()
    if path in routes:
        return 200, json.dumps(routes[path]).encode()
    return 404, b""


def fake_item_search(url, headers, data):
    """Blizzard's item search: 1000 a page by id, from the id in the query's [start,] range."""
    if "oauth" in url:
        return 200, json.dumps({"access_token": "t", "expires_in": 3600}).encode()
    import urllib.parse as up
    q = dict(up.parse_qsl(up.urlsplit(url).query))
    start = int(q["id"].strip("[],"))
    ids = [i for i in range(25, 2600, 2) if i >= start][:1000]
    res = [{"data": {"id": i, "name": {"en_US": f"Item{i}", "de_DE": "x"}, "quality": {"type": "COMMON"},
                     "item_class": {"name": {"en_US": "Trade Goods"}},
                     "item_subclass": {"name": {"en_US": "Metal & Stone"}}, "sell_price": i * 3}} for i in ids]
    return 200, json.dumps({"page": 1, "pageSize": 1000, "results": res}).encode()


def fake_seemeta(url):
    for name in ("blacksmithing", "mining"):
        if url.rstrip("/").split("/")[-1] == name:
            return (HERE / "fixtures" / f"seemeta_{name}.html").read_text()
    return "<html><body><p>No recipes</p></body></html>"  # the other professions


class EngineTests(unittest.TestCase):
    def test_market_is_cheapest_15_percent(self):
        agg = engine.aggregate(engine.normalize(COMMODITIES + GEAR))
        self.assertEqual(agg[10620]["min"], 3000)
        self.assertEqual(agg[10620]["market"], 3000)  # 15 of 100 units all at 30s
        self.assertEqual(agg[12405]["min"], 400000)   # gear buyout per unit
        self.assertEqual(agg[12359]["qty"], 100)

    def test_gold_format(self):
        self.assertEqual(engine.gold(123456), "12g 34s 56c")
        self.assertEqual(engine.gold(-250), "-2s 50c")

    def test_can_learn(self):
        r = {"required_skill": 250}
        self.assertFalse(engine.can_learn(r, 240))
        self.assertTrue(engine.can_learn(r, 250))
        self.assertTrue(engine.can_learn(r, None))


class EndToEnd(unittest.TestCase):
    def test_pipeline(self):
        settings = store.load_settings()
        settings.update(client_id="x", client_secret="y", house_id=113, house_name="Horde PvP",
                        skills={"Blacksmithing": 260, "Mining": 300})
        bz = BlizzardClient("x", "y", opener=fake_blizzard)

        ruleset, houses = bz.houses()
        horde = [h for h in houses if h["faction"] == "Horde"]
        self.assertEqual((horde[0]["id"], horde[0]["group"]), (113, 1))

        db = store.update_recipes(settings, progress=lambda m: None, bz=bz,
                                  seemeta_opener=fake_seemeta)
        self.assertEqual(len(db["recipes"]), 8)
        armor = next(r for r in db["recipes"] if r["item_id"] == 12405)
        self.assertEqual(armor["recipe_id"], 900)
        self.assertEqual(db["items"]["2880"]["buy_price"], 100)

        prices = store.update_prices(settings, progress=lambda m: None, bz=bz)
        self.assertIn("12359", prices["items"])

        vendor = {int(k): db["items"][k]["buy_price"] for k in settings["vendor_items"]
                  if k in db["items"]}
        rows = engine.evaluate(db["recipes"], {int(k): v for k, v in prices["items"].items()},
                               vendor, skills=settings["skills"])
        bar = next(r for r in rows if r["recipe"]["item_id"] == 12359)
        # Buy ore at 30s, sell bar at 1g market -> 1g*0.95 - 30s = 65s, less the 1 copper
        # minimum deposit lost once per sale (no vendor price, no sale rate: assumed 50%)
        self.assertEqual(bar["cost"], 3000)
        self.assertAlmostEqual(bar["profit"], 6499)
        armor_row = next(r for r in rows if r["recipe"]["item_id"] == 12405)
        # Bars are cheaper to smelt (30s) than buy (1g): 16*3000 + 150000 + 20000
        self.assertEqual(armor_row["cost"], 16 * 3000 + 150000 + 20000)
        self.assertEqual([p[4] for p in armor_row["parts"]][0], "craft")
        self.assertTrue(armor_row["can_learn"])
        # Plan on the AH at 50g; profit/craft = 40g*0.95 - 21g80s = 16g20s -> 4 crafts to pay off
        self.assertEqual(armor_row["startup"], 500000)
        self.assertEqual(armor_row["breakeven"], 4)
        owned_rows = engine.evaluate(db["recipes"], {int(k): v for k, v in prices["items"].items()},
                                     vendor, skills=settings["skills"], owned={12405})
        owned_armor = next(r for r in owned_rows if r["recipe"]["item_id"] == 12405)
        self.assertEqual((owned_armor["startup"], owned_armor["plan_owned"]), (0, True))
        boots = next(r for r in rows if r["recipe"]["item_id"] == 250620)
        self.assertEqual((boots["startup"], boots["plan_on_ah"]), (0, False))

        settings["known"] = [6217]
        settings["character"] = "Hamilcar Valka"
        summary = store.sync_character(settings, progress=lambda m: None, bz=bz)
        self.assertEqual(summary["skills"], {"Blacksmithing": 262, "Mining": 300})
        self.assertEqual(set(settings["known"]), {12359, 2840, 12405})  # synced list replaces marks
        self.assertEqual(summary["unmatched"], ["Some Unknown Plan"])
        self.assertEqual(store.load_settings()["skills"]["Blacksmithing"], 262)

        known_rows = engine.evaluate(db["recipes"], {int(k): v for k, v in prices["items"].items()},
                                     vendor, skills=settings["skills"], known={12359, 2840},
                                     only_craftable=True)
        self.assertEqual({r["recipe"]["item_id"] for r in known_rows}, {12359, 2840})


class DepositAndAverageTests(unittest.TestCase):
    def test_deposit_rates(self):
        # Steel Plate Helm: vendor sell 19s 44c
        self.assertEqual(engine.deposit(1944, 1, "Horde", 2), 97)      # 5%
        self.assertEqual(engine.deposit(1944, 1, "Horde", 8), 388)     # 20%
        self.assertEqual(engine.deposit(1944, 1, "Horde", 24), 1166)   # 60%
        self.assertEqual(engine.deposit(1944, 1, "Blackwater", 24), 5832)  # 300%
        self.assertEqual(engine.deposit(13, 1, "Horde", 2), 1)         # 1 copper minimum
        self.assertEqual(engine.deposit(None, 1, "Horde", 24), 1)      # no vendor price

    def test_deposit_loss(self):
        self.assertEqual(engine.deposit_loss(1000, 1.0), 0)       # always sells: refunded
        self.assertAlmostEqual(engine.deposit_loss(1000, 0.8), 250)  # 1 in 5 expires
        self.assertAlmostEqual(engine.deposit_loss(1000, 0.25), 3000)
        self.assertEqual(engine.deposit_loss(1000, None), 1000)   # assumed 50%
        self.assertAlmostEqual(engine.deposit_loss(1000, 0.0), 19000)  # capped at 5%

    def test_profit_subtracts_expected_deposit_loss(self):
        rec = {"profession": "Blacksmithing", "item_id": 7922, "name": "Steel Plate Helm",
               "required_skill": 1, "reagents": [[3859, 1, "Steel Bar"]], "qty": 1}
        prices = {7922: {"market": 10000, "min": 10000, "qty": 5, "listings": 5},
                  3859: {"market": 2000, "min": 2000, "qty": 50, "listings": 9}}
        args = dict(skills={"Blacksmithing": 300}, vendor_sell={7922: 1944}, listing_hours=24)
        base = engine.evaluate([rec], prices, {}, **args, sale_rates={7922: 1.0})[0]
        self.assertEqual(base["profit"], 10000 * 0.95 - 2000)
        row = engine.evaluate([rec], prices, {}, **args, sale_rates={7922: 0.6})[0]
        self.assertEqual(row["deposit"], 1166)
        self.assertAlmostEqual(row["profit"], 10000 * 0.95 - 2000 - 1166 * 0.4 / 0.6)

    def test_window_averages_and_blend(self):
        now = 10 * 86400
        series = [[d, 100 * d, 1] for d in range(1, 11)]  # Umbral daily rows, day 1..10
        avgs = engine.window_averages([], series, now)
        self.assertEqual(avgs[1], (1000, "Umbral"))
        self.assertEqual(avgs[3], (900, "Umbral"))
        self.assertEqual(avgs[7], (700, "Umbral"))
        self.assertEqual(engine.blend(avgs, 0), round(1000 * .5 + 900 * .3 + 700 * .2))
        # own scans covering the last day win for the 1-day window only
        own = [[now - 86400 + h * 3600, 0, 2000, 1] for h in range(24)]
        avgs = engine.window_averages(own, series, now)
        self.assertEqual(avgs[1], (2000, "scans"))
        self.assertEqual(avgs[3][1], "Umbral")
        self.assertEqual(engine.blend({}, 555), 555)
        self.assertEqual(engine.blend({7: (700, "Umbral")}, 0), 700)  # weights renormalised


class TimeTests(unittest.TestCase):
    """Breastplate from 2 bars; a bar is bought (10s) or smelted from ore (4s, 3 s cast)."""

    def setUp(self):
        self.recs = [
            {"profession": "Mining", "item_id": 1, "name": "Bar", "reagents": [[9, 1, "Ore"]],
             "qty": 1},
            {"profession": "Blacksmithing", "item_id": 2, "name": "Breastplate",
             "reagents": [[1, 2, "Bar"]], "qty": 1}]
        self.price = {1: 1000, 9: 400}
        self.planner = engine.TimePlanner({r["item_id"]: r for r in self.recs},
                                          self.price.get, lambda rec: True, {1: 3.0, 2: 30.0})

    def test_options(self):
        opts = self.planner.recipe_options(self.recs[1])
        self.assertEqual([(o["cost"], o["secs"]) for o in opts], [(800, 36.0), (2000, 30.0)])
        self.assertEqual(opts[0]["crafts"], {1: 2})  # smelt 2 bars

    def _row(self, sell=3000):
        row = {"recipe": self.recs[1], "revenue": sell, "deposit_loss": 0}
        engine.attach_time_options([row], self.planner)
        return row

    def test_gold_per_hour_takes_the_faster_option(self):
        row = self._row()  # buy: 1000 profit / 30 s; smelt: 2200 / 36 s
        self.assertAlmostEqual(row["gph"], 2200 / 36 * 3600)

    def test_capped_demand_prefers_smelting(self):
        row = self._row(sell=2100)  # buy: 100 profit in 30 s; smelt: 1300 in 36 s
        plan = engine.plan_window([row], 15, {2: 5})  # only 5 sell, plenty of time
        self.assertEqual([(s["n"], s["option"]["cost"]) for s in plan["steps"]], [(5, 800)])
        self.assertAlmostEqual(plan["gold"], 5 * 1300)

    def test_time_limited_mixes_options(self):
        # fast option is more gold per second, smelting adds profit for extra time
        row = self._row(sell=3000)
        fast = {"cost": 2000, "secs": 10.0, "buys": {}, "crafts": {}, "profit": 1000}
        slow = {"cost": 800, "secs": 40.0, "buys": {}, "crafts": {}, "profit": 2200}
        row["options"] = [slow, fast]
        plan = engine.plan_window([row], 1, {2: 100})  # 60 s: hull = fast (100/s) then slow
        self.assertEqual(sum(s["n"] for s in plan["steps"]), 6)
        self.assertAlmostEqual(plan["gold"], 6000)
        plan = engine.plan_window([row], 1, {2: 2})   # 2 units, 60 s: only 1 smelted fits
        self.assertAlmostEqual(plan["gold"], 2200 + 1000)
        plan = engine.plan_window([row], 2, {2: 2})   # 120 s: both smelted (80 s)
        self.assertAlmostEqual(plan["gold"], 4400)

    def test_craft_cap(self):
        self.assertEqual(engine.craft_cap(2917, 0.5, 8, qty=2), 243)        # bronze: 486 bars
        self.assertEqual(engine.craft_cap(8028, 0.5, 8, qty=200), 6)        # arrows: 1338
        self.assertEqual(engine.craft_cap(33, 0.5, 8, cooldown=95 * 3600), 1)  # Mooncloth
        self.assertEqual(engine.craft_cap(0.2, 0.5, 8, cooldown=95 * 3600), 0)  # nothing sells

    def test_demand_and_sell_time(self):
        self.assertEqual(engine.demand_cap(6.2, 0.5, 2), 6)
        self.assertEqual(engine.demand_cap(None, 0.5, 2), 0)
        self.assertEqual(engine.hours_to_sell(4), 6)

    def test_zephras_parsing(self):
        from fl import zephras
        page = ('<tr><td><a href="/forever/enUS/spell/9993/">Heavy Mithril Axe<span class="tip">'
                '<span>1 min cast</span></span></a></td><td><a href="/forever/enUS/item/7941/">'
                'x</a></td></tr><tr><td><a href="/forever/enUS/item/276955/">Plans</a></td>'
                '<td><a href="/forever/enUS/item/277019/">y</a></td></tr>')
        self.assertEqual(zephras.parse_profession(page), {7941: {"cast": 60.0, "cooldown": None}})
        item = '<h2>Created by</h2><table><tr><td>Azure Skyforged Chain <span>3 sec cast</span>'
        self.assertEqual(zephras.parse_item(item), {"cast": 3.0, "cooldown": None})
        moon = ('<h2>Created by <span>1</span></h2><table><tbody><tr><td><a href="/forever/enUS/'
                'spell/18560/">Mooncloth<span><span>1 min cast</span><span>95 hours cooldown'
                '</span></span></a></td><td>Tailoring</td></tr></tbody></table>')
        self.assertEqual(zephras.parse_item(moon), {"cast": 60.0, "cooldown": 95 * 3600.0})
        self.assertIsNone(zephras.parse_item("<p>No recipe makes this</p>"))


class SourceTests(unittest.TestCase):
    """Zephras plan pages: markup copied from real ones (12162, 7975), trimmed."""
    VENDOR = ('<section id="sold-by" role="tabpanel"><div><h2 id="sold-title">Sold by <span>2'
              '</span></h2></div><div><table><thead><tr><th>Vendor</th><th>Zone</th><th>Price</th>'
              '</tr></thead><tbody><tr><td><a href="/forever/enUS/npc/3356/">Sumi</a><span>'
              'Blacksmithing Supplier</span></td><td>Orgrimmar</td><td><span><span>30<span> '
              'silver</span></span></span></td></tr></tbody></table></div><p>The vendor seen most '
              'often is first.</p></section><section id="limited-stock" role="tabpanel"><div><h2>'
              'Sold in limited stock <span>1</span></h2></div><table><thead><tr><th>Vendor</th>'
              '</tr></thead><tbody><tr><td><a href="/forever/enUS/npc/2843/">Jutak</a></td><td>1'
              '</td></tr></tbody></table></section><section id="classic" role="tabpanel"><h2>'
              'Compared with Classic</h2><p>Same as Classic</p></section>')
    DROP = ('<section id="dropped-by" role="tabpanel"><div><h2>Dropped by <span>0</span></h2>'
            '</div><p>No player has looted this item from a kill yet.</p><h3>In WoW Classic&#39;s '
            'data</h3><p>A world drop: it can drop from many creatures.</p></section>')

    def test_parse(self):
        from fl import zephras
        got = zephras.parse_sources(self.VENDOR)
        self.assertEqual(got["lists"], [
            {"title": "Sold by", "rows": [["Sumi (Blacksmithing Supplier)", "Orgrimmar",
                                           "30 silver"]]},
            {"title": "Sold in limited stock", "rows": [["Jutak", "1"]]}])
        self.assertEqual(got["notes"], [])  # boilerplate and the Classic comparison left out
        got = zephras.parse_sources(self.DROP)
        self.assertEqual(got, {"lists": [], "notes": ["A world drop: it can drop from many "
                                                      "creatures."]})
        self.assertEqual(zephras.parse_sources("<p>new plan</p>"), {"lists": [], "notes": []})

    def test_cache(self):
        from fl import zephras
        calls = []

        def opener(url):
            calls.append(url)
            if "/404/" in url:
                raise zephras.NotFound("404")
            return self.VENDOR
        client = zephras.ZephrasClient(opener, pause=0)
        self.assertIsNone(store.cached_sources(12162))
        hit = store.fetch_sources(12162, client)
        self.assertEqual(hit["lists"][0]["rows"][0][1], "Orgrimmar")
        self.assertEqual(store.cached_sources(12162)["lists"], hit["lists"])
        self.assertIsNone(store.cached_sources(12162, now=time.time() + store.SOURCE_RETRY + 1))
        self.assertTrue(store.fetch_sources(404, client)["missing"])


class AltsAndVendorTests(unittest.TestCase):
    def test_alts_combine_highest_skill(self):
        class Bz:
            def character_professions(self, name):
                return {"Hamilcar Valka": {"Blacksmithing": {"skill": 262, "known": []},
                                           "Mining": {"skill": 300, "known": []}},
                        "Alt Person": {"Alchemy": {"skill": 150, "known": []},
                                       "Mining": {"skill": 120, "known": []}}}[name]
        settings = store.load_settings()
        settings["character"] = "Hamilcar Valka, Alt Person"
        self.assertEqual(store.characters(settings), ["Hamilcar Valka", "Alt Person"])
        summary = store.sync_character(settings, progress=lambda m: None, bz=Bz())
        self.assertEqual(summary["skills"], {"Alchemy": 150, "Blacksmithing": 262, "Mining": 300})
        self.assertIn("First Aid", store.load_settings()["skills"])  # every profession has a slot
        settings["characters"] = ["Hamilcar Valka", "Alt Person"]  # the saved list wins
        settings["character"] = "Someone Else"
        self.assertEqual(store.characters(settings), ["Hamilcar Valka", "Alt Person"])

    def test_vendor_seller(self):
        from fl import zephras
        src = zephras.parse_sources(SourceTests.VENDOR)
        self.assertEqual(zephras.vendor_seller(src), "Sumi (Blacksmithing Supplier)")
        only_limited = {"lists": [{"title": "Sold by", "rows": [["Jutak", "Orgrimmar", "1s"]]},
                                  {"title": "Sold in limited stock", "rows": [["Jutak", "1"]]}]}
        self.assertIsNone(zephras.vendor_seller(only_limited))
        self.assertIsNone(zephras.vendor_seller({"lists": [], "notes": []}))
        items = {"3371": {"vendor": True, "buy_price": 4}, "2880": {"buy_price": 100},
                 "2589": {"vendor": False, "buy_price": 13}}
        self.assertEqual(store.vendor_prices({"vendor_items": {"2880": "Weak Flux"}}, items),
                         {3371: 4, 2880: 100})


class SalesTests(unittest.TestCase):
    def test_detect_sales_rules(self):
        prev = [
            [1, 10620, 40, 3000, "VERY_LONG", False],  # bought out completely -> sale
            [2, 10620, 60, 3500, "VERY_LONG", False],  # partly bought (60 -> 25) -> 35 sold
            [3, 12359, 20, 50000, "VERY_LONG", False],  # vanished but a cheaper bar is still up
            [4, 12359, 10, 9000, "SHORT", False],      # vanished, could have expired -> no
            [5, 12405, 1, 400000, "LONG", True],       # gear sold near the cheapest -> sale
            [6, 12405, 1, 900000, "VERY_LONG", True],  # gear far above cheapest -> cancel?
        ]
        cur = [
            [2, 10620, 25, 3500, "VERY_LONG", False],
            [7, 12359, 5, 10000, "VERY_LONG", False],
            [8, 12405, 1, 380000, "VERY_LONG", True],
        ]
        sold = engine.detect_sales(prev, cur, 1.0)
        self.assertEqual(sorted(sold[10620]), [(35, 3500), (40, 3000)])
        self.assertNotIn(12359, sold)
        self.assertEqual(sold[12405], [(1, 400000)])
        self.assertEqual(engine.detect_sales(prev, cur, 8.0), {})  # gap too long to trust
        # a LONG listing (2h+ left) vanishing over a 3h gap might have expired
        self.assertNotIn(12405, engine.detect_sales(prev, cur, 3.0))

    def test_detect_sales_skips_bulk_reposts(self):
        # owner, 1.47.6: a seller cancels five bags and posts them again a little cheaper; one more sells for real
        prev = [[i, 14046, 1, 20000, "VERY_LONG", True] for i in range(1, 6)] + [[9, 14046, 1, 19000, "VERY_LONG", True]]
        cur = [[i, 14046, 1, 19500, "VERY_LONG", True] for i in range(11, 16)]
        sold = engine.detect_sales(prev, cur, 0.5)
        self.assertEqual(sold[14046], [(1, 19000)])     # the five reposts aren't sales; the cheaper one did sell
        self.assertEqual(len(engine.detect_sales(prev, cur, 0.5, reposts=False)[14046]), 6)

    def test_demand_summary(self):
        now = 1_000_000
        log = [[now - 3600, 10, 3000], [now - 7200, 30, 2000], [now - 10 * 86400, 99, 1]]
        d = engine.demand(log, observed_hours=48, now=now)
        self.assertEqual(d["units"], 40)
        self.assertAlmostEqual(d["per_day"], 20.0)
        self.assertEqual(d["avg_price"], 2250)

    def test_update_prices_records_sales(self):
        from unittest import mock
        settings = store.load_settings()
        settings.update(client_id="x", client_secret="y", house_id=113)
        bz = BlizzardClient("x", "y", opener=fake_blizzard)
        store.update_recipes(settings, progress=lambda m: None, bz=bz, seemeta_opener=fake_seemeta)
        (store.data_dir() / "snapshot.json").unlink(missing_ok=True)  # fresh baseline
        t0 = 1_800_000_000
        with mock.patch("time.time", return_value=t0):
            store.update_prices(settings, progress=lambda m: None, bz=bz)
        saved = list(COMMODITIES)
        try:
            COMMODITIES[0] = {**COMMODITIES[0], "quantity": 10}     # 30 thorium ore bought
            for a in COMMODITIES:
                a.setdefault("time_left", "VERY_LONG")
            with mock.patch("time.time", return_value=t0 + 3600):
                data = store.update_prices(settings, progress=lambda m: None, bz=bz)
        finally:
            COMMODITIES[:] = saved
        self.assertEqual(data["sales"]["10620"], [[t0 + 3600, 30, 3000]])
        d = store.demand_for(data, 10620, now=t0 + 3600)
        self.assertEqual((d["units"], d["hours"]), (30, 1.0))
        self.assertAlmostEqual(d["per_day"], 720.0)


UMBRAL = {
    # shapes copied from live answers on 2026-12-17 (trimmed)
    "/houses?region=us": {"region": "us", "sets": [
        {"set": "A", "ruleset": "pvp", "label": "PvP", "empty": False,
         "houses": {"alliance": 110, "horde": 113, "neutral": 116}},
        {"set": "B", "ruleset": "normal", "label": "PvE", "empty": False,
         "houses": {"alliance": 111, "horde": 114, "neutral": 117}}]},
    "/items?region=us&set=A&faction=horde": {
        "fields": ["id", "bkey", "sfx", "name", "q", "icon", "cls", "sub", "ilvl", "req", "minp",
                   "mkt", "med", "qty", "n", "chg24", "inv", "sold_per_day", "sale_rate", "avg_sale"],
        "rows": [[12359, "", "", "Thorium Bar", 1, "inv_ingot_07", 7, 7, 50, 0, 1600, 1613, 1620,
                  6105, 163, -1.2, 0, 1812.0, 0.8, 1746],
                 [12405, "123", "of the Bear", "Thorium Armor", 2, "", 4, 4, 50, 45, 1, 1, 1, 1, 1,
                  0, 5, 9.0, 0.1, 1]]},
    "/history?region=us&house=113": {
        "res": "1d", "days": [1796947200 + 86400 * i for i in range(8)],
        "fields": ["minp", "mkt", "med", "qty"],
        "items": {"12359": [None, [1500, 1517, 1552, 12077], [1570, 1574, 1575, 3548],
                            [1600, 1698, 1797, 9248], [1700, 1712, 1721, 6197],
                            [1893, 1894, 1898, 6363], [1640, 1646, 1791, 3790],
                            [1600, 1613, 1620, 6105]]}},
}


class UmbralTests(unittest.TestCase):
    def test_umbral_history_and_tsm(self):
        from fl import umbral
        client = umbral.UmbralClient("us", opener=lambda url: UMBRAL[url.split("/v1", 1)[1]])
        self.assertEqual(client.find_house(113)["set"], "A")
        items = client.house_items("A", "horde")
        self.assertEqual(items[12359]["sold_per_day"], 1812.0)
        self.assertNotIn(12405, items)  # variant rows are skipped
        settings = store.load_settings()
        settings.update(house_id=113, use_umbral=True)
        data = store.update_umbral(settings, {12359, 12405}, progress=lambda m: None,
                                   client=client, force=True)
        self.assertEqual(data["tsm"]["12359"]["avg_sale"], 1746)
        week = data["week"]["12359"]
        self.assertEqual(week["days"], 7)
        self.assertEqual((week["low"], week["high"]), (1517, 1894))
        self.assertEqual(data["label"], "PvP horde")

    def test_umbral_due_and_failure_recorded(self):
        from fl import umbral
        store._save("umbral.json", {"ts": None, "house": None, "tsm": {}, "week": {}})
        settings = store.load_settings()
        settings.update(house_id=113, use_umbral=False)
        self.assertFalse(store.umbral_due(settings))  # switched off
        settings["use_umbral"] = True
        self.assertTrue(store.umbral_due(settings))  # on, but nothing loaded yet

        def down(url):
            raise umbral.UmbralError("Couldn't reach Umbral Market: timed out")
        with self.assertRaises(umbral.UmbralError):
            store.update_umbral(settings, {12359}, progress=lambda m: None,
                                client=umbral.UmbralClient("us", opener=down))
        saved = store.load_umbral()
        self.assertIn("timed out", saved["error"])
        self.assertEqual(saved["error_house"], 113)
        self.assertFalse(store.umbral_due(settings))  # waits before retrying
        self.assertTrue(store.umbral_due(settings, now=saved["error_ts"] + store.UMBRAL_RETRY))

        ok = umbral.UmbralClient("us", opener=lambda url: UMBRAL[url.split("/v1", 1)[1]])
        data = store.update_umbral(settings, {12359}, progress=lambda m: None, client=ok)
        self.assertNotIn("error", data)  # a good fetch clears the error
        self.assertFalse(store.umbral_due(settings))  # fresh for the next 55 minutes
        self.assertTrue(store.umbral_due(settings, now=data["ts"] + store.UMBRAL_EVERY))


class UpdaterTests(unittest.TestCase):
    def _zip(self, version, extra=None):
        import io, zipfile
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("owner-repo-abc123/forgeledger.py", "# app")
            z.writestr("owner-repo-abc123/VERSION", version)
            z.writestr("owner-repo-abc123/fl/engine.py", "# engine")
            z.writestr("owner-repo-abc123/../evil.py", "x")
            for k, v in (extra or {}).items():
                z.writestr("owner-repo-abc123/" + k, v)
        return buf.getvalue()

    def test_install_zip_over_existing(self):
        from fl import updater
        with tempfile.TemporaryDirectory() as d:
            target = Path(d)
            (target / "keep.txt").write_text("mine")
            (target / "fl").mkdir()
            (target / "fl" / "engine.py").write_text("# old")
            data = self._zip("1.3.0")
            self.assertEqual(updater.zip_version(data), "1.3.0")
            updater.install_zip(data, target)
            self.assertEqual((target / "fl" / "engine.py").read_text(), "# engine")
            self.assertEqual((target / "VERSION").read_text(), "1.3.0")
            self.assertEqual((target / "keep.txt").read_text(), "mine")
            self.assertFalse((target.parent / "evil.py").exists())

    def test_rejects_wrong_zip(self):
        import io, zipfile
        from fl import updater
        buf = io.BytesIO()
        with zipfile.ZipFile(buf, "w") as z:
            z.writestr("something/else.txt", "x")
        with self.assertRaises(ValueError):
            updater.install_zip(buf.getvalue(), Path(tempfile.mkdtemp()))

    def test_versions(self):
        from fl import updater
        self.assertTrue(updater.is_newer("1.10.0", "1.9.3"))
        self.assertFalse(updater.is_newer("1.2.0", "1.2.0"))


class ParserTests(unittest.TestCase):
    def test_skips_navigation_lists(self):
        recs = seemeta.parse_page(fake_seemeta("blacksmithing"), "Blacksmithing")
        self.assertEqual([r["item_id"] for r in recs], [6217, 279944, 3487, 250620, 12405])
        wheel = recs[1]
        self.assertEqual((wheel["required_skill"], wheel["required_estimated"]), (20, True))
        self.assertIsNone(wheel["plan_item_id"])
        boots = recs[3]
        self.assertEqual((boots["required_skill"], boots["plan_item_id"]), (35, 251332))
        self.assertEqual(boots["plan_name"], "Plans: Gemmed Copper Boots")
        self.assertEqual(recs[4]["plan_item_id"], 12682)
        self.assertEqual(wheel["name"], "Sharpening Wheel")
        self.assertTrue(wheel["new_in_forever"])


# Two rows copied (trimmed) from zephras.com/forever/enUS/profession/164/ and /333/.
ZEPHRAS_LEVEL_ROWS = (
    '<tr data-category="mail-belts" data-src="trainer" data-low="70" data-high="110"><td>'
    '<a class="link has-tip" href="/forever/enUS/spell/2661/">Copper Chain Belt<span class="tip"'
    ' aria-hidden="true"><span class="tip-pair"><span>8 sec cast</span><span></span></span>'
    '</span></a></td><td><a class="loot-item has-tip" href="/forever/enUS/item/2851/"><span '
    'class="q2">Copper Chain Belt</span></a></td><td><span class="reagents"><a href="/forever/'
    'enUS/item/2840/" class="reagent has-tip"><span class="reagent-count" aria-hidden="true">6'
    '</span><span class="visually-hidden">Copper Bar \u00d76</span></a></span></td><td><span '
    'class="skill-steps"><span class="skill-orange is-classic"><span class="visually-hidden">'
    'orange </span>30<span class="visually-hidden"> (Classic-based)</span></span><span class='
    '"skill-yellow"><span class="visually-hidden">yellow </span>70</span><span class="skill-'
    'green"><span class="visually-hidden">green </span>90</span><span class="skill-gray"><span'
    ' class="visually-hidden">gray </span>110</span></span></td><td><span>Trainer</span><span '
    'class="cell-sub"> Ug&#39;thok</span></td><td>Belts</td></tr>'
    '<tr data-category="bracer-enchants" data-src="with-the-skill" data-low="20"><td><a class='
    '"link has-tip" href="/forever/enUS/spell/7418/">Enchant Bracer - Inferior Stamina</a></td>'
    '<td>-</td><td><span class="reagents"><a href="/forever/enUS/item/247786/" class="reagent '
    'has-tip"><span class="visually-hidden">Mote of Magic</span></a></span></td><td><span class='
    '"skill-steps"><span class="skill-yellow"><span class="visually-hidden">yellow </span>20'
    '</span><span class="skill-green"><span class="visually-hidden">green </span>22</span><span'
    ' class="skill-gray"><span class="visually-hidden">gray </span>25</span></span></td><td>'
    '<span>With the skill</span></td><td>Bracer Enchants</td></tr>'
    '<tr data-category="mail-boots" data-src="not-recorded-yet"><td><a class="loot-item has-tip"'
    ' href="/forever/enUS/item/251332/"><span class="q3">Plans: Gemmed Copper Boots</span></a>'
    '</td><td><a class="loot-item has-tip" href="/forever/enUS/item/250620/">Gemmed Copper Boots'
    '</a></td><td><span class="reagents"><a href="/forever/enUS/item/2840/" class="reagent has-'
    'tip"><span class="reagent-count" aria-hidden="true">2</span><span class="visually-hidden">'
    'Copper Bar \u00d72</span></a></span></td><td><span class="skill-steps"><span class="skill-'
    'orange"><span class="visually-hidden">orange </span>35</span><span class="skill-yellow">'
    '<span class="visually-hidden">yellow </span>40</span><span class="skill-green"><span class='
    '"visually-hidden">green </span>40</span><span class="skill-gray"><span class="visually-'
    'hidden">gray </span>40</span></span></td><td>-</td><td>Boots</td></tr>')

# Lines copied from What's Training's Crafting/Recipes/Camelot/Blacksmithing.lua
WT_LUA = """local _, ns = ...
ns.Recipes = ns.Recipes or {}
ns.Recipes[164] = {
    { spell = 2661, skill = 30, creates = 2851, source = { "trainer" }, cost = 100 },
    { spell = 3100, skill = 50, rank = "Journeyman", source = { "trainer" }, cost = 500, level = 10 },
    { spell = 3321, skill = 30, creates = 3471, teach = 3609, source = { "drop", "quest", "fishing", "pickpocket" }, bound = false, questFaction = "Alliance" },
    { spell = 1252229, skill = 35, creates = 250620, teach = 251332, source = { "trainer" }, cost = 100, bound = true },
}
"""


class LevelingTests(unittest.TestCase):
    def test_parse_rows(self):
        from fl import zephras
        rows = zephras.parse_leveling(ZEPHRAS_LEVEL_ROWS)
        belt, enchant, boots = rows
        self.assertEqual((belt["spell"], belt["item"], belt["yellow"],
                          belt["green"], belt["gray"]), (2661, 2851, 70, 90, 110))
        self.assertIsNone(belt["orange"])                    # "30 (Classic-based)": not Forever's
        self.assertEqual(belt["reagents"], [[2840, 6, "Copper Bar"]])
        self.assertEqual(belt["cast"], 8.0)
        self.assertIsNone(enchant["item"])  # enchants make no item
        self.assertIsNone(enchant["orange"])
        self.assertEqual(enchant["reagents"], [[247786, 1, "Mote of Magic"]])
        self.assertEqual((boots["plan"], boots["name"], boots["spell"]),
                         (251332, "Gemmed Copper Boots", None))

    def test_whatstraining(self):
        from fl import whatstraining
        spells = whatstraining.parse_file(WT_LUA)
        self.assertEqual(spells[2661]["cost"], 100)
        self.assertEqual(spells[2661]["profession"], 164)
        self.assertEqual(spells[3321]["faction"], "Alliance")
        self.assertTrue(spells[1252229]["bound"])
        self.assertEqual(spells[3100]["rank"], "Journeyman")

    def test_chance_and_route(self):
        self.assertEqual(engine.skillup_chance(60, 70, 110), 1.0)
        self.assertAlmostEqual(engine.skillup_chance(90, 70, 110), 0.5)
        self.assertEqual(engine.skillup_chance(110, 70, 110), 0.0)
        recs = [{"key": "a", "learn_at": 1, "orange": None, "yellow": 10, "gray": 30, "each": 10,
                 "learn": 0},
                {"key": "b", "orange": 20, "yellow": 40, "gray": 60, "each": 30, "learn": 100},
                {"key": "c", "orange": 25, "yellow": 45, "gray": 65, "each": 25, "learn": 5000}]
        r = engine.level_route(recs, 1, 60)
        self.assertEqual([(s["rec"]["key"], s["from"], s["to"]) for s in r["steps"]],
                         [("a", 1, 24), ("b", 24, 60)])
        # 1-9 orange (9 crafts), 10-23 at 20/(30-s); then 16 orange crafts of b + 20*H(20)
        h = lambda n: sum(1 / k for k in range(1, n + 1))
        self.assertAlmostEqual(r["steps"][0]["crafts"], 9 + 20 * (h(20) - h(6)))
        self.assertAlmostEqual(r["steps"][1]["crafts"], 16 + 20 * h(20))
        self.assertIsNone(r["stuck_at"])
        self.assertEqual(engine.level_route(recs, 1, 70)["stuck_at"], 65)

    def test_working_overtime(self):
        # 4% more a point, multiplying the chance (used while craftlog says the talent works)
        self.assertAlmostEqual(engine.skillup_chance(76, 70, 100, 0), 0.8)
        self.assertAlmostEqual(engine.skillup_chance(76, 70, 100, 5), 0.96)
        self.assertEqual(engine.skillup_chance(74, 70, 100, 5), 1.0)
        self.assertEqual(engine.skillup_chance(110, 70, 110, 5), 0.0)
        recs = [{"key": "a", "learn_at": 1, "orange": None, "yellow": 10, "gray": 30, "each": 10,
                 "learn": 0}]
        plain = engine.level_route(recs, 1, 25)
        ot = engine.level_route(recs, 1, 25, overtime=5)
        self.assertAlmostEqual(ot["crafts"], 9 + sum(1 / min(1, 1.2 * (30 - s) / 20) for s in range(10, 25)))
        self.assertAlmostEqual(plain["crafts"], 9 + sum(1 / ((30 - s) / 20) for s in range(10, 25)))

    def test_spares(self):
        """The average plus half the usual swing, checked against simulated luck; none on orange steps."""
        import random
        from fl import leveling
        rec = {"yellow": 10, "gray": 50}
        st = {"rec": rec, "from": 10, "to": 30, "crafts": sum(40 / (50 - s) for s in range(10, 30))}
        extra = leveling.spare(st)
        rnd, tries = random.Random(4), []
        for _ in range(4000):
            n = 0
            for s in range(10, 30):
                n += 1
                while rnd.random() >= engine.skillup_chance(s, 10, 50):
                    n += 1
            tries.append(n)
        self.assertAlmostEqual(sum(tries) / 4000, st["crafts"], delta=0.2)       # the average is right
        buy = math.ceil(st["crafts"]) + extra
        self.assertGreater(extra, 0)
        self.assertTrue(0.65 < sum(t <= buy for t in tries) / 4000 < 0.85)
        self.assertLessEqual(leveling.spare({**st, "crafts": sum(1 / engine.skillup_chance(s, 10, 50, 5)
                                                                 for s in range(10, 30))}, 5), extra)
        self.assertEqual(leveling.spare({"rec": rec, "from": 1, "to": 10, "crafts": 9.0}), 0)

    def test_ranks_needed(self):
        from fl import leveling
        ranks = [{"rank": "Journeyman", "at": 50, "cap": 150, "cost": 500},
                 {"rank": "Expert", "at": 125, "cap": 225, "cost": 5000},
                 {"rank": "Artisan", "at": 200, "cap": 300, "cost": 50000}]
        self.assertEqual([r["rank"] for r in leveling.ranks_needed(ranks, 1, 300)],
                         ["Journeyman", "Expert", "Artisan"])
        self.assertEqual([r["rank"] for r in leveling.ranks_needed(ranks, 150, 300)],
                         ["Expert", "Artisan"])
        self.assertEqual(leveling.ranks_needed(ranks, 100, 140), [])

    def test_candidates(self):
        from fl import leveling, whatstraining, zephras
        rows = zephras.parse_leveling(ZEPHRAS_LEVEL_ROWS)
        spells = whatstraining.parse_file(WT_LUA)
        wt = {"spells": spells, "by_teach": {e["teach"]: dict(e, spell=s) for s, e in
                                             spells.items() if e["teach"]}}
        prices = {2840: {"market": 50}, 247786: {"market": 7}}
        pricer = engine.Pricer(prices, {}, {}, "market")
        recs, skipped = leveling.candidates("Blacksmithing", rows, wt, pricer, {}, prices,
                                            set(), set())
        by = {r["name"]: r for r in recs}
        self.assertEqual(by["Copper Chain Belt"]["learn"], 100)  # trainer fee from the addon
        self.assertEqual(by["Copper Chain Belt"]["each"], 300)
        self.assertEqual(by["Enchant Bracer - Inferior Stamina"]["learn"], 0)
        self.assertEqual(by["Gemmed Copper Boots"]["how"], "Trainer")  # bound plan, trainer
        self.assertEqual(by["Gemmed Copper Boots"]["learn_at"], 35)
        recs, _ = leveling.candidates("Blacksmithing", rows, wt, pricer, {}, prices, {2851},
                                      set())
        self.assertEqual({r["name"]: r["how"] for r in recs}["Copper Chain Belt"], "Known")


class GatheringTests(unittest.TestCase):
    NAMES = {2770: "Copper Ore", 2840: "Copper Bar", 2775: "Silver Ore", 2842: "Silver Bar",
             3575: "Iron Bar", 3857: "Coal", 3859: "Steel Bar", 783: "Light Hide",
             4289: "Salt", 4231: "Cured Light Hide", 2318: "Light Leather",
             2319: "Medium Leather", 2309: "Handstitched Leather Boots", 279960: "Lodestone",
             2835: "Rough Stone", 12365: "Dense Stone", 12644: "Dense Sharpening Stone",
             3470: "Rough Grinding Stone", 2862: "Rough Sharpening Stone",
             3478: "Coarse Grinding Stone", 2836: "Coarse Stone"}
    RECIPES = [
        {"profession": "Mining", "item_id": 2840, "reagents": [[2770, 1]], "qty": 1,
         "required_skill": 1},
        {"profession": "Mining", "item_id": 2842, "reagents": [[2775, 1]], "qty": 1,
         "required_skill": 100},
        {"profession": "Mining", "item_id": 3859, "reagents": [[3575, 1], [3857, 1]], "qty": 1,
         "required_skill": 165},
        {"profession": "Mining", "item_id": 279960, "reagents": [[2835, 1], [2840, 1]],
         "qty": 1, "required_skill": 20},
        {"profession": "Leatherworking", "item_id": 4231, "reagents": [[783, 1], [4289, 1]],
         "qty": 1, "required_skill": 50},
        {"profession": "Leatherworking", "item_id": 2319, "reagents": [[2318, 4]], "qty": 1,
         "required_skill": 75},
        {"profession": "Leatherworking", "item_id": 2309, "reagents": [[2318, 2]], "qty": 1,
         "required_skill": 1},
        {"profession": "Blacksmithing", "item_id": 12644, "reagents": [[12365, 1]], "qty": 1,
         "required_skill": 230},
        {"profession": "Blacksmithing", "item_id": 3470, "reagents": [[2835, 2]], "qty": 1,
         "required_skill": 45},
        # made from a crafted stone, not a mined one
        {"profession": "Blacksmithing", "item_id": 2862, "reagents": [[3470, 1]], "qty": 1,
         "required_skill": 1},
    ]

    def test_which_recipes(self):
        from fl import gathering
        crafted = {r["item_id"] for r in self.RECIPES}
        got = {r["item_id"]: gathering.is_refining(r, self.NAMES.get, crafted)
               for r in self.RECIPES}
        self.assertEqual(got, {2840: "Mining", 2842: "Mining", 3859: "Mining", 279960: None,
                               4231: "Skinning", 2319: "Skinning", 2309: None,
                               12644: "Mining", 3470: "Mining", 2862: None})

    def test_compare(self):
        from fl import gathering
        prices = {2770: {"recent": 200}, 2840: {"recent": 300}, 2775: {"recent": 1000},
                  2842: {"recent": 500}, 3575: {"recent": 300}, 3857: {"recent": 900},
                  3859: {"recent": 2000}, 783: {"recent": 100}, 4231: {"recent": 200},
                  2318: {"recent": 50}, 2319: {"recent": 150}}
        rows = gathering.compare(self.RECIPES, prices, {4289: 50, 3857: 500}, self.NAMES.get,
                                 sale_rates={i: 1.0 for i in prices},
                                 skills={"Mining": 120, "Leatherworking": 0})
        by = {r["recipe"]["item_id"]: r for r in rows}
        self.assertAlmostEqual(by[2840]["gain"], (300 - 200) * 0.95)
        self.assertLess(by[2842]["gain"], 0)  # silver ore sells for more than the bar
        steel = by[3859]
        self.assertEqual(steel["bought"], 500)  # coal: vendor 5s beats the AH's 9s
        self.assertAlmostEqual(steel["gain"], 2000 * 0.95 - 300 * 0.95 - 500)
        self.assertFalse(steel["can"])  # Mining 120 < 165
        self.assertTrue(by[2840]["can"])
        self.assertAlmostEqual(by[4231]["gain"], 200 * 0.95 - 100 * 0.95 - 50)
        self.assertAlmostEqual(by[2319]["per_raw"], (150 - 200) * 0.95 / 4)
        self.assertNotIn(2309, by)
        # lost deposits: same formula as the Crafts tab (engine.evaluate)
        rows = gathering.compare(self.RECIPES[:1], {2770: {"recent": 200}, 2840: {"recent": 300}},
                                 {}, self.NAMES.get, vendor_sell={2770: 10, 2840: 40},
                                 sale_rates={2770: 0.5, 2840: 0.25})
        full = {i: {"recent": v, "market": v, "qty": 1, "listings": 1}
                for i, v in ((2770, 200), (2840, 300))}
        ev = engine.evaluate(self.RECIPES[:1], full,
                             {}, price_field="recent", vendor_sell={2840: 40},
                             sale_rates={2840: 0.25})[0]
        self.assertAlmostEqual(rows[0]["out_loss"], ev["deposit_loss"])
        self.assertAlmostEqual(rows[0]["out_net"], ev["revenue"] - ev["deposit_loss"])
        self.assertAlmostEqual(rows[0]["parts"][0]["dep_loss"],
                               engine.deposit_loss(engine.deposit(10), 0.5))

    def test_liquidity(self):
        from fl import gathering
        row = {"recipe": {"item_id": 3470}, "qty": 1,
               "parts": [{"id": 2835, "n": 2, "kind": "raw"}]}
        # 100 stone a day = 50 crafts' worth; 25 grinding stones a day: half as liquid
        lq = gathering.liquidity(row, {2835: 100, 3470: 25}.get)
        self.assertAlmostEqual(lq["ratio"], 0.5)
        steel = {"recipe": {"item_id": 3859}, "qty": 1,
                 "parts": [{"id": 3575, "n": 1, "kind": "raw"},
                           {"id": 3857, "n": 1, "kind": "buy"}]}
        self.assertAlmostEqual(gathering.liquidity(steel, {3575: 10, 3859: 30}.get)["ratio"], 3)
        self.assertIsNone(gathering.liquidity(steel, {3575: 10}.get)["ratio"])
        bronze = {"recipe": {"item_id": 2841}, "qty": 2,
                  "parts": [{"id": 2840, "n": 1, "kind": "raw"},
                            {"id": 3576, "n": 1, "kind": "raw"}]}
        # slowest input (tin, 20/day) against 40 bronze a day = 20 crafts' worth
        self.assertAlmostEqual(
            gathering.liquidity(bronze, {2840: 90, 3576: 20, 2841: 40}.get)["ratio"], 1)


class AddonLua(unittest.TestCase):
    """The addon's files compile in a real Lua 5.1 engine (OBS Studio's lua51.dll, where it's installed)."""
    DLL = r"C:\Program Files\obs-studio\bin\64bit\lua51.dll"

    @unittest.skipUnless(os.path.exists(DLL), "no Lua engine on this PC")
    def test_compiles(self):
        import ctypes as c
        from pathlib import Path
        lua = c.CDLL(self.DLL)
        lua.luaL_newstate.restype = c.c_void_p
        lua.luaL_loadbuffer.argtypes = [c.c_void_p, c.c_char_p, c.c_size_t, c.c_char_p]
        lua.lua_tolstring.argtypes = [c.c_void_p, c.c_int, c.c_void_p]
        lua.lua_tolstring.restype = c.c_char_p
        lua.lua_settop.argtypes = [c.c_void_p, c.c_int]
        lua.lua_close.argtypes = [c.c_void_p]
        state = lua.luaL_newstate()
        files = sorted((Path(__file__).parent.parent / "addon" / "ForgeLedger").glob("*.lua"))
        self.assertTrue(files)
        for f in files:
            code = f.read_bytes()
            bad = lua.luaL_loadbuffer(state, code, len(code), ("@" + f.name).encode())
            self.assertEqual(bad, 0, lua.lua_tolstring(state, -1, None) if bad else "")
            lua.lua_settop(state, 0)
        lua.lua_close(state)


if __name__ == "__main__":
    unittest.main()


class AddonTests(unittest.TestCase):
    """The in-game addon's saved scans: reading WoW's Lua file, folding scans into prices, and
    deleting them from the game folder. wow_dirs is faked so no test can touch a real install."""

    def setUp(self):
        from fl import addon
        self.addon = addon
        self.wow = Path(tempfile.mkdtemp())
        (self.wow / "Interface" / "AddOns" / "ForgeLedger").mkdir(parents=True)
        self.sv = self.wow / "WTF" / "Account" / "123#1" / "SavedVariables" / "ForgeLedger.lua"
        self.sv.parent.mkdir(parents=True)
        self._real = addon.wow_dirs
        addon.wow_dirs = lambda settings=None: [self.wow]
        store._save("addon.json", {"collected": 0, "scans": []})
        # an API price list of 60 items for the same-house check
        self.api = {str(1000 + i): {"min": 100 + i, "market": 100 + i, "qty": 5, "listings": 1}
                    for i in range(60)}
        store._save("prices.json", {"updated": time.time() - 3600, "house_id": 113,
                                    "items": dict(self.api), "history": {}})

    def tearDown(self):
        self.addon.wow_dirs = self._real

    def lua(self, scans):
        out = ["\nForgeLedgerDB = {", '["v"] = 1,', '["scans"] = {']
        for s in scans:
            out.append("{")
            for k in ("t", "n", "read"):
                out.append(f'["{k}"] = {s[k]},')
            out.append(f'["realm"] = "Valka",\n["faction"] = "{s["faction"]}",\n["items"] = {{')
            for iid, text in s["items"].items():
                out.append(f'[{iid}] = "{text}",')
            out.append("},\n}, -- [1]")
        out.append("},\n}\n")
        return "\n".join(out)

    def scan(self, t, faction="Horde", scale=1.0):
        items = {int(k): f"{round(v['market'] * scale)}:3:2,{round(v['market'] * scale) + 50}:2:1"
                 for k, v in self.api.items()}
        return {"t": t, "n": 180, "read": 180, "faction": faction, "items": items}

    def write(self, scans):
        self.sv.write_text(self.lua(scans), "utf-8")
        Path(str(self.sv) + ".bak").write_text("old", "utf-8")
        old = time.time() - 30
        os.utime(self.sv, (old, old))

    def test_parse_saved(self):
        text = ('ForgeLedgerDB = {\n["a"] = "x\\"y\\\\z\\n",\n["n"] = -1.5,\n["t"] = {\n1, -- [1]\n'
                '2, -- [2]\n},\n["e"] = {\n},\n["b"] = true,\n}\nOther = nil\n')
        got = self.addon.parse_saved(text)
        self.assertEqual(got["ForgeLedgerDB"], {"a": 'x"y\\z\n', "n": -1.5, "t": [1, 2], "e": {},
                                                "b": True})
        self.assertIsNone(got["Other"])
        with self.assertRaises(self.addon.LuaError):
            self.addon.parse_saved('X = {\n["a"] = 1,\n')  # cut off mid-write

    def test_ladder_matches_aggregate(self):
        listings = [(5, 100, 10), (5, 100, 10), (5, 120, 1), (6, 7, 200)]
        ladder = {5: "100:20:2,120:1:1", 6: "7:200:1"}
        self.assertEqual(engine.aggregate(self.addon.scan_listings({"items": ladder})),
                         engine.aggregate(listings))

    def test_collect_takes_scans_and_deletes_them(self):
        now = int(time.time()) - 60
        self.write([self.scan(now - 100, "Alliance"), self.scan(now)])
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual(got["scans"], 1)
        self.assertTrue(any("Alliance" in s for s in got["skipped"]))
        self.assertFalse(self.sv.exists())
        self.assertFalse(Path(str(self.sv) + ".bak").exists())
        prices = store.load_prices()
        self.assertEqual(prices["source"], "addon")
        self.assertEqual(prices["updated"], now)
        self.assertEqual(prices["items"]["1000"]["listings"], 3)
        self.assertEqual(prices["items"]["1000"]["qty"], 5)
        collected = (self.wow / "Interface" / "AddOns" / "ForgeLedger" / "Collected.lua").read_text()
        self.assertIn(f"ForgeLedgerCollected = {now}", collected)
        # the game writes the same scans again at logout: they're dropped, the file deleted again
        self.write([self.scan(now)])
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual((got["scans"], got["files"]), (0, 1))
        self.assertFalse(self.sv.exists())

    def test_neutral_scans_are_recorded_apart(self):
        # a read at a neutral auction house (labelled "Neutral" since 1.43.0) never becomes your prices; since
        # 1.44.0 it goes to prices_neutral.json instead
        now = int(time.time()) - 60
        self.write([self.scan(now, "Neutral", scale=1.6)])
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual((got["scans"], got["neutral"]), (0, 1))
        self.assertNotEqual(store.load_prices().get("source"), "addon")
        n = store.load_neutral()
        self.assertEqual(n["updated"], now)
        self.assertEqual(n["items"]["1000"]["min"], 160)
        self.assertEqual(n["daily"]["1000"], [[now // 86400 * 86400, 160, 160, 5]])

    def test_collect_takes_farm_sessions(self):
        from fl import grind
        now = int(time.time()) - 60
        text = self.lua([]).replace('["scans"] = {\n},', '["scans"] = {\n},\n["farm"] = {\n{\n'
            f'["t0"] = {now - 3600},\n["t1"] = {now},\n["dur"] = 3600,\n["char"] = "Orc Strange",\n'
            '["cash"] = 5000,\n["mobs"] = 40,\n["n"] = 12,\n["loot"] = {\n[12345] = "10:20000:50:15:0:1",\n},\n'
            '["names"] = {\n[12345] = "Winterfall E\'ko",\n},\n["kills"] = {\n["Winterfall Shaman"] = 20,\n'
            '["Winterfall Ursa"] = 20,\n},\n["subs"] = {\n["Winterfall Village"] = 50,\n},\n'
            '["zones"] = {\n["Winterspring"] = 52,\n},\n},\n},')
        self.sv.write_text(text, "utf-8")
        old = time.time() - 30
        os.utime(self.sv, (old, old))
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual(got["sessions"], 1)
        s = grind.load()["sessions"][0]
        self.assertEqual(s["loot"]["12345"]["name"], "Winterfall E'ko")
        self.assertEqual(grind.classify(s)["spot"], "Winterfall Village")

    def test_collect_keeps_mined_veins(self):
        from fl import veins
        now = int(time.time()) - 60
        row = f"{now - 9}:{{}}:1428:0.46300:0.40300:1798505442:175404:00004A1B2C:Rich Thorium Vein"
        for last, n in ((now - 5, 1), (now, 0), (now, 0)):   # written again, then with a later swing: still one vein
            text = self.lua([]).replace('["scans"] = {\n},',
                                        '["scans"] = {\n},\n["veins"] = {\n"' + row.format(last) + '", -- [1]\n"bad",\n},')
            self.assertIn('"veins"', text)
            self.sv.write_text(text, "utf-8")
            old = time.time() - 30
            os.utime(self.sv, (old, old))
            self.assertEqual(self.addon.collect({"faction": "Horde"}, progress=lambda m: None)["veins"], n)
        v, = veins.load()
        self.assertEqual((v["first"], v["last"], v["layer"], v["name"]),
                         (now - 9, now, "1798505442", "Rich Thorium Vein"))
        self.assertIn(f"= {now}", (self.wow / "Interface" / "AddOns" / "ForgeLedger" / "Collected.lua").read_text())

    def test_collect_takes_recorded_crafts(self):
        now = int(time.time()) - 60
        text = self.lua([]) + ""
        text = text.replace('["scans"] = {\n},', '["scans"] = {\n},\n["crafts"] = {\n'
                            f'"{now - 5}:3918:202:30:31:1:5", -- [1]\n"{now}:3918:202:31:31:2:5",'
                            ' -- [2]\n"bad",\n},')
        self.assertIn('"crafts"', text)
        self.sv.write_text(text, "utf-8")
        old = time.time() - 30
        os.utime(self.sv, (old, old))
        store._save(self.addon.CRAFTS, [])
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual(got["crafts"], 2)
        self.assertFalse(self.sv.exists())
        crafts = store._load(self.addon.CRAFTS, [])
        self.assertEqual([(c["before"], c["after"], c["difficulty"], c["overtime"]) for c in crafts],
                         [(30, 31, 1, 5), (31, 31, 2, 5)])
        collected = (self.wow / "Interface" / "AddOns" / "ForgeLedger" / "Collected.lua").read_text()
        self.assertIn(f"ForgeLedgerCollected = {now}", collected)
        # written again by the game at logout: not counted twice
        self.sv.write_text(text, "utf-8")
        os.utime(self.sv, (old, old))
        self.assertEqual(self.addon.collect({"faction": "Horde"}, progress=lambda m: None)["crafts"], 0)
        self.assertEqual(len(store._load(self.addon.CRAFTS, [])), 2)

    def test_collect_keeps_the_ledger(self):
        # the tooltips' ledger lives in the same saved file as the scans: only the scans go
        now = int(time.time()) - 60
        ledger = ('ForgeLedgerAccount = {\n["v"] = 1,\n["buys"] = {\n"2842:29:694:1797600000:Auction:Orc", '
                  '-- [1]\n},\n["chars"] = {\n["Orc-91"] = {\n["bags"] = {\n[2842] = 29,\n},\n},\n},\n}\n')
        self.sv.write_text(self.lua([self.scan(now)]) + ledger, "utf-8")
        old = time.time() - 30
        os.utime(self.sv, (old, old))
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual((got["scans"], got["files"]), (1, 1))
        self.assertTrue(self.sv.exists())
        left = self.addon.parse_saved(self.sv.read_text("utf-8"))
        self.assertNotIn("ForgeLedgerDB", left)
        self.assertEqual(left["ForgeLedgerAccount"]["buys"], ["2842:29:694:1797600000:Auction:Orc"])
        self.assertEqual(left["ForgeLedgerAccount"]["chars"]["Orc-91"]["bags"], {2842: 29})
        from fl import ledger as ledger_mod
        self.assertEqual(ledger_mod.load()["buys"], ["2842:29:694:1797600000:Auction:Orc"])
        # the rewritten file isn't read again every poll; once the game writes it, it is
        time.sleep(0.01)
        self.assertEqual(self.addon.pending({}), [])
        self.sv.write_text(self.lua([self.scan(now + 30)]) + ledger, "utf-8")
        os.utime(self.sv, (old + 5, old + 5))
        self.assertEqual(self.addon.pending({}), [self.sv])

    def test_other_house_is_refused(self):
        self.write([self.scan(int(time.time()) - 60, scale=3.0)])
        got = self.addon.collect({"faction": "Horde"}, progress=lambda m: None)
        self.assertEqual(got["scans"], 0)
        self.assertIn("don't match", got["skipped"][0])
        self.assertNotEqual(store.load_prices().get("source"), "addon")

    def test_file_being_written_is_left_alone(self):
        self.sv.write_text("ForgeLedgerDB = {\n", "utf-8")
        self.assertEqual(self.addon.collect({}, progress=lambda m: None)["files"], 0)  # too new
        old = time.time() - 30
        os.utime(self.sv, (old, old))
        got = self.addon.collect({}, progress=lambda m: None)
        self.assertEqual(got["files"], 0)
        self.assertTrue(self.sv.exists())

    def test_install_keeps_collected_note(self):
        src = Path(tempfile.mkdtemp())
        (src / "ForgeLedger.lua").write_text("-- v2", "utf-8")
        (src / "Collected.lua").write_text("ForgeLedgerCollected = 0", "utf-8")
        dest = self.wow / "Interface" / "AddOns" / "ForgeLedger"
        (dest / "Collected.lua").write_text("ForgeLedgerCollected = 99", "utf-8")
        self.addon.install({}, source=src)
        self.assertEqual((dest / "ForgeLedger.lua").read_text(), "-- v2")
        self.assertEqual((dest / "Collected.lua").read_text(), "ForgeLedgerCollected = 99")


class AddonCraftsTests(unittest.TestCase):
    def test_crafts_lua_round_trip(self):
        from fl import addon
        rows = [{"name": 'Rough "Blasting" Powder', "line": 202, "item": 4357, "qty": 1, "req": 1,
                 "cost": 312.4, "sell": 800, "profit": 410.25, "margin": 1.31, "gph": 12000,
                 "make": 24, "pday": 2000.5, "sold": 9.75, "hours": 2.46, "startup": None,
                 "breakeven": None, "listed": 120, "known": True, "quick": True, "grind": False,
                 "plan_on_ah": False,
                 "parts": [(2835, "Rough Stone", 1, 312.4, "AH"), (3470, "Grinding Stone", 2, None,
                                                                     "no price")]},
                {"name": "Copper Tube", "line": 202, "item": 4361, "qty": 1, "req": 50,
                 "cost": None, "sell": None, "profit": -150, "margin": None, "gph": None,
                 "make": None, "pday": None, "sold": None, "hours": None, "startup": 5000,
                 "breakeven": 12.5, "listed": 0, "known": False, "quick": False, "grind": False,
                 "plan_on_ah": True, "plan": 12717, "parts": [(2840, "Copper Bar", 2, 900, "craft")]}]
        text = addon.crafts_lua(rows, 1000, 900, 0.5, 8, True)
        got = addon.parse_saved(text)["ForgeLedgerCrafts"]
        self.assertEqual((got["made"], got["prices"], got["share"], got["tradeHours"], got["umbral"]),
                         (1000, 900, 0.5, 8, True))
        a, b = got["rows"]
        self.assertEqual(a["n"], 'Rough "Blasting" Powder')
        self.assertEqual((a["L"], a["i"], a["mk"], a["k"], a["qk"]), (202, 4357, 24, 1, 1))
        self.assertAlmostEqual(a["pr"], 410.2, places=0)
        self.assertNotIn("gr", a)
        self.assertNotIn("su", a)
        self.assertEqual(a["p"], "2835:1:312:ah;3470:2:0:none")
        self.assertEqual((b["pr"], b["su"], b["be"], b["pa"]), (-150, 5000, 12.5, 1))
        self.assertNotIn("c", b)
        self.assertEqual(b["pl"], 12717)
        self.assertNotIn("pl", a)
        self.assertEqual(b["p"], "2840:2:900:craft")
        self.assertEqual(got["items"], {2835: "Rough Stone", 3470: "Grinding Stone",
                                        2840: "Copper Bar"})


class LedgerTests(unittest.TestCase):
    def test_summary(self):
        from fl import ledger
        now = 1_800_000_000
        day = 86400
        acc = {
            "sales": ["2842:10:700:%d:Auction:Hamilcar Valka" % (now - day),
                      "2842:5:600:%d:Auction:Hamilcar Valka" % (now - 40 * day),
                      "4585:3:583:%d:Vendor:Orc Strange" % (now - 2 * day)],
            "buys": ["2842:20:500:%d:Auction:Hamilcar Valka" % (now - 3 * day)],
            "income": ["%d|Money Transfer|150000|Orc Strange|Hamilcar Valka" % (now - day)],
            "expense": ["%d|Repair Bill|901|Merchant|Hamilcar Valka" % (now - day),
                        "%d|Postage|30|Orc Strange|Hamilcar Valka" % (now - day)],
            "gold": {"Hamilcar Valka": ["%d:%d" % ((now - 50 * day) // 60, 100000),
                                        "%d:%d" % ((now - 10 * day) // 60, 300000)],
                     "Orc Strange": ["%d:%d" % ((now - 5 * day) // 60, 50000)]},
            "chars": {"Hamilcar Valka": {"name": "Hamilcar Valka", "bags": {2842: 4}}},
            "names": {2842: "Silver Bar"},
        }
        data = ledger.normalize(acc)
        self.assertEqual(data["names"], {"2842": "Silver Bar"})
        self.assertEqual(data["chars"]["Hamilcar Valka"]["bags"], {"2842": 4})
        sm = ledger.summary(data, 30, now=now)
        self.assertEqual(sm["sales"], 10 * 700 + 3 * 583)        # the 40-day-old sale is out
        self.assertEqual((sm["auction_sales"], sm["vendor_sales"]), (7000, 1749))
        self.assertEqual(sm["purchases"], 20 * 500)
        self.assertEqual((sm["income"], sm["expense"]), (150000, 931))
        self.assertEqual(sm["expense_by"], {"Repair Bill": 901, "Postage": 30})
        bar = sm["items"][2842]
        self.assertEqual((bar["sold"], bar["avg_sale"], bar["avg_buy"]), (10, 700, 500))
        self.assertEqual(bar["resale"], 10 * 700 - 10 * 500)
        # gold: Hamilcar 300000 + Orc 50000 now; 30 days ago only Hamilcar's 100000
        self.assertEqual(sm["gold_now"], 350000)
        self.assertEqual(sm["gold_change"], 250000)
        self.assertEqual([v for _, v in ledger.gold_series(data["gold"])], [100000, 300000, 350000])
        everything = ledger.summary(data, None, now=now)
        self.assertEqual(everything["items"][2842]["sold"], 15)

    def test_worth(self):
        from fl import ledger
        acc = {"chars": {
            "Hamilcar Valka": {"name": "Hamilcar Valka", "bags": {2842: 4},
                               "worth": {"bags": 12000, "bagsT": 100, "bank": 50000, "bankT": 90, "x": "?"}},
            "Orc Strange": {"name": "Orc Strange", "worth": {"bags": 3000, "bagsT": 120}},
            "Old": {"name": "Old"}}}
        data = ledger.normalize(acc)
        self.assertEqual(data["chars"]["Hamilcar Valka"]["worth"],
                         {"bags": 12000, "bagsT": 100, "bank": 50000, "bankT": 90})
        w = ledger.worth(data["chars"])
        self.assertEqual((w["bags"], w["bank"], w["bagsT"], w["bankT"]), (15000, 50000, 120, 90))
        self.assertEqual(set(w["chars"]), {"Hamilcar Valka", "Orc Strange"})


class GrindTests(unittest.TestCase):
    def session(self, **kw):
        from fl import grind
        raw = {"t0": 1000, "t1": 4600, "dur": 3600, "char": "Orc Strange", "cash": 30000, "quests": 0, "mobs": 120,
               "n": 140, "loot": {5001: "60:120000:100:15:0:1", 5002: "40:40000:500:0:0:1", 2589: "40:4000:13:7:5:1",
                                  4999: "5:500:100:2:0:0"},
               "names": {5001: "Winterfall E'ko", 5002: "Winterfall Firewater", 2589: "Linen Cloth", 4999: "Gray"},
               "kills": {"Winterfall Shaman": 50, "Winterfall Ursa": 40, "Winterfall Den Watcher": 30},
               "subs": {"Winterfall Village": 200, "Frostfire Hot Springs": 20}, "zones": {"Winterspring": 220}}
        raw.update(kw)
        return grind.normalize(raw)

    def test_sources(self):
        from fl import grind
        s = self.session(kills={"Winterfall Ursa": 40}, info={5001: "100:15:0:1", 2770: "5:7:7:1"},
                         names={5001: "Winterfall E'ko", 2770: "Copper Ore"},
                         src=["mob|7440|Winterfall Ursa|20|20|5001=12=10;0=5000=20",
                              "mob|7441|Winterfall Ursa|10|10|5001=6=6",
                              "vein|1731|Copper Vein|3|7|2770=14=7", "skin|7440|Winterfall Ursa|2|2|",
                              "bogus|1|x|1|1|1=1=1", "mob|1"])
        got = {(g["k"], g["name"]): g for g in grind.sources([s], {5001: 3000, 2770: 50}.get)}
        self.assertEqual(sorted(got), [("mob", "Winterfall Ursa"), ("skin", "Winterfall Ursa"), ("vein", "Copper Vein")])
        m = got[("mob", "Winterfall Ursa")]
        self.assertEqual((m["n"], m["killed"], m["base"]), (30, 40, 40))         # the chance is out of the kills
        items = {r["id"]: r for r in m["items"]}
        self.assertEqual((items[5001]["n"], items[5001]["chance"], items[5001]["now"]), (18, 0.4, 54000))
        self.assertEqual((items[0]["now"], items[0]["money"]), (5000, True))
        v = got[("vein", "Copper Vein")]
        self.assertEqual((v["n"], v["o"], v["items"][0]["per"]), (3, 7, 2.0))
        self.assertEqual(grind.source_text(v), "3 veins, mined 7 times")
        self.assertEqual(grind.source_text(v, 3), "1 vein, mined 2.3 times")         # an average session's
        self.assertEqual([grind.count_text(*a) for a in ((1234, 1), (34, 3), (1, 3), (1000, 3))],
                         ["1,234", "11.3", "0.33", "333"])
        self.assertEqual((v["count"], round(v["each"], 2)), (3, 233.33))          # per vein, not per swing
        # within a minute of a full hour = that hour (1.75.0)
        self.assertEqual([grind.round_hour(d) for d in (3540, 3539, 3605, 3660, 3661, 7170, 10618, 45, 0)],
                         [3600, 3539, 3600, 3600, 3661, 7200, 10618, 45, 0])
        # rares and trash apart (1.71.0): by the game's or RareScanner's word, and by the share of the gold
        few = grind.sources([self.session(kills={"Big": 9, "Spy": 1, "Balgarr": 1}, info={5001: "100:15:0:1"}, names={},
                                          src=["mob|1|Big|9|9|0=9700=9", "mob|7036|Spy|1|1|0=70=1",
                                               "mob|8978|Balgarr|1|1|0=1800=1", "vein|5|Tiny Vein|1|1|0=1=1"])], {}.get)
        self.assertEqual(grind.mob_groups(few, {8978}), {"mob:Big": "main", "mob:Spy": "trash", "mob:Balgarr": "rare",
                                                         "vein:Tiny Vein": "main"})
        self.assertEqual(grind.mob_groups(few, set(), {"mob:Spy": "rare"})["mob:Spy"], "rare")
        self.assertEqual(grind.mob_groups(few, set())["mob:Balgarr"], "main")
        self.assertEqual(self.session(rares={1: 8978, 2: 8978})["rares"], [8978])
        self.assertEqual(self.session()["rares"], [])
        from fl import rares
        self.assertEqual(rares.parse("X = {\n\t[8978] = { zoneID = 1, artID = { 2 } }; --Thauris Balgarr\n"
                                     "\t[17075] = { zoneID = 0 };\n}"), {8978: "Thauris Balgarr", 17075: ""})
        self.assertEqual(rares.known([]), {})
        from fl import addon, terrain
        self.assertEqual(terrain.parse('X:AddMinimapTiles("forever", 0, "2260=204587,2324=204627")\nX:AddMinimapTiles("tbc", 1, "1=2")'),
                         {0: "2260=204587,2324=204627"})
        self.assertEqual((terrain.lua([]), terrain.stamp([])), ("", None))
        with tempfile.TemporaryDirectory() as d:
            f = Path(d) / terrain.LIST
            f.parent.mkdir(parents=True)
            f.write_text('M:AddMinimapTiles("forever", 2991, "5=6,7=8")', "utf-8")
            self.assertEqual(addon.parse_saved(terrain.lua([d]))["ForgeLedgerTerrain"], {2991: "5=6,7=8"})
        # where players saw ore in Forever (1.95.0): only "f", never "c" (Classic's places)
        from fl import orespots
        raw = """-- c = Classic spawn points; f = points players saw in WoW Forever (the Companion)
ns.gatherData = {
  kinds = {
    [31] = { n = "Mithril Deposit", p = "mine", sk = 175 },
    [32] = { n = "Dark Iron Deposit", p = "mine", sk = 230 },
    [33] = { n = "Peacebloom", p = "herb", sk = 1 },
    [34] = { n = "Small Obsidian Chunk", p = "mine", sk = 305 },
  },
  zones = {
    [1428] = { fish = 25, k = {
      [31] = { c = "9x7w", f = "2s5kdwdw", w = 6 },
      [32] = { c = "", f = "2t5l", w = 0 },
      [33] = { c = "", f = "1111", w = 0 },
    } },
    [1451] = { k = {
      [34] = { c = "dwdw", w = 0 },
    } },
  },
}
"""
        ores = orespots.parse(raw, least=1)
        self.assertEqual(ores["zones"], {1428: [[0.1, 0.2, ["Mithril Deposit", "Dark Iron Deposit"]], [0.5, 0.5, ["Mithril Deposit"]]]})
        for bad in (raw, raw.replace("f = points players saw in WoW Forever", "f = points")):
            with self.assertRaises(RuntimeError):            # far too few, or no word on what f is: the list from before stays
                orespots.parse(bad, least=1 if bad is not raw else 300)
        # EG Link (1.96.0): the released game's builds only, veins only; a build without new records isn't fetched again
        spot = lambda m, x, y: {"uiMap": m, "mapX": x, "mapY": y}
        files, asked = {
            "index.json": {"products": {"wowf": {"71619": {"npcs": {"lastCollectedOn": "2026-12-29"}}, "70205": {"loot": {}}},
                                        "wow_classic_beta": {"70009": {"npcs": {"lastCollectedOn": "2026-10-22"}}}}},
            "wowf/71619/npcs.json": {"approached": {"324": {"name": "Small Thorium Vein", "positions": [
                spot(1428, .5, .5), spot(1428, .503, .5), spot(1428, .506, .5), spot(None, .5, .5)]},
                "1": {"name": "Mailbox", "positions": [spot(1428, .1, .1)]}, "2": {"name": None, "positions": []}}}}, []

        def eg_get(url):
            asked.append(url.split("/data/")[1])
            return json.dumps(files[asked[-1]])
        eg = orespots.eg_link(None, eg_get)
        # 9 yards apart = one place, 18 = two
        self.assertEqual(eg["builds"]["71619"]["zones"], {1428: [[.5, .5, ["Small Thorium Vein"]], [.506, .5, ["Small Thorium Vein"]]]})
        self.assertEqual(orespots.eg_link(json.loads(json.dumps(eg)), eg_get)["builds"]["71619"]["on"], "2026-12-29")
        self.assertEqual(asked, ["index.json", "wowf/71619/npcs.json", "index.json"])
        # Everloot, some pages at a time, stopping at their limit
        ore = {"gatherKind": "ore", "sourceObjectName": "Iron Deposit", "mapId": 1428, "x": 30, "y": 40}
        pages = {0: [ore, {**ore, "x": None}, {**ore, "gatherKind": "herb", "x": 60}], 3: [{**ore, "x": 70}], 4: []}

        def el_get(url):
            at = int(url.rsplit("=", 1)[1])
            if at == 3 and not el_open:
                raise urllib.error.HTTPError(url, 429, "slow down", {}, None)
            return json.dumps({"records": pages[at], "next": "more" if at < 3 else None})
        el_open = []
        el = orespots.everloot(None, el_get, pause=0)
        self.assertEqual((el["at"], el["full"], el["zones"]), (3, False, {1428: [[.3, .4, ["Iron Deposit"]]]}))
        el_open = [1]
        el = orespots.everloot(json.loads(json.dumps(el)), el_get, pause=0)
        self.assertEqual((el["at"], el["full"], len(el["zones"][1428])), (0, True, 2))
        # together, as saved: one place per 12 yards whoever recorded it; one list failing keeps the others
        store._save("ores.json", {"updated": time.time(), "zones": {"1451": [[0.5, 0.5, ["Small Obsidian Chunk"]]]}})
        self.assertEqual((store.load_ores(), store.ores_due()), ({}, True))   # from before 1.95.0: had Classic's places
        now = time.time()
        store.update_ores(lambda m: None, {"ForeverDB": lambda o: ores, "EG Link": lambda o: 1 / 0,
                                           "Everloot": lambda o: {**el, "full": False}}, now)
        self.assertFalse(store.ores_due(now + 3000))
        self.assertTrue(store.ores_due(now + 3800))
        store.update_ores(lambda m: None, {"ForeverDB": lambda o: 1 / 0, "EG Link": lambda o: eg, "Everloot": lambda o: el}, now + 3800)
        self.assertFalse(store.ores_due(now + 9000))
        back = addon.parse_saved(orespots.lua(store.load_ores()))["ForgeLedgerOres"]
        self.assertEqual(back["source"], "Forever")
        self.assertEqual(back["names"], ["Dark Iron Deposit", "Iron Deposit", "Mithril Deposit", "Small Thorium Vein"])
        self.assertEqual(back["zones"][1428], "1000:2000:3,1;5000:5000:3,4;5060:5000:4;3000:4000:2;7000:4000:2")
        for credit in ("ForeverDB.net", "Efficient Games", "CC BY 4.0", "Everloot"):
            self.assertIn(credit, back["credit"])
        self.assertEqual(orespots.lua({}), "")
        store._save("ores.json", {})
        # the Farm view's order (1.69.0): by average value, by count, by name; item-only columns keep the worth order
        gs = list(got.values())
        order = lambda key, desc: [(g["k"], g["name"]) for g in grind.sort_sources(gs, key, desc)]
        mob, skin, vein = ("mob", "Winterfall Ursa"), ("skin", "Winterfall Ursa"), ("vein", "Copper Vein")
        self.assertEqual(order("each", True), [mob, vein, skin])
        self.assertEqual(order("each", False), [skin, vein, mob])
        self.assertEqual(order("n", True), [mob, vein, skin])
        self.assertEqual(order("item", False)[0], vein)
        self.assertEqual(order("chance", False), order("now", True))
        self.assertEqual([r["id"] for r in grind.sort_sources(gs, "each", False)[-1]["items"]], [0, 5001])
        # the same mob in a dungeon: no names for kills, so out of the corpses looted
        d = self.session(t0=9000, t1=9900, kills={}, src=["mob|7440||10|10|5001=5=5"], info={}, names={})
        both = [g for g in grind.sources([s, d], {}.get) if g["k"] == "mob"]
        self.assertEqual([(g["name"], g["base"]) for g in both], [("Winterfall Ursa", 50)])
        self.assertIsNone(self.session()["src"])                                  # older sessions

    def test_runs(self):
        from fl import grind
        gear = {"9001": "1:500:500:2:7:2:2", "9002": "1:900:900:4:4:3:1", "9003": "1:70:70:4:1:3", "9004": "1:5:5:2:0:0"}
        names = {2589: "Linen Cloth", 9001: "Green Sword", 9002: "Blue Plate", 9003: "Blue Robe"}
        a = self.session(dur=3600, cash=1000, loot={2589: "10:100:13:7:5:1", **gear}, names=names)
        b = self.session(t0=5000, t1=6800, dur=1800, cash=3000, loot={2589: "20:200:13:7:5:1"}, names=names)
        prices = {2589: 100, 9001: 2000}
        t = grind.runs([a, b], prices.get, 0.05, {"9003": "ON_EQUIP"})
        cols = {c["key"]: c for c in t["cols"]}
        self.assertEqual(sorted(cols), ["2589", "boe", "bop"])
        # addon says equip (9001), Blizzard says equip (9003), gray gear (9004); 9002 binds on pickup
        self.assertEqual(sorted(p["id"] for p in cols["boe"]["pieces"]), [9001, 9003, 9004])
        self.assertEqual((cols["boe"]["now"], cols["bop"]["now"]), (2000 + 70 + 5, 900))
        c = cols["2589"]
        self.assertEqual((c["n"], c["avg"], c["now"], c["net"], c["then"], c["in"]), (30, 15, 3000, 2850, 300, 2))
        self.assertEqual([r["id"] for r in t["rows"]], [b["id"], a["id"]])               # newest first
        self.assertEqual((t["rows"][0]["now"], t["rows"][0]["gph"]), (2000 + 3000, 10000))   # half an hour
        self.assertEqual(t["avg"]["dur"], 2700)
        self.assertEqual(t["avg"]["now"], (5000 + 1000 + 1000 + 2075 + 900) / 2)
        self.assertEqual(t["avg"]["cells"]["boe"], 1.5)
        self.assertIsNone(grind.runs([], prices.get)["avg"])
        # nobody knows how it binds: seen on the auction house = not soulbound
        e = {"cls": 4, "q": 3, "bind": None}
        self.assertEqual((grind.gear_column("1", e), grind.gear_column("1", e, None, True)), ("bop", "boe"))

    def test_logout_zeros_and_ingame_days(self):
        from fl import addon, ledger
        self.assertEqual(ledger.real_gold(["1:500", "2:0", "3:700", "4:0"]), ["1:500", "3:700"])
        self.assertEqual(ledger.real_gold(["1:0", "2:0"]), ["1:0"])
        day = 86400
        now = 100 * day + 50
        # the in-game record adds the day nobody else has and wins where it's lower
        rows = addon.daily_lows([[99 * day + 5, 100, 100, 3]], [[98 * day, 90, 95, 4]], now, days=8,
                                ingame=f"{99 * day}:80:2,{98 * day}:95:1,{97 * day}:70:6,junk,{50 * day}:1:1")
        self.assertEqual([(d // day, mn, q) for d, mn, q, _ in rows], [(99, 80, 2), (98, 90, 4), (97, 70, 6)])

    def test_tile_columns(self):
        from fl.ui import TileGrid
        self.assertEqual([TileGrid.columns(w, 8, 140) for w in (1200, 1100, 780, 450, 300, 90)], [8, 4, 4, 3, 2, 1])

    def test_worthless_and_reals(self):
        from fl import grind
        loot = {13180: "3:0:0:12:0:1", 2589: "10:100:13:7:5:1", 777: "1:0:0:4:1:3", 888: "2:50:0:12:0:1"}
        a = self.session(loot=loot, reals=4, cash=0, src=["mob|1|Ghoul|5|5|13180=3=3;2589=10=5"], info={2589: "13:7:5:1"})
        b = self.session(t0=5000, t1=8600, loot=loot, reals=0, cash=0)
        old = self.session(t0=9000, t1=9900, loot=loot, cash=0)
        t = grind.runs([a, b, old], {}.get)
        # no water or worthless plate; 888 was worth something when looted; reals lead though worth nothing
        self.assertEqual([c["key"] for c in t["cols"]], [grind.REAL, "2589", "888"])
        self.assertEqual((t["cols"][0]["n"], t["avg"]["cells"][grind.REAL]), (4, 2))      # the old run doesn't count
        self.assertEqual(t["rows"][-1]["now"], 130)
        self.assertEqual({r["id"] for r in grind.stats([a, b], {}.get)["items"]}, {226404, 2589, 888})
        self.assertEqual([r["id"] for r in grind.sources([a], {}.get)[0]["items"]], [2589])

    def test_consumables(self):
        """Used up during the session: a cost at its price then, off the totals and gold an hour (now and then)."""
        from fl import grind
        price = {5001: 3000, 3928: 99999}.get                        # today's potion price doesn't matter
        base = grind.stats([self.session()], price)
        s = self.session(used={3928: "4:10000:250:0:1:1:0", 8932: "10:2000:50:0:5:1:0", 1: "0:5:0"}, names={3928: "Potion"})
        self.assertEqual([(u["id"], u["name"], u["n"], u["cost"]) for u in s["used"]], [(3928, "Potion", 4, 10000), (8932, "", 10, 2000)])
        st = grind.stats([s], price)
        self.assertEqual((st["spent"], st["now"], st["then"]), (12000, base["now"] - 12000, base["then"] - 12000))
        self.assertEqual(st["gph_now"], base["gph_now"] - 12000)      # one hour
        self.assertEqual(st["gph_then"], base["gph_then"] - 12000)
        self.assertEqual([r["share"] for r in st["items"]], [r["share"] for r in base["items"]])
        two = self.session(t0=9000, t1=12600, used={3928: "2:6000:250"})
        old = self.session(t0=20000, t1=23600)
        t = grind.runs([s, two, old], price)
        self.assertEqual([r["spent"] for r in t["rows"]], [0, 6000, 12000])
        self.assertEqual((t["avg"]["spent"], t["avg"]["now"]), (6000, base["now"] - 6000))
        self.assertEqual([(u["n"], u["cost"]) for u in grind.used_rows([s, two, old])], [(6, 16000), (10, 2000)])
        self.assertEqual((self.session(used={})["used"], old["used"]), ([], None))
        o = grind.overview([s, two, old], price, 30000)
        self.assertEqual((o["total"], o["spent"], o["line"][-1][1]), (3 * base["now"] - 18000, 18000, o["total"]))
        self.assertEqual(grind.spot_trend([s], price)["gph"], st["gph_now"])
        broke = self.session(cash=0, loot={}, used={3928: "4:10000:250"})        # a loss, drawn and counted as one
        self.assertEqual(grind.overview([broke], price, 5000)["total"], -10000)

    def test_overview(self):
        from fl import grind, farmview
        import datetime as dt
        day = 86400
        base = dt.datetime(2026, 12, 1, 12).timestamp()

        def one(d, dur, cash, zone="Winterspring", n=10):
            t0 = int(base + d * day)
            return self.session(t0=t0, t1=t0 + dur, dur=dur, cash=cash, quests=0, zone=zone, zones={zone: 5}, subs={},
                                inst={}, casts={}, kills={"Yeti": 20}, mobs=20, loot={2589: f"{n}:50:13:7:5:1"})
        ses = [one(0, 3600, 1000), one(1, 3600, 3000), one(2, 1800, 2000), one(5, 300, 9000, "Tanaris"), one(5.1, 7200, 100, "Tanaris")]
        price = {2589: 20}.get
        o = grind.overview(ses, price, base + 6 * day)
        self.assertEqual(o["total"], 15100 + 5 * 200)
        self.assertEqual(o["total"], sum(r["now"] for r in o["spots"]))
        self.assertEqual(o["line"][0], (ses[0]["t0"], 0))
        self.assertEqual(o["line"][-1][1], o["total"])
        self.assertEqual((o["sessions"], o["days"], o["dur"]), (5, 4, 16500))
        self.assertEqual((o["records"]["streak"], o["records"]["current"]), (3, 1))
        self.assertEqual(o["records"]["session"]["now"], 9200)
        self.assertEqual(o["records"]["gph"]["now"], 2200)              # not the 5-minute session
        self.assertEqual(o["records"]["long"]["dur"], 7200)
        self.assertEqual((o["records"]["day"]["now"], o["records"]["day"]["sessions"]), (9500, 2))
        self.assertEqual([r["zone"] for r in o["spots"]], ["Tanaris", "Winterspring"])
        self.assertEqual(o["spots"][0]["box"]["n"], 1)
        b = o["spots"][1]["box"]
        self.assertEqual((b["lo"], b["mid"], b["hi"]), (1200, 3200, 4400))
        self.assertEqual(len(o["bars"]), 14)
        self.assertEqual(sum(x["now"] for x in o["bars"]), o["total"])
        self.assertEqual([(r["id"], r["n"]) for r in o["drops"]], [(2589, 50)])
        far = grind.overview([one(-400, 3600, 100)] + ses, price, base + 6 * day)      # over a year: still at most 45 bars
        self.assertLessEqual(len(far["bars"]), 45)
        self.assertEqual(sum(x["days"] for x in far["bars"]), far["days"])
        self.assertIsNone(grind.overview([], price, base))
        t = grind.spot_trend(ses[:3], price)
        self.assertEqual((t["now"], t["dur"], t["sessions"], t["pace_of"], t["pace"]), (6600, 9000, 3, "Mobs", 24))
        self.assertEqual([p["now"] for p in t["points"]], [1200, 3200, 2200])
        self.assertEqual([p["gph"] for p in t["points"]], [1200, 3200, 4400])
        self.assertEqual(grind.streaks({1, 2, 3}, 9), (3, 0))
        self.assertEqual(farmview.ticks(64460, 3), [0, 50000, 100000])
        self.assertEqual(farmview.ticks(0, 3), [0, 1])

    def test_boss_gear(self):
        from fl import grind
        info = {"501": "100:4:1:3", "502": "200:2:7:3", "503": "50:7:5:1"}
        rolls = ["1|Balnazzar|501|1|0", "1|Balnazzar|502|0|3", "1|Balnazzar|503|1|0", "0||502|1|3", "1|Timmy|502|0|", "bad"]
        a = self.session(rolls=rolls, info=info, names={501: "Robe"})
        self.assertEqual(len(a["rolls"]), 5)
        self.assertEqual(a["rolls"][0]["name"], "Robe")
        self.assertEqual(grind.boss_gear(a), (1, 3))             # not the cloth, not the trash sword
        b = self.session(t0=5000, t1=6000, rolls=["1|Timmy|501|1|0"], info=info)
        old = self.session(t0=7000, t1=8000)
        self.assertIsNone(old["rolls"])
        self.assertIsNone(grind.boss_gear(old))
        t = grind.runs([a, b, old], {}.get)
        self.assertEqual([r["gear"] for r in t["rows"]], [None, (1, 1), (1, 3)])
        self.assertEqual((t["avg"]["gear"], t["avg"]["luck"]), ((2, 4), 0.5))       # the old run doesn't count

    def test_chances(self):
        from fl import grind
        s = self.session(kills={"Ursa": 50}, src=["mob|1|Ursa|20|20|5001=5=5", "chest|2|Crate|4|4|5001=2=2"])
        c = grind.chances(grind.sources([s], {}.get))[5001]
        self.assertEqual(c["by"], [("Crate", 0.5), ("Ursa", 0.1)])
        self.assertAlmostEqual(c["chance"], 7 / 54)

    def test_delete_spot(self):
        import copy
        from unittest import mock
        from fl import grind
        a, b = self.session(), self.session(t0=9000, t1=9600)
        other = self.session(t0=20000, t1=20600, zones={"Felwood": 50}, subs={})
        disk = {"sessions": [a, b, other]}
        with mock.patch.object(grind.store, "_load", lambda f, d: copy.deepcopy(disk)), \
                mock.patch.object(grind.store, "_save", lambda f, d: disk.update(d)):
            g = next(g for g in grind.spots(disk["sessions"]).values() if g["zone"] == "Winterspring")
            self.assertEqual(grind.forget([s["id"] for s in g["sessions"]]), 2)
            self.assertEqual([s["id"] for s in disk["sessions"]], [other["id"]])
            self.assertEqual(grind.forget("nope"), 0)
            self.assertEqual(grind.forget(other["id"]), 1)

    def test_mob_grind(self):
        from fl import grind
        s = self.session()
        c = grind.classify(s)
        self.assertEqual((c["kind"], c["spot"], c["zone"], c["target"]),
                         ("Mob grinding", "Winterfall Village", "Winterspring", "Winterfall"))
        prices = {5001: 3000, 5002: 800, 2589: 50, 4999: 99999}
        st = grind.stats([s], prices.get)
        self.assertEqual(st["then"], 120000 + 40000 + 4000 + 500 + 30000)
        rows = {r["id"]: r for r in st["items"]}
        self.assertEqual(rows[5001]["now"], 60 * 3000)
        self.assertEqual(rows[5002]["each_now"], 800)               # max(vendor 500, AH 800)
        self.assertEqual(rows[4999]["each_now"], 100)               # gray: vendor
        self.assertEqual(rows[0]["now"], 30000)                     # gold looted
        self.assertAlmostEqual(sum(r["share"] for r in st["items"]), 1.0)
        self.assertEqual(st["gph_now"], st["now"])                  # one hour
        self.assertEqual(rows[5001]["per_hour"], 60)

    def test_kinds(self):
        from fl import grind
        g = self.session(mobs=2, kills={}, casts={"Mining": 30})
        self.assertEqual(grind.classify(g)["kind"], "Gathering")
        self.assertEqual(grind.classify(g)["target"], "Mining")
        f = self.session(mobs=0, kills={}, casts={"Fishing": 80})
        self.assertEqual(grind.classify(f)["kind"], "Fishing")
        d = self.session(inst={"Dire Maul": 60})
        self.assertEqual((grind.classify(d)["kind"], grind.classify(d)["spot"]), ("Dungeon", "Dire Maul"))
        # herbs making the value with few kills, no gathering casts recorded
        h = self.session(mobs=1, kills={}, loot={765: "100:50000:5:7:9:1"})
        self.assertEqual(grind.classify(h)["kind"], "Gathering")
        # the same spot twice: one group
        self.assertEqual(len(grind.spots([self.session(), self.session(t0=9000, t1=12600)])), 1)


class ArbitrageDealTests(unittest.TestCase):
    def test_deal_levels(self):
        from fl import arbitrage
        u = {"sell_median": 1000}
        self.assertEqual(arbitrage.deal({**u, "roi": 0.3, "profit": 50000}), 0)       # thin margin
        self.assertEqual(arbitrage.deal({**u, "roi": 0.8, "profit": 5000}), 0)        # under 1g
        self.assertEqual(arbitrage.deal({**u, "roi": 0.8, "profit": 50000, "dip": 0.9}), 1)
        self.assertEqual(arbitrage.deal({**u, "roi": 0.8, "profit": 50000, "dip": 0.5}), 2)   # unusually low listing
        self.assertEqual(arbitrage.deal({**u, "roi": 1.5, "profit": 50000}), 2)
        self.assertEqual(arbitrage.deal({"roi": 1.5, "profit": 50000}), 0)           # no usual selling price known

    def test_same_house(self):
        from fl import arbitrage
        # 3 units at 100 under a usual low of 1000: buy them, relist under the next level (900)
        p = {"min": 100, "qty": 40, "ladder": [[100, 3], [900, 5], [1000, 32]]}
        o = arbitrage.same_house(1, p, "Horde", None, 10, 0.5, 1000)
        self.assertEqual((o["n"], o["sell"], o["buy_top"]), (8, 1000, 900))      # the 900s too: 50 each after the cut
        self.assertAlmostEqual(o["profit"], 8 * 950 - 300 - 4500)
        # the price fell in the last days: sell at most at the recent low
        o = arbitrage.same_house(1, p, "Horde", None, 10, 0.5, 1000, recent=900)
        self.assertEqual((o["n"], o["sell"]), (3, 900))
        # the scan's ladder ends: the units past it are no dearer than its last level
        o = arbitrage.same_house(1, {"qty": 200, "ladder": [[100, 3], [500, 97]]}, "Horde", None, None, 0.5, 1000)
        self.assertEqual((o["n"], o["sell"]), (3, 500))
        self.assertIsNone(arbitrage.same_house(1, p, "Horde", None, 10, 0.5, None))     # no usual low: skipped
        self.assertIsNone(arbitrage.same_house(1, {"qty": 5, "ladder": [[1000, 5]]}, "Horde", None, 10, 0.5, 1000))

    def test_low_buy_listing_is_used(self):
        from fl import arbitrage
        # one listing far below the rest on the buying house: bought, never filtered out
        buy = {"min": 100, "qty": 21, "ladder": [[100, 1], [1000, 20]]}
        sell = {"min": 1200, "qty": 30, "ladder": [[1200, 30]]}
        o = arbitrage.opportunity(1, buy, sell, "Horde", None, 5, 0.5)
        self.assertEqual((o["n"], o["buy_min"]), (5, 100))
        self.assertEqual(o["cost"], 100 + 4 * 1000)


class OpenFlipsTests(unittest.TestCase):
    def test_posted_or_arbitrage_tagged(self):
        from fl import flips
        now = 1_000_000
        data = {"buys": [f"1:10:100:{now - 5000}:Auction@Horde:A",      # posted again later: a flip
                         f"2:4:50:{now - 5000}:Auction@Horde:A",        # never posted: used, not a flip
                         f"3:2:70:{now - 4000}:Auction@Neutral:A",      # bought from the Arbitrage page
                         f"4:1:10:{now - 99 * 86400}:Auction@Horde:A"],  # too old
                "sales": [f"1:3:150:{now - 1000}:Auction@Horde:A"],
                "posted": {"1": now - 3000, "4": now - 100},
                "flip_tags": [f"3:{now - 4000}:nh"]}
        got = {f["id"]: f for f in flips.open_flips(data, "Horde", now=now)}
        self.assertEqual(sorted(got), [1, 3])
        self.assertEqual(got[1]["qty"], 7)            # 3 of 10 sold already
        self.assertEqual((got[3]["why"], got[3]["route"]), ("arbitrage", "nh"))
        self.assertEqual(sorted(f["id"] for f in flips.open_flips(data, "Horde", untagged=[got[1]["key"]], now=now)), [3])


class LostDepositTests(unittest.TestCase):
    def test_cancel_and_expiry_count_against_flips(self):
        from fl import flips
        t0 = 1_000_000
        data = {"buys": [f"9:10:1000:{t0}:Auction@Neutral:A"],
                # post 10 (10c each, 8 h), cancel all, repost 10 for 2 h: 4 sell, 6 run out
                "deposits": [f"9:10:100:{t0 + 100}:Horde:8", f"9:10:100:{t0 + 300}:Horde:2"],
                "cancels": [f"9:10:{t0 + 200}:Horde"],
                "sales": [f"9:4:2000:{t0 + 400}:Auction@Horde:A"],
                "posted": {"9": t0 + 300}}
        lost = flips.lost_deposits(data, "Horde", now=t0 + 90000)
        self.assertEqual([(x["units"], x["per"]) for x in lost[9]], [(10, 10.0), (6, 10.0)])
        f = flips.flips(data, "Horde")[0]
        self.assertAlmostEqual(f["deposits"], 40)                 # 4 of the 10 that carried the cancel's 100
        self.assertAlmostEqual(f["gain"], 4 * 2000 * 0.95 - 4000 - 40)
        o = flips.open_flips(data, "Horde", now=t0 + 90000)[0]
        self.assertEqual(o["qty"], 6)
        self.assertAlmostEqual(o["deposits"], 60 + 60)            # the rest of the cancel + the 6 that ran out

    def test_sold_listing_keeps_its_deposit(self):
        from fl import flips
        t0 = 1_000_000
        data = {"buys": [f"9:2:1000:{t0}:Auction@Horde:A"],
                "deposits": [f"9:2:50:{t0 + 10}:Horde:24"],
                "sales": [f"9:2:2000:{t0 + 20}:Auction@Horde:A"]}
        self.assertEqual(flips.lost_deposits(data, "Horde", now=t0 + 999999), {})
        self.assertEqual(flips.flips(data, "Horde")[0]["deposits"], 0)


class BrowseScanTests(unittest.TestCase):
    def test_browse_over_last_ladder(self):
        from fl import addon
        base = {"5": {"ladder": [[90, 10], [100, 20], [120, 30]]}, "6": {"ladder": [[50, 5]]}}
        scan = {"kind": "browse", "items": {"5": "95:25:1", "7": "300:4:1"}}
        got = sorted(addon.browse_listings(scan, base))
        # item 5: new cheapest 95 (the 90s sold); 20 at 100 kept, the rest (4) above 100 capped by the units
        self.assertEqual(got, [(5, 95, 1), (5, 100, 20), (5, 120, 4), (7, 300, 4)])
        p = engine.aggregate(got)
        self.assertEqual((p[5]["min"], p[5]["qty"]), (95, 25))
        self.assertNotIn(6, p)            # not seen by the browse scan: not listed now


class FlipsTests(unittest.TestCase):
    def test_pairs_oldest_purchase_first(self):
        from fl import flips
        day = 86400
        data = {"buys": [f"5:10:100:{1 * day}:Auction@Horde:A", f"5:10:200:{2 * day}:Auction@Neutral:A",
                         f"5:3:50:{3 * day}:Vendor:A", f"6:1:100:{1 * day}:Auction:A"],
                "sales": [f"5:15:300:{4 * day}:Auction@Neutral:B", f"6:1:500:{2 * day}:Auction:B",
                          f"7:4:100:{4 * day}:Auction@Horde:B", f"5:5:400:{100 * day}:Auction@Horde:B"],
                "deposits": [f"5:15:0:{int(1.9 * day)}:Horde:24", f"5:15:0:{int(2.9 * day)}:Horde:24"]}
        got = flips.flips(data, "Horde")
        five = next(f for f in got if f["id"] == 5)
        self.assertEqual((five["qty"], five["cost"], five["buy_house"], five["sell_house"]), (15, 10 * 100 + 5 * 200,
                                                                                            "Both", "Neutral"))
        self.assertAlmostEqual(five["gain"], 15 * 300 * 0.85 - 2000)
        six = next(f for f in got if f["id"] == 6)
        self.assertEqual((six["buy_house"], six["known"]), ("Horde", False))    # old records: your house, unknown
        self.assertAlmostEqual(six["gain"], 500 * 0.95 - 100)
        self.assertEqual(len(got), 2)       # item 7 never bought; the late sale of 5 is past the 30-day window
        self.assertEqual(flips.totals(got)["by_route"]["Both → Neutral"]["n"], 1)
        left = flips.flips(data, "Horde", untagged=[f"5:{1 * day}"])             # "Not a flip" on the first purchase
        self.assertEqual(next(f["lots"] for f in left if f["id"] == 5)[0]["unit"], 200)

    def test_bought_to_use_is_no_flip(self):
        from fl import flips
        day = 86400
        # a Righteous Orb bought to use, then a looted one listed and sold 18 days later
        data = {"buys": [f"9:2:59255:{day}:Auction:A"], "sales": [f"9:1:27599:{19 * day}:Auction@Horde:A"],
                "deposits": [f"9:1:4000:{int(18.5 * day)}:Horde:8"], "posted": {"9": int(18.5 * day)}}
        self.assertEqual(flips.flips(data), [])
        self.assertEqual(flips.open_flips(data, now=20 * day), [])
        data["flip_tags"] = [f"9:{day}:hh"]                       # bought from the Arbitrage page: always a flip
        self.assertEqual(len(flips.flips(data)), 1)


class ArbitrageTests(unittest.TestCase):
    def test_opportunity(self):
        from fl import arbitrage
        buy = {"min": 100, "qty": 30, "ladder": [[100, 10], [150, 10], [900, 10]]}
        sell = {"min": 1000, "qty": 5, "ladder": [[1000, 5]]}
        # neutral: 15% cut; vendor 10 -> deposit 10 x 0.25 x 12 = 30, lost (1-0.5)/0.5 = 1x per sale
        o = arbitrage.opportunity(1, buy, sell, arbitrage.NEUTRAL, 10, 12, None)
        self.assertEqual(o["net"], 1000 * 0.85 - 30)                   # 820
        self.assertEqual((o["n"], o["cost"], o["buy_top"]), (12, 10 * 100 + 2 * 150, 150))   # capped at 12 a day
        self.assertEqual(o["profit"], 820 * 12 - 1300)
        self.assertTrue(o["measured"])
        # no sales measured there: capped at what's listed there (5)
        o = arbitrage.opportunity(1, buy, sell, arbitrage.NEUTRAL, 10, None, None)
        self.assertEqual((o["n"], o["measured"]), (5, False))
        # nothing below the net price: no trade
        self.assertIsNone(arbitrage.opportunity(1, {"min": 900, "qty": 1}, sell, arbitrage.NEUTRAL, 10, 5, None))

    def test_arb_lua(self):
        from fl import addon, arbitrage
        o = arbitrage.opportunity(7, {"min": 100, "qty": 5}, {"min": 1000, "qty": 2}, arbitrage.NEUTRAL, 10, None, None)
        o.update(buy=arbitrage.HORDE, sell_house=arbitrage.NEUTRAL, stable=1.1)
        text = addon.arb_lua([o], 100, 200, 3.5)
        self.assertIn('"7:hn:2:100:100:1000:820:1440::0:1.100:0:::",', text)
        self.assertIn("hours = 3.5,", text)

    def test_spike_valued_at_usual_low(self):
        from fl import arbitrage
        buy = {"min": 54000, "qty": 11, "ladder": [[52000, 4], [55000, 7]]}
        sell = {"min": 501675, "qty": 3, "ladder": [[501675, 1], [512295, 1]]}
        self.assertIsNone(arbitrage.opportunity(14046, buy, sell, arbitrage.HORDE, 3000, 300, None, usual=19999))
        o = arbitrage.opportunity(14046, {"min": 100, "qty": 5}, sell, arbitrage.HORDE, 0, 3, None, usual=19999)
        self.assertEqual((o["sell"], o["sell_now"], o["spike"]), (19999, 501675, True))

    def test_find_both_ways(self):
        from fl import arbitrage
        horde = {"1": {"min": 100, "qty": 10, "ladder": [[100, 10]]}, "2": {"min": 5000, "qty": 3}}
        neutral = {"1": {"min": 1000, "qty": 4}, "2": {"min": 1000, "qty": 8}}
        day = 86400 * 20000
        daily = {(arbitrage.HORDE, 2): [[day - 86400 * k, 4800] for k in range(1, 6)]}
        got = arbitrage.find(horde, neutral, lambda i: 0, lambda h, i: 2, lambda h, i: None,
                             lambda h, i: daily.get((h, i), []), day + 100)
        routes = {(o["id"], o["buy"]) for o in got}
        self.assertEqual(routes, {(1, arbitrage.HORDE), (2, arbitrage.NEUTRAL)})
        two = next(o for o in got if o["id"] == 2)
        self.assertAlmostEqual(two["stable"], 5000 / 4800)
        self.assertTrue(two["measured"])

    def test_a_sale_or_two_seen_is_no_rate(self):
        from fl import arbitrage, store
        now = 86400 * 20000
        log = {"sales": {"1": [[now - 50, 1, 9], [now - 50, 1, 9], [now - 50, 1, 9], [now - 9 * 86400, 1, 9]],
                         "2": [[now - 50, 1, 9], [now - 4000, 1, 9], [now - 8000, 1, 9]]}}
        self.assertEqual([store.sale_scans(log, i, now) for i in (1, 2, 3)], [1, 3, 0])   # one scan = one sighting
        horde = {k: {"min": 100, "qty": 10} for k in "123"}
        neutral = {k: {"min": 1000, "qty": 4} for k in "123"}
        got = {o["id"]: o for o in arbitrage.find(
            horde, neutral, lambda i: 0, lambda h, i: 0.5 if i < 3 else None, lambda h, i: None, lambda h, i: [], now,
            seen=lambda h, i: store.sale_scans(log, i, now))}
        self.assertEqual([(got[i]["measured"], got[i]["seen"]) for i in (1, 2, 3)], [(False, 1), (True, 3), (False, None)])
        self.assertEqual(got[1]["n"], 1)          # still capped by the little that was seen


class EverlookTests(unittest.TestCase):
    ANSWER = {"columns": ["id", "suffix", "name", "quality", "icon", "sold_day"], "days": 7, "hours_7d": 167.0,
              "rows": [[16713, 0, "Lightforge Belt", 3, 1, 125.9], [9801, 5, "Superior Belt", 2, 1, 0.4],
                       [9801, 6, "Superior Belt", 2, 1, 0.7]]}

    def test_fetch_and_export(self):
        from fl import addon, everlook
        asked = []
        got = everlook.fetch("us", 113, "Horde", get=lambda u: (asked.append(u), self.ANSWER)[1], least=1)
        self.assertIn("/US-B113-Horde/sales?", asked[0])
        self.assertEqual(got["sold"], {"16713": 125.9, "9801": 1.1})      # versions of an item together
        for bad, least in (({**self.ANSWER, "hours_7d": 20}, 1), ({**self.ANSWER, "columns": []}, 1), (self.ANSWER, 500)):
            with self.assertRaises(RuntimeError):
                everlook.fetch("us", 113, "Horde", get=lambda u, bad=bad: bad, least=least)
        back = addon.parse_saved(everlook.lua({"ts": 1000, **got}, 2000))["ForgeLedgerSold"]
        self.assertEqual(back["items"], "9801:1.1;16713:125.9")
        self.assertEqual(everlook.lua({"ts": 1000, **got}, 1000 + 8 * 86400), "")

    def test_kept_for_hours_and_after_a_failure(self):
        store._save("sold.json", {})
        calls = []

        def fetch(region, house, faction):
            calls.append((region, house, faction))
            return {"hours": 167, "sold": {"1": 2}}
        s = {"house_id": 113, "region": "us", "faction": "Horde"}
        store.update_sold(s, lambda m: None, fetch)
        store.update_sold(s, lambda m: None, fetch)
        self.assertEqual(calls, [("us", 113, "Horde")])
        tries = []
        old = store._load("sold.json", {})
        old["houses"]["113"]["ts"] -= 86400
        store._save("sold.json", old)
        for _ in range(2):                                        # a failure: one try, and the last list stays
            store.update_sold(s, lambda m: None, lambda *a: tries.append(a) or 1 / 0)
        self.assertEqual(tries, [("us", 113, "Horde")])
        self.assertEqual(store.load_sold(113)["sold"], {"1": 2})

    def test_small_files_say_the_same(self):
        log = [[100, 2, 50], [100, 3, 50], [100, 1, 60], [10, 9, 50]]
        self.assertEqual(engine.merge_sales(log, 50), [[100, 5, 50], [100, 1, 60]])
        rows = [[0, 5, 6, 7], [1200, 5, 6, 7], [2400, 5, 6, 7], [3600, 5, 6, 7], [4800, 4, 6, 7], [6000, 4, 6, 7]]
        self.assertEqual([r[0] for r in engine.thin_history(rows, 0)], [0, 3600, 4800, 6000])
        self.assertEqual([r[0] for r in engine.thin_history(rows, 3600)], [3600, 4800, 6000])


class HourlyTests(unittest.TestCase):
    T = 1798586100                                                # a snapshot at :15

    def answer(self, **more):
        v = [0] * 24
        v[23], v[10], v[5] = 4, 6, 2
        return {"t": self.T * 1000, "f": ["vol24", "value24"], "items": [
            {"id": 1, "o": [12, 1200], "v": v}, {"id": 2, "o": [12, 2400], "v": v},
            {"id": 3, "o": [0, 0], "v": [0] * 7 + [None] + [0] * 16}], **more}

    def got(self, d):
        from fl import tkgg
        return tkgg.fetch("us", 113, get=lambda u: d, least=1)

    def test_fetch(self):
        got = self.got(self.answer())
        self.assertEqual((got["times"][-1], got["times"][0]), (self.T, self.T - 23 * 3600))
        self.assertEqual(got["sold"][1][0], 100)                  # 1200 copper for 12
        self.assertNotIn(3, got["sold"])
        self.assertTrue(all(got["known"]))
        for bad in ({"f": []}, {"items": []}, {"t": None}):
            with self.assertRaises(RuntimeError):
                self.got(self.answer(**bad))

    def test_only_missed_hours_in_our_format(self):
        store._save(store.HOURLY, {})
        T, now = self.T, self.T + 600
        # our scans read 6 minutes after each snapshot; they covered the last 12 hours, so slot 5 and 10 were missed
        own = {"observed": [[T + 360 - 3600 * k, 1.0] for k in range(12)], "sales": {"1": [[T + 360, 5, 90]], "8": [[T, 1, 9]]}}
        s, calls = {"region": "us", "use_hourly": True}, []

        def fetch(*a):
            calls.append(a)
            return self.got(self.answer())
        store.update_hourly(s, 113, own, {1, 8}, lambda m: None, fetch, now)
        h = store.load_hourly(113)
        self.assertEqual(h["sales"]["1"], [[T - 18 * 3600, 2, 100], [T - 13 * 3600, 6, 100]])     # not slot 23: we saw it
        self.assertEqual(len(h["sales"]["2"]), 3)                 # not followed by our scans: every hour
        both = store.with_hourly(s, own, 113)
        self.assertAlmostEqual(store.observed_hours(both, now), 24)
        self.assertAlmostEqual(store.demand_for(both, 1, now)["per_day"], 13)                     # 5 + 2 + 6 in 24 h
        self.assertAlmostEqual(store.demand_for(both, 2, now, scanned=False)["per_day"], 12)
        self.assertAlmostEqual(store.demand_for(both, 8, now)["hours"], 12)     # sold out then: only our own hours count
        self.assertEqual(store.sale_scans(both, 1, now), 3)
        self.assertEqual(len(own["sales"]["1"]), 1)               # our own record stays as it was
        # nothing missed: not again until the next day; hours missed since: after three hours; the same hours don't count twice
        scans = own["observed"] + [[T + 360 + 3600 * k, 1.0] for k in range(1, 20)]
        self.assertFalse(store.hourly_due(h, scans, now + 5 * 3600))
        self.assertTrue(store.hourly_due(h, own["observed"], now + 5 * 3600))
        self.assertFalse(store.hourly_due(h, own["observed"], now + 2 * 3600))
        self.assertTrue(store.hourly_due(h, scans, now + 21 * 3600))
        store.update_hourly(s, 113, own, {1, 8}, lambda m: None, fetch, now + 21 * 3600)
        self.assertEqual(len(calls), 2)
        self.assertEqual(store.load_hourly(113)["sales"], h["sales"])
        # a failure keeps what there was; a week on it's gone
        store.update_hourly(s, 113, own, {1, 8}, lambda m: None, lambda *a: 1 / 0, now + 45 * 3600)
        self.assertEqual(store.load_hourly(113)["sales"], h["sales"])
        store.update_hourly(s, 113, own, {1, 8}, lambda m: None, lambda *a: 1 / 0, now + 10 * 86400)
        self.assertEqual(store.load_hourly(113)["sales"], {})
        self.assertIs(store.with_hourly({"use_hourly": False}, own, 113), own)

    def test_older_hours_per_item(self):
        """1.96.0: the days before the first download, item by item, only where nothing else covers the hour."""
        from fl import tkgg
        T, now, H = self.T, self.T + 600, 3600
        t = [T - H * k for k in range(100, 29, -1)]                 # listed 100 to 30 hours ago, not since
        sold = [0] * len(t)
        sold[10], sold[20] = 4, 2                                   # 90 and 80 hours ago
        d = {"series": {"t": [x * 1000 for x in t], "sold": sold, "value": [n * 50 for n in sold]}, "method": {"v": 2, "since": 1000},
             "trades": [[(T - 29 * H) * 1000, 60, 3, 3], [t[20] * 1000, 50, 2, 2], [t[10] * 1000, 50, 4, 4]]}
        got = tkgg.history("us", 113, 1, get=lambda u: d)
        self.assertEqual((got["sold"], got["since"]), ([[t[10], 4, 50], [t[20], 2, 50]], None))
        self.assertEqual(tkgg.history("us", 113, 1, get=lambda u: {**d, "method": {"since": (T - 85 * H) * 1000}})["sold"], [[t[20], 2, 50]])
        self.assertEqual(tkgg.history("us", 113, 1, get=lambda u: {**d, "method": None})["times"], [])
        with self.assertRaises(RuntimeError):
            tkgg.history("us", 113, 1, get=lambda u: {})
        store._save(store.PAST, {})
        store._save(store.HOURLY, {"113": {"ts": T, "slots": {str((T - H * k) // H): [T - H * k, 1] for k in range(24)},
                                           "sales": {}, "gone": {}}})
        # our scans saw the hour 90 hours ago themselves
        own = {"observed": [[t[10] + 360, 1.0]], "sales": {"1": [[t[10] + 360, 4, 50]]}}
        s, calls = {"region": "us", "use_hourly": True}, []

        def fetch(region, house, iid, **kw):
            calls.append(iid)
            if iid == 5:
                raise urllib.error.HTTPError("", 404, "", {}, None)
            return got if iid == 1 else {**got, "times": [T - H * k for k in range(160, 0, -1)], "sold": [], "trades": []}
        run = lambda at: store.update_past(s, 113, own, {1, 2, 5}, lambda m: None, fetch, at, pause=0)
        run(now)
        self.assertEqual(calls, [])                                 # nobody asked for any item
        store.save_watch({113: [2, 1, 5]})
        run(now)
        self.assertEqual(calls, [2, 1, 5])
        past = store.load_past(113)["items"]
        self.assertEqual(past["1"]["sales"], [[t[20], 2, 50], [T - 29 * H, 3, 60]])        # ours isn't doubled; the last ones sold count
        self.assertNotIn(t[10], past["1"]["hours"])
        self.assertTrue(all(x < now - 86400 for x in past["1"]["hours"]))                  # the last day is the overview's
        both = store.with_hourly(s, own, 113)
        dm = store.demand_for(both, 1, now)
        self.assertEqual(dm["units"], 9)
        self.assertEqual(dm["hours"], 1 + 24 + len(past["1"]["hours"]))                    # each hour once
        self.assertEqual(len(past["1"]["hours"]), len(past["2"]["hours"]))                 # not listed = none sold, as in our scans
        self.assertEqual(store.demand_for(both, 5, now)["hours"], 25)                      # they don't know it: only the rest counts
        run(now + 3600)
        self.assertEqual(len(calls), 3)
        T3 = T + 3 * 86400                                          # the PC off for three days: the two before the last, once
        store._save(store.HOURLY, {"113": {"ts": T3, "slots": {str((T3 - H * k) // H): [T3 - H * k, 1] for k in range(24)},
                                           "sales": {}, "gone": {}}})
        run(T3 + 600)
        self.assertEqual(sorted(calls[3:]), [1, 2, 5])
        store.update_past(s, 113, own, {1, 2, 5}, lambda m: None, lambda *a: 1 / 0, now + 6 * 86400, pause=0)   # no crash
        for f in (store.PAST, store.HOURLY, store.WATCH):
            store._save(f, {})

    def test_missed_prices(self):
        """1.96.0: EverlookDB's hourly prices, in our history's form, only for hours without a reading of our own."""
        from fl import everlook
        now = time.time()
        h = int(now // 3600) - 6
        scans = [(h + k) * 3600 + 900 for k in range(6)]
        d = {"columns": ["hour", "low", "p10", "median", "qty", "auctions"], "scans": {"own": scans},
             "items": {"7": {"own": [[h + 1, 100, 110, 150, 5, 2], [h + 3, 0, 0, 0, 0, 0], [h + 4, 90, 95, 99, 8, 3]]}}}
        urls = []
        rows = everlook.history("us", 113, "Horde", list(range(150)), get=lambda u: urls.append(u) or d)
        self.assertEqual(rows, {7: [[scans[1], 100, 110, 5], [scans[2], 100, 110, 5], [scans[4], 90, 95, 8], [scans[5], 90, 95, 8]]})
        self.assertEqual(len(urls), 2)
        with self.assertRaises(RuntimeError):
            everlook.history("us", 113, "Horde", [7], get=lambda u: {**d, "columns": []})
        s = {"region": "us", "use_everlook": True}
        store._save(store.HOURPRICES, {})
        store.save_watch({113: [7]})
        calls = []
        get = lambda *a: calls.append(a) or rows
        store.update_hour_prices(s, 113, "Horde", lambda m: None, get, now)
        store.update_hour_prices(s, 113, "Horde", lambda m: None, get, now + 3600)
        self.assertEqual(len(calls), 1)
        own = {"7": [[scans[1] + 400, 101, 111, 5]], "8": [[1, 2, 3, 4]]}
        full = store.with_hour_prices(s, own, 113)
        self.assertEqual([r[0] for r in full["7"]], [scans[1] + 400, scans[2], scans[4], scans[5]])
        self.assertEqual(full["8"], own["8"])
        self.assertEqual(len(own["7"]), 1)
        self.assertEqual(store.with_hour_prices({"use_everlook": False}, own, 113), own)
        store.update_hour_prices(s, 113, "Horde", lambda m: None, lambda *a: 1 / 0, now + 22 * 3600)       # keeps what there was
        self.assertEqual(len(store._load(store.HOURPRICES, {})["113"]["items"]["7"]), 4)
        for f in (store.HOURPRICES, store.WATCH):
            store._save(f, {})


class NeutralHouseTests(unittest.TestCase):
    def test_pick_and_record(self):
        houses = [{"id": 113, "faction": "Horde", "group": 1, "name": "Horde Auction House"},
                  {"id": 114, "faction": "Horde", "group": 2, "name": "Horde Auction House"},
                  {"id": 116, "faction": "Blackwater", "group": 1, "name": "Blackwater Auction House"},
                  {"id": 117, "faction": "Blackwater", "group": 2, "name": "Blackwater Auction House"}]
        self.assertEqual(store.neutral_house({"house_id": 113}, houses)["id"], 116)
        self.assertEqual(store.neutral_house({"house_id": 114}, houses)["id"], 117)
        self.assertEqual(store.neutral_house({"house_id": 113, "neutral_house_id": 117}, houses)["id"], 117)
        store._save(store.NEUTRAL, {})

        class Fake:
            calls = []

            def house_listings(self, ruleset, house):
                self.calls.append(house)
                return [dict(a, time_left="VERY_LONG") for a in COMMODITIES + GEAR]
        fake = Fake()
        got = store.update_neutral({"house_id": 113}, fake, 1, houses, progress=lambda m: None)
        self.assertEqual(fake.calls, [116])
        self.assertTrue(got["items"])
        self.assertTrue(got["daily"])
        store.update_neutral({"house_id": 113}, fake, 1, houses, progress=lambda m: None)
        self.assertEqual(fake.calls, [116])                        # not again within the hour

        # the next snapshot lacks one item's listings: they sold (time left was long enough not to expire)
        gone = (COMMODITIES + GEAR)[0]["item"]["id"]

        class Fewer(Fake):
            def house_listings(self, ruleset, house):
                return [dict(a, time_left="VERY_LONG") for a in COMMODITIES + GEAR if a["item"]["id"] != gone]
        snap = store._load(store.NEUTRAL_SNAPSHOT, {})
        snap["t"] -= 3600
        store._save(store.NEUTRAL_SNAPSHOT, snap)
        got = store.update_neutral({"house_id": 113}, Fewer(), 1, houses, progress=lambda m: None, force=True)
        self.assertIn(str(gone), got["sales"])
        self.assertEqual(len(got["observed"]), 1)


class SmartPriceTests(unittest.TestCase):
    def test_aggregate_keeps_the_cheap_price_levels(self):
        items = engine.aggregate([(1, 500, 1), (1, 800, 3), (1, 800, 2), (1, 900, 10), (1, 950, 4)])
        self.assertEqual(items[1]["ladder"], [[500, 1], [800, 5], [900, 10]])   # half of 20 units

    def test_sell_price_skips_stray_cheap_listings(self):
        p = {"min": 500, "market": 820, "qty": 100,
             "ladder": [[500, 1], [800, 30], [900, 40]]}
        self.assertEqual(engine.sell_price(p), 800)          # one unit far below 99 others
        p["ladder"][0] = [760, 1]
        self.assertEqual(engine.sell_price(p), 760)          # close to the rest: it's the price
        thin = {"min": 74, "qty": 2, "ladder": [[74, 1], [120, 1]]}
        self.assertEqual(engine.sell_price(thin), 74)        # few listings: the cheapest
        self.assertEqual(engine.sell_price({"min": 74, "market": 80}), 74)   # older data

    def test_buy_price_walks_up_the_listings(self):
        p = {"min": 100, "market": 130, "qty": 60, "ladder": [[100, 5], [120, 10], [150, 15]]}
        self.assertEqual(engine.buy_price(p, 1), 100)
        self.assertEqual(engine.buy_price(p, 5), 100)
        self.assertEqual(engine.buy_price(p, 10), (5 * 100 + 5 * 120) / 10)
        self.assertEqual(engine.buy_price(p, 40), (500 + 1200 + 2250 + 10 * 150) / 40)

    def test_unlisted_items_are_flagged(self):
        recs = [{"item_id": 10, "name": "Bar", "profession": "Mining", "qty": 1,
                 "reagents": [(20, 2, "Ore")]}]
        prices = {10: {"min": 400, "market": 400, "qty": 0, "listings": 0, "unlisted": True,
                       "smart": 400},
                  20: {"min": 100, "market": 110, "qty": 100, "listings": 20}}
        row = engine.evaluate(recs, prices, {}, price_field="smart")[0]
        self.assertEqual((row["sell_unit"], row["unlisted"], row["listed"]), (400, True, 0))

    def test_evaluate_smart(self):
        recs = [{"item_id": 10, "name": "Bar", "profession": "Mining", "qty": 1,
                 "reagents": [(20, 2, "Ore")]}]
        prices = {10: {"min": 300, "market": 500, "qty": 100, "listings": 50,
                       "ladder": [[300, 1], [500, 60]]},
                  20: {"min": 100, "market": 110, "qty": 100, "listings": 20,
                       "ladder": [[100, 4], [150, 50]]}}
        one = engine.evaluate(recs, prices, {}, price_field="smart")[0]
        self.assertEqual((one["sell_unit"], one["cost"]), (500, 200))
        many = engine.evaluate(recs, prices, {}, price_field="smart", crafts={10: 5})[0]
        self.assertEqual(many["cost"], 2 * (4 * 100 + 6 * 150) / 10)   # 10 ore for 5 crafts


class AddonPricesTests(unittest.TestCase):
    def test_prices_lua_round_trip(self):
        from fl import addon
        text = addon.prices_lua({2842: {"value": 694.4, "min": 650, "sold": 3.25, "avg": 700,
                                        "recent": 720},
                                 "118": {"value": 12, "min": None, "sold": None, "avg": None}},
                                1000, 900, "recent", False)
        got = addon.parse_saved(text)["ForgeLedgerPrices"]
        self.assertEqual((got["basis"], got["umbral"]), ("recent", False))
        self.assertEqual(got["items"], {118: "12::::", 2842: "694:650:3.2:700:720"})

    def test_lowest_listing_is_the_default_price(self):
        from fl import store
        old = os.environ.get("FORGELEDGER_HOME")
        with tempfile.TemporaryDirectory() as home:
            os.environ["FORGELEDGER_HOME"] = home
            try:
                import importlib
                importlib.reload(store)
                with open(os.path.join(home, "settings.json"), "w") as f:
                    json.dump({"price_field": "recent", "pricing_v2": True}, f)
                self.assertEqual(store.load_settings()["price_field"], "smart")
                with open(os.path.join(home, "settings.json"), "w") as f:
                    json.dump({"price_field": "avg7", "pricing_v2": True}, f)
                self.assertEqual(store.load_settings()["price_field"], "avg7")
            finally:
                if old is None:
                    os.environ.pop("FORGELEDGER_HOME", None)
                else:
                    os.environ["FORGELEDGER_HOME"] = old
                importlib.reload(store)


class VeinTests(unittest.TestCase):
    def test_scrambled_layers_count_for_nothing(self):
        from fl import veins
        self.assertEqual(veins.rows(["1:2:1428:0.1:0.1:51543-8137065:1:a:Tin Vein"])[0]["layer"], "")
        got = veins.rows([f"{t}:{t}:1428:0.1:0.1:7:1:a:Tin Vein" for t in (1, 90)])
        self.assertEqual(veins.report(got), "2 veins recorded, over 1 stays on a layer.")


class CraftLogTests(unittest.TestCase):
    RECIPES = {"Tailoring": [{"spell": 1, "yellow": 20, "gray": 60}]}

    def crafts(self, truth, n, seed=1, t=0, late=0.0, **kw):
        """n crafts in batches of 20 from skill 20; late: how often a point shows only at the next craft."""
        import random
        from fl import craftlog
        rnd, out = random.Random(seed), []
        for i in range(n):
            if i % 20 == 0:
                s = seen = 20
                t += 1000
            before, was = seen, s
            s += rnd.random() < craftlog.chance(truth, s, 20, 60, 5)
            seen = was if i % 20 != 19 and rnd.random() < late else s
            t += 5
            out.append({"t": t, "spell": 1, "line": 197, "before": before, "after": seen, "difficulty": 1,
                        "overtime": 5, **kw})
        return out

    def test_overtime_settles_on_the_truth(self):
        from fl import craftlog
        for truth in craftlog.READINGS:
            for late, kw in ((0.8, {}), (0.0, {"max": 75, "build": "1.60.1.7"})):   # the old recorder and the new
                t = craftlog.track(self.crafts(truth, 1500, late=late, **kw), self.RECIPES)
                self.assertEqual(t["state"], truth, (late, t["llr"]))
                self.assertEqual([c["state"] for c in t["changes"]], [truth])
                self.assertFalse(craftlog.fixed(t))
                self.assertEqual(t["use"], truth == "works")

    def test_overtime_notices_a_fix(self):
        from fl import craftlog
        kw = {"max": 75, "build": "1.60.1.7"}
        old = self.crafts("none", 6000, **kw)
        new = self.crafts("works", 1500, seed=2, t=old[-1]["t"], **{**kw, "build": "1.61.0.8"})
        self.assertEqual(craftlog.short(craftlog.track(old, self.RECIPES)), "no effect")
        t = craftlog.track(old + new, self.RECIPES)
        self.assertEqual([c["state"] for c in t["changes"]], ["none", "works"])
        self.assertTrue(craftlog.fixed(t) and t["use"])
        self.assertFalse(craftlog.track(old, self.RECIPES)["use"])
        # two characters in turn: never one batch
        two = [{**c, "char": "AB"[i % 2]} for i, c in enumerate(old[:10])]
        self.assertEqual(len(craftlog.batches(two, craftlog.spells(self.RECIPES))), 10)
        self.assertEqual(craftlog.short(t), "fixed, works now")
        self.assertGreater(t["changes"][1]["t"], new[0]["t"])
        self.assertEqual({d["build"] for d in t["days"]}, {"1.60.1.7", "1.61.0.8"})

    def test_overtime_leaves_out(self):
        from fl import craftlog
        c = {"t": 1, "spell": 1, "line": 197, "before": 25, "after": 26, "difficulty": 1, "overtime": 5}
        few = [c, {**c, "t": 1000, "before": 10, "after": 11},                    # orange: counted, says nothing
               {**c, "t": 2000, "overtime": 0}, {**c, "t": 3000, "spell": 9},      # without the talent; unknown recipe
               {**c, "t": 4000, "overtime": -1},                                   # rank unreadable
               {**c, "t": 5000, "before": 50, "after": 50, "max": 50}]             # at the skill cap
        t = craftlog.track(few, self.RECIPES)
        self.assertEqual((t["crafts"], t["n"], t["points"], t["state"], t["plain"]["crafts"]), (2, 1, 2, None, 1))
        self.assertEqual(craftlog.short(t), "not settled yet")
        self.assertGreater(t["need"], 50)
        self.assertEqual(craftlog.short(craftlog.track([], {})), "not measured yet")

    def test_craft_rows_old_and_new(self):
        from fl import addon
        rows = addon.craft_rows(["5:1:197:20:21:1:5", "9:1:197:21:21:1:5:75:1.60.1.70425",
                                 "9:1:197:21:21:1:0:75:1.60.1.7:Orc Strange", "9:1:197:21:21:1:5:75"])
        self.assertEqual([(r["t"], r.get("max"), r.get("build"), r.get("char")) for r in rows],
                         [(5, None, None, None), (9, 75, "1.60.1.70425", None), (9, 75, "1.60.1.7", "Orc Strange")])


class LevelChoicesTests(unittest.TestCase):
    def test_backwards_matches_route_from_every_start(self):
        import random
        rnd = random.Random(7)
        recs = []
        for i in range(40):
            o = rnd.randint(1, 280)
            y = o + rnd.randint(0, 20)
            recs.append({"key": i, "orange": o, "yellow": y, "gray": y + rnd.randint(5, 40),
                         "each": rnd.randint(10, 5000), "learn": rnd.choice([0, 0, 100, 5000])})
        for overtime in (0, 3):
            for target in (150, 300):
                ch = engine.level_choices(recs, target, overtime)
                for start in range(1, target, 7):
                    fwd = engine.level_route(recs, start, target, overtime)
                    steps = engine.route_from_choices(ch, start, target)
                    reached = steps[-1][2] if steps else start
                    self.assertEqual(reached, target if fwd["stuck_at"] is None else reached)
                    if fwd["stuck_at"] is None:
                        cost = sum(r["each"] / engine.skillup_chance(s, r["yellow"], r["gray"],
                                                                     overtime)
                                   for r, a, b in steps for s in range(a, b))
                        cost += sum(r["learn"] for r, a, b in steps)
                        self.assertAlmostEqual(cost, fwd["total"], places=6)


class AddonDataTests(unittest.TestCase):
    def test_characters_lua(self):
        from fl import addon
        text = addon.characters_lua(["Hamilcar Valka", 'Mother "M" Milke', "Hamilcar Valka", " "])
        self.assertEqual(addon.parse_saved(text)["ForgeLedgerCharacters"],
                         ["Hamilcar Valka", 'Mother "M" Milke'])

    def test_daily_lows_prefers_own_scans(self):
        from fl import addon
        day = 86400
        now = 30 * day + 500
        own = [[29 * day + 10, 900, 950, 5], [29 * day + 4000, 800, 850, 7], [30 * day + 1, 1000, 1000, 3]]
        umbral = [[28 * day, 700, 750, 20], [29 * day, 600, 650, 9], [5 * day, 1, 1, 1]]
        rows = addon.daily_lows(own, umbral, now)
        # newest first; own scans win their day (lowest of them), Umbral fills the rest, 21 days at most
        self.assertEqual(rows, [(30 * day, 1000, 3, True), (29 * day, 800, 7, True), (28 * day, 700, 20, False)])
        t = addon.parse_saved(addon.history_lua({5: rows}))["ForgeLedgerHistory"]
        self.assertEqual(t[5], f"{30 * day}:1000:3:o,{29 * day}:800:7:o,{28 * day}:700:20:u")

    def test_names_lua(self):
        from fl import addon
        t = addon.parse_saved(addon.names_lua({2840: "Copper Bar", 10620: 'Thorium "Ore"', 5: None}))
        self.assertEqual(t["ForgeLedgerNames"], {2840: "Copper Bar", 10620: 'Thorium "Ore"'})

    def test_refine_lua(self):
        from fl import addon
        rows = [{"item": 2840, "name": "Copper Bar", "qty": 1, "gain": 1200.4, "prof": "Mining",
                 "skill": 1, "liq": 1.5, "raw": [(2770, 1)], "bought": 0},
                {"item": 3470, "name": "Rough Grinding Stone", "qty": 1, "gain": -300,
                 "prof": "Blacksmithing", "skill": 25, "liq": None, "raw": [(2835, 2)], "bought": 0},
                {"item": 2862, "name": "Rough Sharpening Stone", "qty": 1, "gain": 50,
                 "prof": "Blacksmithing", "skill": 1, "liq": float("inf"), "raw": [(2835, 1)],
                 "bought": 0}]
        t = addon.parse_saved(addon.refine_lua(rows))["ForgeLedgerRefine"]
        self.assertEqual(t["raw"][2770], ["2840:1:1200:1:1.50:0:1:Mining"])
        # best gain first; an infinite liquidity ratio is left empty
        self.assertEqual(t["raw"][2835], ["2862:1:50:1::0:1:Blacksmithing",
                                          "3470:1:-300:2::0:25:Blacksmithing"])
        self.assertEqual(t["names"][2840], "Copper Bar")

    def test_leveling_lua_round_trip(self):
        from fl import addon
        recs = [
            {"name": 'Minor "Healing" Potion', "item": 118, "orange": 1, "yellow": 55, "green": 75,
             "gray": 95, "each": 30, "learn": 0, "how": "Known",
             "parts": [(2447, "Peacebloom", 1, 20, "AH"), (3371, "Empty Vial", 1, 10, "vendor")]},
            {"name": "Elixir", "item": 2454, "orange": 50, "yellow": 80, "green": 100, "gray": 120,
             "each": 90, "learn": 100, "how": "Trainer", "parts": [(765, "Silverleaf", 2, 45, "AH")]},
        ]
        text = addon.leveling_lua(
            [{"name": "Alchemy", "line": 171, "recipes": recs, "left": 3,
              "ranks": [{"rank": "Journeyman", "at": 50, "cap": 150, "cost": 500}]}],
            {}, 1000, 900, 2, "Horde")
        d = addon.parse_saved(text)["ForgeLedgerData"]
        self.assertFalse(d["otWorks"])
        self.assertEqual((d["overtime"], d["faction"], d["prices"]), (2, "Horde", 900))
        p = d["profs"][171]
        self.assertEqual(p["ranks"][0]["cap"], 150)
        self.assertEqual(d["items"][3371], "Empty Vial")
        by_name = {r["n"]: r for r in p["recipes"]}
        self.assertEqual(by_name['Minor "Healing" Potion']["p"], "2447:1:20:AH;3371:1:10:vendor")
        # following the exported chain gives level_choices' route
        self.assertEqual(sorted(p["routes"]), [0])   # one set while the talent isn't counted
        cells = p["routes"][0][150].split(",")
        self.assertEqual(len(cells), 149)
        ch = engine.level_choices(recs, 150)
        a, got = 1, []
        while a < 150 and cells[a - 1]:
            ri, b = map(int, cells[a - 1].split(":"))
            got.append((p["recipes"][ri - 1]["n"], a, b))
            a = b
        want = [(r["name"], x, y) for r, x, y in engine.route_from_choices(ch, 1, 150)]
        merged = []
        for n, x, y in got:
            if merged and merged[-1][0] == n and merged[-1][2] == x:
                merged[-1] = (n, merged[-1][1], y)
            else:
                merged.append((n, x, y))
        self.assertEqual(merged, want)
        self.assertEqual(p["routes"][0][75].split(",")[0].split(":")[0], "1")
        rows = [{"spell": 9, "yellow": 120, "gray": 145, "each": 1897.4}, {"spell": 5, "yellow": 10, "gray": 30},
                {"spell": None, "yellow": 1, "gray": 5}, {"spell": 6, "yellow": 40, "gray": 40}]
        self.assertEqual(addon.parse_saved(addon.levels_lua(rows))["ForgeLedgerLevels"], "5:10:30:;9:120:145:1897")
        # the talent counted: the ranks asked for plus 0, each its own best chain
        text = addon.leveling_lua([{"name": "Alchemy", "line": 171, "recipes": [dict(r, spell=77) for r in recs]}],
                                  {}, 1000, 900, 0, "Horde", {5, 2}, True)
        d = addon.parse_saved(text)["ForgeLedgerData"]
        self.assertTrue(d["otWorks"])
        self.assertEqual(sorted(d["profs"][171]["routes"]), [0, 2, 5])
        self.assertEqual({r["s"] for r in d["profs"][171]["recipes"]}, {77})


class ItemIndexTest(unittest.TestCase):
    def test_item_index_pages_by_id(self):
        bz = BlizzardClient("x", "y", opener=fake_item_search)
        idx = bz.item_index()
        self.assertEqual(len(idx), len(range(25, 2600, 2)))       # 1288 items over two pages
        self.assertEqual(idx["25"], ["Item25", "COMMON", "Trade Goods", "Metal & Stone", 75])
        self.assertIn("2599", idx)
