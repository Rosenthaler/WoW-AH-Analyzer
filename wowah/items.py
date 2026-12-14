"""Item names, icons and in-game style tooltip lines.

Lookup order per item:
  1. Blizzard static-forever namespace (Forever's own data)
  2. Wowhead's Forever database (Blizzard's Forever data misses ~40 % of
     items; Classic Era has them but with different stats)
  3. Blizzard static-classic1x namespace (Classic Era)
  4. auctionhouse.fyi (name only)
"""
import json
import os
import time
import urllib.request
from concurrent.futures import ThreadPoolExecutor

from . import storage
from . import wowhead
from .blizzard import ApiError, USER_AGENT

VERSION = 4              # bump to refetch every cached item
MAX_LOOKUPS = 4000
REFRESH_DAYS = 30         # re-fetch known items this often
LOOKUP_SECONDS = 300
WORKERS = 12
QUALITY = {"POOR": 0, "COMMON": 1, "UNCOMMON": 2, "RARE": 3, "EPIC": 4, "LEGENDARY": 5, "ARTIFACT": 6, "HEIRLOOM": 7}
FOREVER, CLASSIC = "static-forever", "static-classic1x"


def _color(display):
    c = (display or {}).get("color")
    if not c:
        return None
    rgb = (c.get("r"), c.get("g"), c.get("b"))
    return None if rgb == (255, 255, 255) else "#%02x%02x%02x" % rgb


def tooltip_lines(p):
    """Turn a Blizzard preview_item into [[left, right, kind, color], ...].

    kind: plain | equip (green) | desc (yellow flavour text) | req | red
    """
    lines = []

    def add(left, right=None, kind="plain", color=None):
        if left or right:
            lines.append([left or "", right or "", kind, color])

    add((p.get("binding") or {}).get("name"))
    add(p.get("unique_equipped"))
    if p.get("is_equippable") or p.get("inventory_type", {}).get("type") not in (None, "NON_EQUIP"):
        slot = (p.get("inventory_type") or {}).get("name")
        sub = None if p.get("is_subclass_hidden") else (p.get("item_subclass") or {}).get("name")
        if slot != "Non-equippable":
            add(slot, sub)
    weapon = p.get("weapon") or {}
    if weapon:
        add((weapon.get("damage") or {}).get("display_string"),
            (weapon.get("attack_speed") or {}).get("display_string"))
        add((weapon.get("dps") or {}).get("display_string"))
    add(((p.get("armor") or {}).get("display") or {}).get("display_string"))
    add(((p.get("shield_block") or {}).get("display") or {}).get("display_string"))
    for stat in p.get("stats") or []:
        d = stat.get("display") or {}
        add(d.get("display_string"), kind="equip" if stat.get("is_equip_bonus") else "plain", color=_color(d))
    add((p.get("durability") or {}).get("display_string"))
    req = p.get("requirements") or {}
    for key in ("playable_classes", "playable_races", "level", "skill", "reputation", "ability"):
        val = req.get(key) or {}
        add(val.get("display_string"), kind="req")
    item_level = (p.get("level") or {}).get("display_string")
    if item_level:
        add(item_level)
    for spell in p.get("spells") or []:
        add(spell.get("description"), kind="equip", color=_color(spell.get("display_color") and {"color": spell["display_color"]}))
    if p.get("set"):
        add((p["set"].get("display_string") or ""), kind="desc")
    if p.get("description"):
        add(f'"{p["description"]}"', kind="desc")
    add(p.get("crafting_reagent"), kind="req")
    return lines


def _fetch_blizzard(api, item_id, namespaces=(FOREVER,)):
    for ns in namespaces:
        try:
            data, _ = api.get(f"/data/wow/item/{item_id}", ns)
        except ApiError as err:
            if err.status == 404:
                continue
            raise
        entry = {
            "name": data.get("name"),
            "quality": QUALITY.get((data.get("quality") or {}).get("type")),
            "vendor": data.get("sell_price"),
            "class": (data.get("item_class") or {}).get("name"),
            "subclass": (data.get("item_subclass") or {}).get("name"),
            "ilvl": data.get("level"),
            "req": data.get("required_level"),
            "stack": data.get("is_stackable"),
            "tt": tooltip_lines(data.get("preview_item") or {}),
            "src": ns,
        }
        try:
            media, _ = api.get(f"/data/wow/media/item/{item_id}", ns)
            for asset in media.get("assets") or []:
                if asset.get("key") == "icon":
                    entry["icon"] = asset.get("value")
        except ApiError:
            pass
        return entry
    return None


