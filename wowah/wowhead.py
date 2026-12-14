"""Item data from Wowhead's WoW Forever database (dataEnv 16).

Blizzard's static-forever namespace is missing many items, and Classic Era's
data has different stats for Forever, so Wowhead's Forever tooltips are the
best fallback. The tooltip endpoint is the one Wowhead's own tooltip script uses.
"""
import json
import urllib.request
from html.parser import HTMLParser

from .blizzard import USER_AGENT

DATA_ENV = 16  # WH.dataEnv.CLASSICPLUS, which is WoW Forever on wowhead.com/forever
ICON_URL = "https://wow.zamimg.com/images/wow/icons/large/{}.jpg"


class _TooltipParser(HTMLParser):
    """Flatten Wowhead tooltip HTML into [[left, right, kind, color], ...]."""

    def __init__(self):
        super().__init__(convert_charrefs=True)
        self.lines = []
        self.left, self.right = [], []
        self.cell = "left"
        self.kinds = []          # stack of span kinds
        self.line_kind = "plain"
        self.skip = 0            # inside the item name / sell price
        self.money = None
        self.money_parts = {}
        self.vendor = None

    def _flush(self):
        left = " ".join("".join(self.left).split())
        right = " ".join("".join(self.right).split())
        if left or right:
            self.lines.append([left, right, self.line_kind, None])
        self.left, self.right, self.cell, self.line_kind = [], [], "left", "plain"

    def handle_starttag(self, tag, attrs):
        cls = dict(attrs).get("class") or ""
        if "whtt-sellprice" in cls:
            self._flush()
            self.skip += 1
            self.money = True
            return
        if tag == "span" and self.money and cls.startswith("money"):
            self.money_parts["cur"] = cls[5:]
        if tag in ("br", "table", "tr"):
            self._flush()
        elif tag == "th":
            self.cell = "right"
        elif tag == "td":
            self.cell = "left"
        elif tag == "span":
            kind = "equip" if "q2" in cls.split() else "desc" if cls == "q" else None
            self.kinds.append(kind)
            if kind and not (self.left or self.right):
                self.line_kind = kind

    def handle_endtag(self, tag):
        if tag == "div" and self.money:
            self.skip -= 1
            self.money = None
            parts = self.money_parts
            self.vendor = parts.get("gold", 0) * 10000 + parts.get("silver", 0) * 100 + parts.get("copper", 0)
        elif tag in ("tr", "table"):
            self._flush()
        elif tag == "span" and self.kinds:
            self.kinds.pop()

    def handle_comment(self, data):
        if data == "nstart":
            self.skip += 1
        elif data == "nend":
            self.skip -= 1

    def handle_data(self, data):
        if self.money and self.money_parts.get("cur"):
            try:
                self.money_parts[self.money_parts.pop("cur")] = int(data.strip())
            except ValueError:
                pass
            return
        if self.skip:
            return
        (self.right if self.cell == "right" else self.left).append(data)


def parse_tooltip(html):
    p = _TooltipParser()
    p.feed(html or "")
    p.close()
    p._flush()
    lines = [l for l in p.lines if not l[0].startswith("Sell Price")]
    for line in lines:
        if line[0].startswith("Item Level"):
            line[2] = "desc"
    return lines, p.vendor


def fetch(item_id):
    url = f"https://nether.wowhead.com/tooltip/item/{item_id}?dataEnv={DATA_ENV}&locale=0"
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=15) as resp:
        data = json.load(resp)
    if not data.get("name") or data.get("error"):
        return None
    lines, vendor = parse_tooltip(data.get("tooltip"))
    entry = {"name": data["name"], "quality": data.get("quality"), "tt": lines, "src": "wowhead-forever"}
    if vendor:
        entry["vendor"] = vendor
    if data.get("icon"):
        entry["icon"] = ICON_URL.format(data["icon"])
    for line in lines:
        if line[0].startswith("Requires Level"):
            try:
                entry["req"] = int(line[0].split()[-1])
            except ValueError:
                pass
    return entry


VENDOR_SOURCE = 5  # Wowhead source type "Vendor"


def parse_xml(text):
    """Pull vendor facts out of Wowhead's item XML (json + jsonEquip CDATA)."""
    import re

    def block(tag):
        m = re.search(rf"<{tag}><!\[CDATA\[(.*?)\]\]></{tag}>", text, re.S)
        if not m:
            return {}
        try:
            return json.loads("{" + m.group(1) + "}")
        except ValueError:
            return {}

    info, equip = block("json"), block("jsonEquip")
    if not info and not equip:
        return None
    source = info.get("source") or []
    sold_by_vendor = VENDOR_SOURCE in source and bool(equip.get("buyprice"))
    return {
        "vbuy": equip.get("buyprice") if sold_by_vendor else None,
        "vendor": equip.get("sellprice"),
        "source": source,
        "craft": parse_recipes(text, info),
        # Forever's own item level, required level and class (2 weapon, 4 armor).
        "ilvl": info.get("level"),
        "req": info.get("reqlevel"),
        "cls": info.get("classs"),
        "flags2": info.get("flags2") or 0,
        "slot": info.get("slot"),
    }


# Wowhead skill line ids of the professions that make tradeable items.
PROFESSIONS = {
    171: "Alchemy", 164: "Blacksmithing", 185: "Cooking", 333: "Enchanting",
    202: "Engineering", 129: "First Aid", 2942: "First Aid", 165: "Leatherworking",
    186: "Mining", 197: "Tailoring",
}


def parse_recipes(text, info):
    """Recipes that make this item: [{sp, sk, n, m: [[reagent id, count], ...]}].

    The <createdBy> block lists every spell that creates the item, test spells
    included; json.sourcemore says which of them a profession teaches.
    """
    import re
    taught = {m.get("ti"): m.get("s") for m in info.get("sourcemore") or []
              if isinstance(m, dict) and m.get("t") == 6 and m.get("s") in PROFESSIONS}
    out, names = [], {}
    for sp in re.finditer(r'<spell id="(\d+)" name="([^"]*)"[^>]*?minCount="(\d+)" maxCount="(\d+)">(.*?)</spell>', text, re.S):
        spell, spell_name = int(sp.group(1)), sp.group(2)
        lo, hi, body = int(sp.group(3)), int(sp.group(4)), sp.group(5)
        if spell not in taught:
            continue
        mats = []
        for r in re.finditer(r"<reagent ([^>]*)/>", body):
            a = dict(re.findall(r'(\w+)="([^"]*)"', r.group(1)))
            if a.get("id") and a.get("count"):
                mats.append([int(a["id"]), int(a["count"])])
                names[a["id"]] = {"name": a.get("name"), "quality": int(a.get("quality") or 1), "icon": a.get("icon")}
        if mats:
            out.append({"sp": spell, "sk": taught[spell], "n": (lo + hi) / 2, "m": mats, "name": spell_name})
    return {"recipes": out, "reagents": names} if out else None


def fetch_xml(item_id):
    url = f"https://www.wowhead.com/forever/item={item_id}&xml"
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=15) as resp:
        return parse_xml(resp.read().decode("utf-8", "replace"))
