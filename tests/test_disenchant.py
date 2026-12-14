import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import analyze, disenchant as de  # noqa: E402


class Outcomes(unittest.TestCase):
    def test_green_armor_ilvl_31(self):
        # Matches what Mastercraft shows in game (item level 31, required level 26).
        got = de.outcomes({"quality": 2, "class": "Armor", "ilvl": 31, "req": 26})
        self.assertEqual(got, [(de.SOUL_DUST, 2, 5, 0.75), (de.LESSER_MYSTIC, 1, 2, 0.20), (de.SMALL_GLOWING, 1, 1, 0.05)])

    def test_precision_bow(self):
        # Wowhead Forever, 163 disenchants: Greater Magic Essence, Soul Dust, Large Glimmering Shard.
        got = de.outcomes({"quality": 2, "wcls": 2, "ilvl": 27, "req": 22})
        self.assertEqual(got, [(de.GREATER_MAGIC, 1, 2, 0.75), (de.SOUL_DUST, 1, 2, 0.20), (de.LARGE_GLIMMERING, 1, 1, 0.05)])

    def test_rare_and_epic(self):
        self.assertEqual(de.outcomes({"quality": 3, "class": "Weapon", "ilvl": 10}), [(de.SMALL_GLIMMERING, 1, 1, 1.0)])
        self.assertEqual(de.outcomes({"quality": 3, "class": "Armor", "ilvl": 53}), [(de.SMALL_BRILLIANT, 1, 1, 1.0)])
        self.assertEqual(de.outcomes({"quality": 3, "class": "Armor", "ilvl": 58})[1][0], de.NEXUS_CRYSTAL)
        self.assertEqual(de.outcomes({"quality": 4, "class": "Armor", "ilvl": 48}), [(de.LARGE_RADIANT, 2, 4, 1.0)])
        self.assertEqual(de.outcomes({"quality": 4, "class": "Armor", "ilvl": 61}), [(de.NEXUS_CRYSTAL, 1, 1, 1.0)])

    def test_flagged_items(self):
        wand = {"quality": 2, "class": "Weapon", "ilvl": 23}
        self.assertIsNone(de.outcomes({**wand, "wflags": 24580}))            # Greater Magic Wand
        self.assertIsNotNone(de.outcomes({**wand, "wflags": 16388}))         # Ember Wand
        self.assertIsNone(de.outcomes({**wand, "craft": [{"sk": 333}]}))      # not checked yet, made by enchanter
        self.assertIsNotNone(de.outcomes({**wand, "craft": [{"sk": 165}]}))
        self.assertIsNone(de.outcomes({"quality": 2, "class": "Armor", "ilvl": 30, "wslot": 4}))  # shirt

    def test_not_disenchantable(self):
        self.assertIsNone(de.outcomes({"quality": 1, "class": "Armor", "ilvl": 20}))
        self.assertIsNone(de.outcomes({"quality": 2, "class": "Consumable", "ilvl": 20}))
        self.assertIsNone(de.outcomes({"quality": 2, "class": "Armor"}))

    def test_skill(self):
        self.assertEqual(de.skill_needed({"ilvl": 58}), 200)   # Magister's Belt
        self.assertEqual(de.skill_needed({"ilvl": 35}), 75)
        self.assertEqual(de.skill_needed({"req": 10}), 1)
        self.assertEqual(de.skill_needed({"ilvl": 63}), 225)

    def test_value(self):
        res = [(1, 2, 4, 0.75), (2, 1, 1, 0.25)]
        self.assertAlmostEqual(de.value(res, {1: 100, 2: 40}, 0.0), 0.75 * 3 * 100 + 0.25 * 40)
        self.assertIsNone(de.value(res, {2: 40}, 0.0))  # the likely material has no price


class Deals(unittest.TestCase):
    def test_buy_to_disenchant(self):
        def item(i, market, cur, spd=5.0):
            return {"key": str(i), "id": i, "market": market, "cur_min": cur, "sold_per_day": spd, "quality": 2}
        items = [item(de.SOUL_DUST, 1000, 1000), item(de.LESSER_MYSTIC, 3000, 3000),
                 item(de.SMALL_GLOWING, 5000, 5000), item(42, 9000, 1500, spd=0.1)]
        names = {"42": {"quality": 2, "class": "Armor", "ilvl": 32}}
        snapshot = {"42": [(1500, 1), (1600, 1), (9000, 1)]}
        deals = []
        page = analyze.add_disenchant(items, names, snapshot, 0.05, deals)
        self.assertEqual([(p["key"], p["suggest_qty"], p["mats_ok"]) for p in page], [("42", 2, True)])
        self.assertEqual(items[3]["de_value"], round(0.95 * (0.75 * 3.5 * 1000 + 0.2 * 1.5 * 3000 + 0.05 * 5000)))
        self.assertEqual(len(deals), 1)
        self.assertEqual((deals[0]["sell_to"], deals[0]["suggest_qty"]), ("disenchant", 2))


class StaticCheck(unittest.TestCase):
    def test_compare(self):
        from wowah import static_check as sc
        guide = [((1, 10) if lo <= 5 else (lo - 5, min(hi - 5, 60)), d, e, s) for lo, hi, d, e, s, _c in de.BRACKETS]
        rows = "".join(f"<tr><td>{lo} - {hi}</td><td>{de.MATERIALS[d[0]]}</td><td>{de.MATERIALS[e[0]]}</td>"
                       f"<td>{de.MATERIALS[s] if s else ''}</td></tr>" for (lo, hi), d, e, s in guide)
        page = sc.page_text(f"<table>{rows}</table>")
        self.assertEqual(sc.compare(page), [])
        self.assertEqual(sc.compare(page.replace("Lesser Mystic", "Odd Mystic")), [("26-30", ["Lesser Mystic Essence"])])
        self.assertIsNone(sc.compare("no table here"))


if __name__ == "__main__":
    unittest.main()