def _fetch_fyi(item_id):
    url = f"https://auctionhouse.fyi/api/v1/items/{item_id}"
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=10) as resp:
        data = json.load(resp)
    item = data.get("item") or {}
    if not item.get("n"):
        return None
    entry = {"name": item["n"], "quality": item.get("q"), "src": "auctionhouse.fyi"}
    if item.get("ic"):
        entry["icon"] = f"https://render.worldofwarcraft.com/classic1x-eu/icons/56/{item['ic']}.jpg"
    return entry


def _try(fn, *args):
    try:
        return fn(*args)
    except Exception:  # noqa: BLE001 - a missing item must never stop the run
        return None


def lookup(api, item_id, now_ts):
    entry = _try(_fetch_blizzard, api, item_id, (FOREVER,))
    if not entry or not entry.get("name"):
        wh = _try(wowhead.fetch, item_id)
        if wh:
            # Classic Era data only fills in the category; stats come from Wowhead.
            classic = _try(_fetch_blizzard, api, item_id, (CLASSIC,)) or {}
            entry = {**{k: classic.get(k) for k in ("class", "subclass", "stack", "ilvl") if classic.get(k) is not None}, **wh}
            entry.setdefault("icon", classic.get("icon"))
    if not entry or not entry.get("name"):
        entry = _try(_fetch_blizzard, api, item_id, (CLASSIC,)) or entry
    if not entry or not entry.get("name"):
        entry = _try(_fetch_fyi, item_id) or entry
    entry = entry or {}
    entry.update(tried=now_ts, v=VERSION)
    return entry


def needs_lookup(entry, now_ts):
    if not entry:
        return True
    if entry.get("name") and entry.get("v") == VERSION:
        # Refresh names, levels and tooltips now and then: patches change items.
        return now_ts - entry.get("tried", 0) > REFRESH_DAYS * 86400
    if not entry.get("name") and entry.get("v") == VERSION:
        return now_ts - entry.get("tried", 0) > 7 * 86400  # retry unknown items weekly
    return True  # old cache format


def update(api, data_dir, rows, now_ts, log=print):
    path = os.path.join(data_dir, "items.json")
    cache = storage.read_json(path, {})
    wanted, seen, ordered = [], set(), []
    # Most traded first, so the items that matter get looked up first.
    for r in sorted(rows, key=lambda r: -(r["sold"] * 10 + r["qty"])):
        base = r["item"].split(":")[0]
        if base in seen:
            continue
        seen.add(base)
        ordered.append(base)
        if needs_lookup(cache.get(base), now_ts):
            wanted.append(base)
    # Items we know nothing about first; refreshes of known items after them.
    wanted.sort(key=lambda b: bool((cache.get(b) or {}).get("name")))
    deadline = time.time() + LOOKUP_SECONDS
    batch = wanted[:MAX_LOOKUPS]
    done = 0
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        for i in range(0, len(batch), 60):
            if time.time() > deadline:
                break
            for base, entry in zip(batch[i:i + 60], pool.map(lambda b: lookup(api, b, now_ts), batch[i:i + 60])):
                old = cache.get(base) or {}
                if not entry.get("name") and old.get("name"):
                    entry = {**old, "tried": now_ts}  # keep what we had
                elif old.get("name"):
                    entry = {**old, **entry}  # a refresh keeps the vendor and recipe facts
                cache[base] = entry
                done += 1
    update_vendor_info(api, cache, now_ts, log, wanted=ordered)
    storage.write_json(path, cache)
    log(f"Items: {sum(1 for v in cache.values() if v.get('name'))} named, "
        f"{sum(1 for v in cache.values() if v.get('tt') is not None)} with tooltip, "
        f"looked up {done} of {len(wanted)} waiting")
    sources = {}
    for v in cache.values():
        sources[v.get("src")] = sources.get(v.get("src"), 0) + 1
    log(f"Item sources: {sources}")


