import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import collect  # noqa: E402


class PickHouse(unittest.TestCase):
    houses = [
        {"id": 110, "name": "Normal Alliance"}, {"id": 111, "name": "Normal Horde"}, {"id": 112, "name": "Normal Neutral"},
        {"id": 113, "name": "PvP Alliance"}, {"id": 114, "name": "PvP Horde"}, {"id": 115, "name": "PvP Neutral"},
        {"id": 116, "name": "RP-PvP Alliance"}, {"id": 117, "name": "RP-PvP Horde"},
        {"id": 119, "name": "RP Alliance"},
    ]

    def test_pvp_alliance_not_rppvp(self):
        self.assertEqual(collect.pick_house(self.houses, "PvP", "alliance"), 113)

    def test_rp(self):
        self.assertEqual(collect.pick_house(self.houses, "RP", "alliance"), 119)

    def test_single_faction_house(self):
        self.assertEqual(collect.pick_house([{"id": 5, "name": "Alliance"}, {"id": 6, "name": "Horde"}], "PvP", "alliance"), 5)

    def test_unnamed(self):
        self.assertIsNone(collect.pick_house([{"id": 5, "name": None}], "PvP", "alliance"))


class KnownHouse(unittest.TestCase):
    houses = [{"id": i, "name": "Alliance Auction House"} for i in (110, 111, 112, 119, 123)]

    def test_pvp_alliance(self):
        self.assertEqual(collect.known_house(self.houses, 1, "alliance"), 110)
        self.assertEqual(collect.known_house(self.houses, 15, "alliance"), 123)
        self.assertIsNone(collect.known_house(self.houses, 1, "horde"))  # 113 not listed here


class Sales(unittest.TestCase):
    def test_estimate(self):
        prev = {1: ("a", 100, 5, "LONG"), 2: ("a", 120, 1, "SHORT"), 3: ("b", 50, 10, "VERY_LONG")}
        curr = {3: ("b", 50, 4, "VERY_LONG")}
        sold = collect.estimate_sales(prev, curr, 1)
        self.assertEqual(sold["a"], [5, 500])   # SHORT one probably expired
        self.assertEqual(sold["b"], [6, 300])   # partial commodity sale

    def test_gap_too_long(self):
        self.assertEqual(collect.estimate_sales({1: ("a", 1, 1, "LONG")}, {}, 5), {})


class Outliers(unittest.TestCase):
    def test_joke_listing_left_out_of_prices(self):
        flat = {i: ("9", 100, 1, "LONG") for i in range(5)}
        flat[99] = ("9", 5_000_000, 1, "LONG")  # 500g on a 1s item
        row = collect.summarize(flat, {}, 0)[0]
        self.assertEqual(row["median"], 100)
        self.assertEqual(row["auctions"], 6)

    def test_joke_listing_vanishing_is_not_a_sale(self):
        prev = {i: ("9", 100, 1, "LONG") for i in range(5)}
        prev[99] = ("9", 5_000_000, 1, "LONG")
        curr = {i: ("9", 100, 1, "LONG") for i in range(5)}
        self.assertEqual(collect.estimate_sales(prev, curr, 1), {})


class Flatten(unittest.TestCase):
    def test_units(self):
        flat = collect.flatten(
            {"auctions": [{"id": 1, "item": {"id": 7}, "buyout": 1000, "quantity": 4, "time_left": "LONG"},
                          {"id": 2, "item": {"id": 7}, "bid": 5, "quantity": 1, "time_left": "LONG"}]},
            {"auctions": [{"id": 3, "item": {"id": 8}, "unit_price": 33, "quantity": 2, "time_left": "SHORT"}]})
        self.assertEqual(flat[1], ("7", 250, 4, "LONG"))
        self.assertIsNone(flat[2][1])
        self.assertEqual(flat[3], ("8", 33, 2, "SHORT"))

    def test_relist_is_not_a_sale(self):
        prev = {1: ("a", 100, 20, "VERY_LONG"), 2: ("a", 90, 5, "LONG")}
        curr = {3: ("a", 95, 20, "VERY_LONG")}  # 1 relisted cheaper, 2 sold
        self.assertEqual(collect.estimate_sales(prev, curr, 1), {"a": [5, 450]})

    def test_undercut_cancel_is_not_a_sale(self):
        prev = {1: ("a", 100, 1, "VERY_LONG"), 2: ("a", 120, 1, "LONG")}
        curr = {1: ("a", 100, 1, "VERY_LONG")}  # 2 vanished while 1 is cheaper: cancelled
        self.assertEqual(collect.estimate_sales(prev, curr, 1), {})

    def test_market_value_stops_at_price_jump(self):
        prices = [(100, 10), (102, 10), (300, 10)] + [(400, 1)] * 70
        self.assertEqual(collect.market_value(prices), 101)


class Suffix(unittest.TestCase):
    def test_suffix_key(self):
        self.assertEqual(collect.item_key({"id": 9828, "bonus_lists": [12720], "context": 1}), "9828:12720")
        self.assertEqual(collect.item_key({"id": 9828, "bonus_lists": [5]}), "9828")
        self.assertEqual(collect.item_key({"id": 2589}), "2589")

    def test_suffix_name(self):
        from wowah import suffixes
        self.assertEqual(suffixes.name("Scaled Leather Boots", "9828:12720"), "Scaled Leather Boots of the Owl")


if __name__ == "__main__":
    unittest.main()
