import unittest

from wowah import analyze


class WallTest(unittest.TestCase):
    def test_falling_market_is_a_wall(self):
        # Small Egg: 31,600 of the 40,000 left are under the normal price, 11,400 sell a day.
        self.assertTrue(analyze.is_wall(31600, 40000, 11400))

    def test_a_few_cheap_auctions_are_a_dip(self):
        # 261 cheap ones bought, nothing cheap left among the other 313.
        self.assertFalse(analyze.is_wall(0, 313, 1710))
        # Some cheap ones left, but less than a day of sales.
        self.assertFalse(analyze.is_wall(700, 800, 1300))

    def test_cheap_minority_is_no_wall(self):
        # More than a day of sales below normal, but most listings are at normal prices.
        self.assertFalse(analyze.is_wall(30, 100, 20))

    def test_single_cheap_item_bought_out(self):
        self.assertFalse(analyze.is_wall(0, 0, 1.5))


if __name__ == "__main__":
    unittest.main()
