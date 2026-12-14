import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import alerts  # noqa: E402

ITEMS = {"13468": {"name": "Black Lotus"}, "9828": {"name": "Scaled Leather Boots"},
         "14047": {"name": "Runecloth"}}


def flat(*listings):
    return {i: (k, u, q, "LONG") for i, (k, u, q) in enumerate(listings)}


class Watchlist(unittest.TestCase):
    def test_parse(self):
        w = alerts.parse_watchlist("""# comment
Black Lotus 80g
13468 <= 1g 50s
Runecloth 45s x20   # note
Scaled Leather Boots of the Owl 2.5
nonsense
""")
        self.assertEqual([(x["item"], x["limit"], x["min_qty"]) for x in w], [
            ("Black Lotus", 800000, 1), ("13468", 15000, 1), ("Runecloth", 4500, 20),
            ("Scaled Leather Boots of the Owl", 25000, 1)])

    def test_alert_once_then_again_after_recovery(self):
        w = alerts.parse_watchlist("Black Lotus 80g")
        snap = flat(("13468", 750000, 1), ("13468", 900000, 3))
        msgs, st, _ = alerts.check(w, snap, ITEMS, {})
        self.assertEqual(len(msgs), 1)
        self.assertIn("75g", msgs[0]["title"])
        self.assertEqual(alerts.check(w, snap, ITEMS, st)[0], [])          # no repeat
        self.assertEqual(len(alerts.check(w, flat(("13468", 600000, 1)), ITEMS, st)[0]), 1)  # 20 % lower
        _, st2, _ = alerts.check(w, flat(("13468", 900000, 1)), ITEMS, st)   # back above the limit
        self.assertEqual(st2, {})
        self.assertEqual(len(alerts.check(w, snap, ITEMS, st2)[0]), 1)

    def test_variants_and_min_qty(self):
        w = alerts.parse_watchlist("Scaled Leather Boots 1g\nScaled Leather Boots of the Owl 2g\nRunecloth 45s x20")
        snap = flat(("9828:12720", 9000, 1), ("9828:12735", 20000, 1), ("9828", 5000, 1),
                    ("14047", 4000, 10), ("14047", 4600, 30))
        msgs, _, unknown = alerts.check(w, snap, ITEMS, {})
        self.assertEqual(sorted(m["key"] for m in msgs), ["9828", "9828:12720", "9828:12720"])
        self.assertEqual(unknown, [])
        msgs, _, _ = alerts.check(w, flat(("14047", 4000, 25)), ITEMS, {})
        self.assertEqual(len(msgs), 1)

    def test_unknown_name(self):
        _, _, unknown = alerts.check(alerts.parse_watchlist("Blak Lotus 80g"), flat(("13468", 1, 1)), ITEMS, {})
        self.assertEqual(unknown, ["Blak Lotus"])

    def test_money(self):
        self.assertEqual(alerts.money(15050), "1g 50s")
        self.assertEqual(alerts.money(45), "45c")


if __name__ == "__main__":
    unittest.main()
