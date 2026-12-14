import os
import sys
import tempfile
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import addon_export  # noqa: E402


def item(id_, **kw):
    base = {"key": str(id_), "id": id_, "quality": 1, "market": 100, "buy_below": 80, "sell_above": 120,
            "sold_per_day": 3.456, "cur_min": 90, "cur_qty": 5, "vendor_buy": None}
    return {**base, **kw}


class AddonExport(unittest.TestCase):
    def test_rows(self):
        deal = {"key": "2", "sell_to": "ah", "suggest_qty": 4, "limit": 80, "profit_total": 60}
        sell = {"key": "3", "premium": 0.25}
        cases = {
            1: (item(1, quality=0), deal | {"key": "1"}, None),       # junk: never a recommendation
            2: (item(2), deal, None),
            3: (item(3), None, sell),
            4: (item(4, vendor_buy=91), None, None),                  # vendor sells it about as cheap
        }
        rows = {k: addon_export.item_row(it, d, s, 0.05) for k, (it, d, s) in cases.items()}
        self.assertEqual(rows[1], [100, 80, 120, 3.456, 90, 5, None, 1])
        extra = addon_export.item_row(item(5, vendor=40, trend=-0.042, supply_days=1.4,
                                           best_day={"buy": 1, "sell": 5, "gain": 0.081}), None, None, 0.05)
        self.assertEqual(extra[8:], [None] * 4 + [40, -4, 1.4, 1, 5, 8])
        self.assertEqual(rows[2][8:], [1, 4, 80, 60])
        self.assertEqual(rows[3][8:], [3, 25])
        self.assertEqual(rows[4][7], 2)

    def test_file(self):
        with tempfile.TemporaryDirectory() as d:
            path = os.path.join(d, "x", "WoWAHData.lua")
            n = addon_export.write(path, [item(7), item(8, key="8:1"), item(9, market=None)], [], [],
                                   0.05, 1, 2, 'A "house"')
            text = open(path, encoding="utf-8").read()
        self.assertEqual(n, 2)  # 7 and the suffix variant 8:1
        self.assertIn('[7]={100,80,120,3.46,90,5},', text)
        self.assertIn('["8:1"]={', text)
        self.assertIn("sfx = {[1]=true},", text)
        self.assertIn('house = "A \\"house\\"",', text)
        self.assertTrue(text.splitlines()[1].startswith("WoWAH_Data = {"))


if __name__ == "__main__":
    unittest.main()
