import os
import sys
import unittest
from zoneinfo import ZoneInfo

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import analyze  # noqa: E402
from wowah.config import Config  # noqa: E402


def rows(n, p10, mn, sold=0, sold_value=0, qty=1):
    return [{"ts": 1_800_000_000 + i * 3600, "item": "1", "min": mn, "p10": p10, "median": p10,
             "qty": qty, "auctions": 1, "sold": sold, "sold_value": sold_value} for i in range(n)]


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


    def test_joke_hours_ignored(self):
        r = rows(24, 100, 90, sold=1, sold_value=100)
        for x in r[:3]:
            x.update(p10=5_000_000, sold_value=5_000_000)   # three hours of a 500g joke "sale"
        it = AnalyzeItem.run_item(self, r)
        self.assertEqual(it["market"], 100)
        self.assertLess(it["gold_per_day"], 10_000)


if __name__ == "__main__":
    unittest.main()
