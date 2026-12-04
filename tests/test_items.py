import os
import sys
import unittest

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import items  # noqa: E402

CAPE = {  # trimmed from /data/wow/item/10060 (static-classic1x-eu)
    "quality": {"type": "UNCOMMON"}, "name": "Duskwoven Cape of the Whale",
    "item_subclass": {"name": "Cloth"}, "inventory_type": {"type": "CLOAK", "name": "Back"},
    "binding": {"type": "ON_EQUIP", "name": "Binds when equipped"},
    "armor": {"value": 32, "display": {"display_string": "32 Armor", "color": {"r": 255, "g": 255, "b": 255, "a": 1.0}}},
    "stats": [{"type": {"type": "STAMINA"}, "value": 10, "display": {"display_string": "+10 Stamina", "color": {"r": 255, "g": 255, "b": 255, "a": 1.0}}}],
    "requirements": {"level": {"value": 44, "display_string": "Requires Level 44"}},
    "is_subclass_hidden": True,
}


class Tooltip(unittest.TestCase):
    def test_cape(self):
        lines = items.tooltip_lines(CAPE)
        self.assertEqual([l[0] for l in lines],
                         ["Binds when equipped", "Back", "32 Armor", "+10 Stamina", "Requires Level 44"])

    def test_reagent(self):
        lines = items.tooltip_lines({"inventory_type": {"type": "NON_EQUIP", "name": "Non-equippable"},
                                     "crafting_reagent": "Crafting Reagent"})
        self.assertEqual(lines, [["Crafting Reagent", "", "req", None]])

    def test_needs_lookup(self):
        self.assertTrue(items.needs_lookup({"name": "x", "tried": 0}, 100))           # old format
        self.assertFalse(items.needs_lookup({"name": "x", "v": items.VERSION}, 100))
        self.assertFalse(items.needs_lookup({"v": items.VERSION, "tried": 50}, 100))   # unknown, retry later


class Wowhead(unittest.TestCase):
    def test_parse_873(self):
        from wowah import wowhead
        html = open(os.path.join(os.path.dirname(__file__), "wowhead_873.html")).read()
        lines, vendor = wowhead.parse_tooltip(html)
        self.assertEqual(vendor, 21770)
        self.assertEqual(lines[2], ["Two-Hand", "Staff", "plain", None])
        self.assertIn(["+20 Intellect", "", "plain", None], lines)
        self.assertEqual(lines[-1][2], "equip")
        self.assertFalse(any("Staff of Jordan" in l[0] for l in lines))


if __name__ == "__main__":
    unittest.main()
