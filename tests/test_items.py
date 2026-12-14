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


class WowheadXml(unittest.TestCase):
    def test_vendor_item(self):
        from wowah import wowhead
        xml = ('<json><![CDATA["classs":7,"id":4470,"source":[4,5],"subclass":11]]></json>'
               '<jsonEquip><![CDATA["avgbuyout":573,"buyprice":38,"sellprice":9]]></jsonEquip>')
        self.assertEqual(wowhead.parse_xml(xml), {"vbuy": 38, "vendor": 9, "source": [4, 5], "craft": None, "ilvl": None, "req": None, "cls": 7, "flags2": 0, "slot": None})

    def test_not_sold_by_vendor(self):
        from wowah import wowhead
        xml = ('<json><![CDATA["id":2589,"source":[2]]]></json>'
               '<jsonEquip><![CDATA["avgbuyout":41,"sellprice":13]]></jsonEquip>')
        self.assertIsNone(wowhead.parse_xml(xml)["vbuy"])

    def test_recipes(self):
        from wowah import wowhead
        xml = ('<item><json><![CDATA["id":2581,"source":[1],"sourcemore":[{"c":9,"s":129,"t":6,"ti":3276}]]]></json>'
               '<jsonEquip><![CDATA["sellprice":20]]></jsonEquip><createdBy>'
               '<spell id="3276" name="Heavy Linen Bandage" icon="x" minCount="1" maxCount="1">'
               '<reagent id="2589" name="Linen Cloth" quality="1" icon="cloth" count="2" /></spell>'
               '<spell id="27057" name="Test Black Diamond" icon="x" minCount="1" maxCount="1">'
               '<reagent id="18335" name="Pristine Black Diamond" quality="3" icon="gem" count="2" /></spell>'
               '</createdBy></item>')
        craft = wowhead.parse_xml(xml)["craft"]
        self.assertEqual(craft["recipes"], [{"sp": 3276, "sk": 129, "n": 1.0, "m": [[2589, 2]], "name": "Heavy Linen Bandage"}])
        self.assertEqual(craft["reagents"]["2589"]["name"], "Linen Cloth")


if __name__ == "__main__":
    unittest.main()
