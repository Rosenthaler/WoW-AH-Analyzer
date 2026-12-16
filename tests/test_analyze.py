import os
import sys
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import analyze  # noqa: E402
from wowah.config import Config  # noqa: E402


def rows(n, p10, mn, sold=0, sold_value=0, qty=1):
    return [{"ts": 1_800_000_000 + i * 3600, "item": "1", "min": mn, "p10": p10, "median": p10,
             "qty": qty, "auctions": 1, "sold": sold, "sold_value": sold_value, "sv": 2} for i in range(n)]


class AnalyzeItem(unittest.TestCase):
    def run_item(self, r, vendor=None, cur=None, vendor_buy=None):
        last = {"1": {**r[-1], "min": cur if cur is not None else r[-1]["min"]}}
        return analyze.analyze_item("1", r, last, Config(), ZoneInfo("UTC"), len(r) / 24, vendor, vendor_buy)

    def test_unsold_junk_is_not_a_bargain(self):
        # Grey boots listed at 172g that never sell; one listing at 1g.
        it = self.run_item(rows(24, 1_726_500, 1_726_500), vendor=100, cur=10_000)
        self.assertIsNone(it["cur_vs_market"])          # no sales: don't claim -99 %

    def test_sale_price_beats_listing_price(self):
        # Listed at 10g but sales happen at 5g on average.
        it = self.run_item(rows(24, 100_000, 90_000, sold=2, sold_value=10_000))
        self.assertEqual(it["market"], 5_000)

    def test_vendor_floor(self):
        it = self.run_item(rows(24, 1_000, 900, sold=5, sold_value=5_000), vendor=2_000)
        self.assertEqual(it["resale"], 2_000)
        self.assertGreaterEqual(it["buy_below"], 900)


    def test_vendor_buy_caps_market(self):
        it = AnalyzeItem.run_item(self, rows(24, 100_000, 90_000), vendor=1_000, vendor_buy=5_263)
        self.assertEqual(it["market"], 5_263)

    def test_limited_vendor_stock_is_no_cap(self):
        it = AnalyzeItem.run_item(self, rows(24, 100_000, 90_000, sold=3, sold_value=300_000), vendor_buy=4_000)
        self.assertEqual(it["market"], 100_000)
        self.assertIsNone(it["vendor_buy"])

    def test_wrong_vendor_price_is_ignored(self):
        # Sells all day at 57s, so a vendor can't be paying 2g 50s.
        it = AnalyzeItem.run_item(self, rows(24, 5_800, 5_500, sold=35, sold_value=35 * 5_700), vendor=25_000)
        self.assertFalse(it["vendor_ok"])
        self.assertLess(it["resale"], 25_000)

    def test_joke_hours_ignored(self):
        r = rows(24, 100, 90, sold=1, sold_value=100)
        for x in r[:3]:
            x.update(p10=5_000_000, sold_value=5_000_000)   # three hours of a 500g joke "sale"
        it = AnalyzeItem.run_item(self, r)
        self.assertEqual(it["market"], 100)
        self.assertLess(it["gold_per_day"], 10_000)

    def test_old_sales_are_ignored(self):
        r = rows(24, 100, 90, sold=50, sold_value=5000)
        for x in r:
            x.pop("sv")
        self.assertEqual(self.run_item(r)["sold_per_day"], 0)

    def test_mass_cancel_is_damped(self):
        r = rows(48, 100, 90, sold=1, sold_value=100)
        for x in r[::2]:
            x["sold"], x["sold_value"] = 0, 0
        r[5]["sold"], r[5]["sold_value"] = 30, 3000  # a seller pulled 30 at once
        self.assertLess(self.run_item(r)["sold_per_day"], 15)

    def test_band_follows_the_item(self):
        # A steady item: a 3x hour is an outlier. Normal hours stay.
        r = rows(48, 100, 90)
        r[10]["p10"] = 300
        it = self.run_item(r)
        self.assertEqual(it["market"], 100)
        self.assertEqual(it["band"], 1.5)

    def test_market_value_preferred_over_p10(self):
        r = rows(24, 100, 90)
        for x in r:
            x["mv"] = 120
        self.assertEqual(self.run_item(r)["market"], 120)

    def shifted(self, days_before, days_after, old, new, sold_after=10, sold_before=10):
        """An item at `old` that moved to `new` and stayed there."""
        r = rows((days_before + days_after) * 24, old, old, sold=sold_before, sold_value=sold_before * old)
        for x in r[days_before * 24:]:
            x.update(p10=new, median=new, min=new, sold=sold_after, sold_value=sold_after * new)
        return r

    def test_lasting_drop_lowers_the_normal_price(self):
        # Death Lotus: 8g for six days, then 3g for four and a half. The cheap
        # days are fewer sales than the dear ones, but they are what it sells for now.
        it = self.run_item(self.shifted(6, 4, 80_000, 30_000, sold_after=8))
        self.assertEqual(it["market"], 30_000)
        self.assertLess(it["buy_below"], 30_000)

    def test_one_cheap_day_is_still_a_bargain(self):
        it = self.run_item(self.shifted(9, 1, 80_000, 30_000))
        self.assertEqual(it["market"], 80_000)

    def test_lasting_drop_outside_the_band_is_kept(self):
        # A steady item (band 1.5x) that fell to a fifth: those hours are the
        # new level, not outliers.
        it = self.run_item(self.shifted(10, 4, 1_000, 200))
        self.assertEqual(it["market"], 200)
        self.assertEqual(it["hours"], 14 * 24)

    def test_lasting_rise_follows_when_it_sells(self):
        it = self.run_item(self.shifted(10, 4, 100, 300))
        self.assertEqual(it["market"], 300)

    def test_unsold_dear_listings_are_no_new_level(self):
        it = self.run_item(self.shifted(10, 4, 100, 300, sold_after=0))
        self.assertEqual(it["market"], 100)
        self.assertEqual(it["hours"], 10 * 24)

    def test_slow_seller_follows_cheaper_listings(self):
        # Sold at 100 last week; listed at 50 for days since and nobody buys.
        it = self.run_item(self.shifted(10, 4, 100, 50, sold_after=0, sold_before=1))
        self.assertEqual(it["market"], 50)