VENDOR_SECONDS = 240
WHX_VERSION = 7  # 2: also stores crafting recipes, 3: with spell names, 4: re-check after patch,
                 # 5: Forever item level, required level and class (for disenchanting),
                 # 6: Wowhead item flags (some items can't be disenchanted), 7: slot
WHX_MAX_AGE = 7 * 86400  # Forever patches change vendor prices: re-check weekly


def _purchase_quantity(api, item_id):
    """Vendors sell some items in bundles (ammo comes 200 at a time); Wowhead's
    buyprice is for the bundle. Blizzard's item data has the bundle size."""
    for ns in (FOREVER, CLASSIC):
        try:
            data, _ = api.get(f"/data/wow/item/{item_id}", ns)
            return max(1, int(data.get("purchase_quantity") or 1))
        except ApiError as err:
            if err.status != 404:
                raise
    return 1


def update_vendor_info(api, cache, now_ts, log=print, wanted=None):
    """Ask Wowhead Forever whether a vendor sells each item, and for how much.

    Blizzard's purchase_price exists for every item, vendor-sold or not, so
    it can't tell us that. Stored as "whx" (checked time), "vbuy" (vendor
    sells it for this, else None) and a Forever-accurate "vendor" sell price.
    """
    def stale(e):
        return (e.get("whv", 1) < WHX_VERSION or (e.get("vbuy") and "vqty" not in e)
                or now_ts - (e.get("whx") or 0) > WHX_MAX_AGE)

    todo = [k for k in (wanted or cache) if k in cache and stale(cache[k])]
    # Reagents that never show up on the AH still need their vendor price.
    queued = set(todo)
    todo += [k for k, e in cache.items() if e.get("reagent") and k not in queued and stale(e)]

    def check(key):
        info = _try(wowhead.fetch_xml, key)
        if info and info["vbuy"]:
            qty = _try(_purchase_quantity, api, key)
            if qty is None:
                return None  # try again next run
            info["vqty"] = qty
        return info

    deadline = time.time() + VENDOR_SECONDS
    done = 0
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        for i in range(0, len(todo), 60):
            if time.time() > deadline:
                break
            chunk = todo[i:i + 60]
            for key, info in zip(chunk, pool.map(check, chunk)):
                entry = cache[key]
                if info is None:
                    continue  # try again next run
                entry["whx"] = now_ts
                qty = info.get("vqty") or 1
                entry["vbuy"] = info["vbuy"] / qty if info["vbuy"] else None  # price per item
                if info["vbuy"]:
                    entry["vqty"] = qty
                if info.get("vendor") is not None:
                    entry["vendor"] = info["vendor"]
                if info.get("cls") is not None:
                    entry["wcls"] = info["cls"]
                if info.get("flags2") is not None:
                    entry["wflags"] = info["flags2"]
                if info.get("slot") is not None:
                    entry["wslot"] = info["slot"]
                if info.get("req"):
                    entry["req"] = info["req"]
                if info.get("ilvl"):
                    entry["ilvl"] = info["ilvl"]
                entry["whv"] = WHX_VERSION
                craft = info.get("craft")
                if craft:
                    entry["craft"] = craft["recipes"]
                    for rid, r in craft["reagents"].items():
                        if rid not in cache and r.get("name"):
                            cache[rid] = {"name": r["name"], "quality": r["quality"],
                                          "icon": wowhead.ICON_URL.format(r["icon"]) if r.get("icon") else None,
                                          "src": "wowhead-reagent", "reagent": True}
                else:
                    entry.pop("craft", None)
                done += 1
    left = sum(1 for v in cache.values() if v.get("whv", 1) < WHX_VERSION)
    log(f"Vendor info: checked {done} items this run, {left} left, "
        f"{sum(1 for v in cache.values() if v.get('vbuy') and v.get('whx'))} sold by vendors, "
        f"{sum(1 for v in cache.values() if v.get('craft'))} craftable")
