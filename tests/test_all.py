"""Offline tests: fake Blizzard API + SeeMeta-shaped HTML. Run: python -m unittest discover tests"""
import json
import os
import re
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).parent
os.environ["FORGELEDGER_HOME"] = tempfile.mkdtemp()

from fl import engine, seemeta, store  # noqa: E402
from fl.blizzard import BlizzardClient  # noqa: E402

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


def fake_seemeta(url):
    name = "blacksmithing" if "blacksmithing" in url else "mining"
    return (HERE / "fixtures" / f"seemeta_{name}.html").read_text()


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
        # Buy ore at 30s, sell bar at 1g market -> 1g*0.95 - 30s = 65s
        self.assertEqual(bar["cost"], 3000)
        self.assertAlmostEqual(bar["profit"], 6500)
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


if __name__ == "__main__":
    unittest.main()