class Crafting(unittest.TestCase):
    def test_cheapest_source_per_reagent(self):
        items = [
            {"key": "2581", "id": 2581, "quality": 1, "hours": 24, "resale": 100, "sold_per_day": 10, "market": 105},
            {"key": "2589", "id": 2589, "quality": 1, "hours": 24, "resale": 19, "sold_per_day": 50, "market": 20},
        ]
        names = {"2581": {"craft": [{"sp": 3276, "sk": 129, "n": 1, "m": [[2589, 2], [3371, 1]]}]},
                 "3371": {"name": "Empty Vial", "whx": 1, "vqty": 1, "vbuy": 4}}
        crafts, every, reagents, _ = analyze.crafting(items, names, 0.05)
        self.assertEqual(len(crafts), 1)
        c = crafts[0]
        self.assertEqual(c["cost"], 44)
        self.assertEqual(c["profit"], 56)
        self.assertEqual(c["mats"][1], [3371, 1, 4, "vendor"])
        self.assertEqual(c["skill"], "First Aid")
        self.assertIn("3371", reagents)

    def test_unknown_reagent_price_skips_recipe(self):
        items = [{"key": "1", "id": 1, "quality": 1, "hours": 24, "resale": 100, "sold_per_day": 1, "market": 100}]
        names = {"1": {"craft": [{"sp": 9, "sk": 197, "n": 1, "m": [[2, 1]]}]}}
        crafts, every, _, _ = analyze.crafting(items, names, 0.05)
        self.assertEqual(crafts, [])
        self.assertEqual(every[0]["missing"], [2])
        self.assertIsNone(every[0]["profit"])

    def test_losing_recipe_is_searchable(self):
        items = [
            {"key": "1", "id": 1, "quality": 1, "hours": 24, "resale": 10, "sold_per_day": 1, "market": 11},
            {"key": "2", "id": 2, "quality": 1, "hours": 24, "resale": 50, "sold_per_day": 1, "market": 50},
        ]
        names = {"1": {"name": "Thing", "craft": [{"sp": 9, "sk": 197, "n": 1, "m": [[2, 1]]}]}}
        crafts, every, _, _ = analyze.crafting(items, names, 0.05)
        self.assertEqual(crafts, [])
        self.assertEqual(every[0]["profit"], -40)


if __name__ == "__main__":
    unittest.main()
