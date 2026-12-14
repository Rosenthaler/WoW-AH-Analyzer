"""Debug helper: print what the item endpoints return. Run via the Probe workflow.

Ids prefixed "wh" print Wowhead's item XML (created-by recipes) and the
tooltip of each recipe spell instead.
"""
import json
import re
import sys
import urllib.request

from .blizzard import ApiError, Blizzard
from .config import Config
from .wowhead import USER_AGENT


def _get(url):
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=15) as resp:
        return resp.read().decode("utf-8", "replace")


def wowhead(item_id):
    text = _get(f"https://www.wowhead.com/forever/item={item_id}&xml")
    m = re.search(r"<createdBy>.*?</createdBy>", text, re.S)
    print(f"== wowhead xml {item_id}: {m.group(0)[:3000] if m else 'no createdBy'}")
    for tag in ("json", "jsonEquip"):
        b = re.search(rf"<{tag}><!\[CDATA\[(.*?)\]\]>", text, re.S)
        print(f"   {tag}: {b.group(1)[:600] if b else None}")
    for spell in re.findall(r'<spell id="(\d+)"', text)[:3]:
        print(f"== spell {spell}: {_get(f'https://nether.wowhead.com/tooltip/spell/{spell}?dataEnv=16&locale=0')[:1500]}")


def page(item_id):
    text = _get(f"https://www.wowhead.com/forever/item={item_id}")
    for m in re.finditer(r"created-by", text):
        print(f"== page {item_id} @{m.start()}: {text[max(0, m.start() - 200):m.start() + 2500]}")
        break
    for key in ("learnedat", "colors", "skill\":"):
        i = text.find(key)
        print(f"   {key}: {text[max(0, i - 300):i + 300] if i >= 0 else None}")


def disenchanting(item_id):
    """The 'Disenchanting' tab on Wowhead's item page (observed results)."""
    try:
        text = _get(f"https://www.wowhead.com/forever/item={item_id}")
    except Exception as err:  # noqa: BLE001
        print(f"== de {item_id}: {err}")
        return
    i = text.find("id: 'disenchanting'")
    if i < 0:
        i = text.find('"disenchanting"')
    print(f"== de {item_id} ({len(text)} bytes) @{i}: {text[max(0, i - 300):i + 2500] if i >= 0 else None}")


def main():
    ids = sys.argv[1:] or ["2589", "10060"]
    if all(i.startswith(("wh", "pg", "de")) for i in ids):
        for i in ids:
            {"wh": wowhead, "pg": page, "de": disenchanting}[i[:2]](i[2:])
        return
    cfg = Config()
    api = Blizzard(cfg.client_id, cfg.client_secret, cfg.region)
    if ids[0].startswith("auc"):
        # Raw auction item objects for these item ids (variants, suffixes ...).
        from collections import Counter
        from .collect import KNOWN_HOUSES  # noqa: F401
        data, _ = api.auctions(1, 110)
        want = {int(i) for i in ids[1:]}
        keys = Counter()
        for a in data.get("auctions") or []:
            keys.update(a["item"].keys())
            if a["item"]["id"] in want:
                print(json.dumps(a)[:400])
        print("item fields over all auctions:", dict(keys))
        return
    for item_id in ids:
        if item_id.startswith("wh"):
            wowhead(item_id[2:])
            continue
        for ns in ["static-forever", "static-classic1x", "static-classic", "static"]:
            try:
                data, _ = api.get(f"/data/wow/item/{item_id}", ns)
                print(f"== item {item_id} {ns}: OK")
                print(json.dumps(data, ensure_ascii=False)[:3000])
            except ApiError as err:
                print(f"== item {item_id} {ns}: HTTP {err.status}")
        for ns in ["static-forever", "static-classic1x"]:
            try:
                data, _ = api.get(f"/data/wow/media/item/{item_id}", ns)
                print(f"== media {item_id} {ns}: {json.dumps(data)[:500]}")
            except ApiError as err:
                print(f"== media {item_id} {ns}: HTTP {err.status}")


if __name__ == "__main__":
    main()
