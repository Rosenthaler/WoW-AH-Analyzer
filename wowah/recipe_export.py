"""Build addon/WoWAHTooltip/Recipes.lua (WoWAH_Recipes) for the in-game
profession window (Professions.lua).

Input is a one-off scrape of Wowhead Forever, saved in
wowah/recipes_forever.json.gz: the profession spell lists (skill colours,
reagents, how each spell is learned) and, for every recipe item, who sells or
drops it. Wowhead's HTML pages answer 403 to GitHub Actions, so the scrape is
done by hand from a normal PC and this script runs locally:

    python -m wowah.recipe_export [items.json from the data branch]

items.json (optional) adds item names, quality and vendor prices.

Format (positional to keep it small):
    WoWAH_Recipes = {
      profs = { [skillLine] = "Name" },
      spells = { [spellId] = {skill, name, learn, yellow, green, grey, product item (0 none),
                              number made, sources ("T" trainer, "V" vendor, "D" drop,
                              "Q" quest, "X" discovery, "C" has a cooldown), trainer cost, recipe item (0 none),
                              skill points per craft, {reagent id, count, ...}} },
      items = { [itemId] = {name, quality, vendor buy price per unit, vendor sell price} },
      zones = { [zoneId] = "name" },
      learn = { [recipeItemId] = { v = {{npc, zone, alliance, cost, limited}},  -- sold by
                                   d = {{npc, zone, level, drop %}}, dn = npcs in total,
                                   q = {{quest, level, side}}, o = {{object, zone}},
                                   n = {{npc, zone}} -- sells or drops it, not known which } },
    }
alliance: 1 friendly to the Alliance, 0 neutral, -1 Horde only, -2 hostile to both, nil unknown.
"""
import gzip
import json
import os
import re
import sys

from .addon_export import lua_val
from .analyze import is_cooldown

PROFS = {171: "Alchemy", 164: "Blacksmithing", 333: "Enchanting", 202: "Engineering",
         165: "Leatherworking", 197: "Tailoring", 186: "Mining", 185: "Cooking", 129: "First Aid"}
SOURCE = {6: "T", 10: "T", 5: "V", 2: "D", 4: "Q", 7: "X"}
HERE = os.path.dirname(__file__)
SCRAPE = os.path.join(HERE, "recipes_forever.json.gz")
OUT = os.path.join(HERE, "..", "addon", "WoWAHTooltip", "Recipes.lua")
RECIPE_PREFIX = re.compile(r"^(Recipe|Pattern|Plans|Schematic|Formula|Manual|Design)\s*:\s*", re.I)


def first_number(x):
    if isinstance(x, (int, float)):
        return int(x)
    if isinstance(x, list):
        for v in x:
            n = first_number(v)
            if n is not None:
                return n
    return None


def alliance(react):
    react = react or []
    a = react[0] if len(react) > 0 else None
    h = react[1] if len(react) > 1 else None
    if a == 1:
        return 1
    if a == 0 or (a is None and h is None):
        return 0
    return -1 if h == 1 else -2


def lua_table(values):
    return "{" + ",".join(lua_val(v) if not isinstance(v, str) or not v.startswith("{") else v for v in values) + "}"


def build(scrape, items):
    spells, zones, recipe_items, sources = (scrape["spells"], scrape["zones"],
                                            scrape["recipe_items"], scrape["item_sources"])
    zones = {int(k): v for k, v in zones.items()}

    # Recipe item -> spell it teaches (from the item page, else by name).
    teaches = {}
    by_name = {}
    for s in spells:
        skill = (s.get("skill") or [0])[0]
        by_name.setdefault((skill, s["name"].lower()), s["id"])
    for rid, info in recipe_items.items():
        src = sources.get(str(rid)) or {}
        for sid in src.get("teach") or []:
            teaches.setdefault(sid, int(rid))
    for rid, info in recipe_items.items():
        name = RECIPE_PREFIX.sub("", info.get("name") or "").lower()
        for skill in PROFS:
            sid = by_name.get((skill, name))
            if sid and sid not in teaches:
                teaches[sid] = int(rid)

    out_spells, used_items, seen = {}, set(), set()
    for s in spells:
        skill = (s.get("skill") or [0])[0]
        colors = s.get("colors")
        if (skill not in PROFS or not colors or len(colors) < 4 or not colors[3] or s["id"] in seen
                or (s.get("learnedat") or 0) > 300):
            continue
        seen.add(s["id"])
        reagents = [r for r in (s.get("reagents") or []) if r and r[0]]
        if not reagents:
            continue
        creates = s.get("creates") or []
        product = creates[0] if creates else 0
        made = (creates[1] + creates[2]) / 2 if len(creates) >= 3 and creates[1] else 1
        learn = s.get("learnedat") or colors[0] or 1
        src = "".join(sorted({SOURCE[c] for c in (s.get("source") or []) if c in SOURCE}))
        rid = teaches.get(s["id"], 0)
        if rid and "V" not in src and "D" not in src and "Q" not in src:
            src += "V" if 5 in (recipe_items.get(str(rid), {}).get("source") or []) else ""
        product_name = (items.get(str(product)) or {}).get("name") if product else None
        if is_cooldown(s["name"], product_name or s["name"], skill):
            src += "C"  # daily cooldown: no good for leveling
        mats = [v for r in reagents for v in (int(r[0]), int(r[1]))]
        used_items.update(int(r[0]) for r in reagents)
        if product:
            used_items.add(product)
        if rid:
            used_items.add(rid)
        # Yellow/green/grey can never be below the learn level.
        y, g, grey = max(colors[1], learn), max(colors[2], learn), max(colors[3], learn)
        out_spells[s["id"]] = [skill, s["name"], learn, y, g, grey, product or 0, made, src,
                               s.get("trainingcost") or 0, rid, s.get("nskillup") or 1, mats]

    learn_out = {}
    used_zones = set()
    for rid in {v[10] for v in out_spells.values() if v[10]}:
        src = sources.get(str(rid)) or {}
        entry = {}
        sold = []
        for n in src.get("sold") or []:
            z = (n.get("loc") or n.get("location") or [None])[0]
            used_zones.add(z)
            stock = n.get("st", n.get("stock"))
            sold.append([n.get("n") or n.get("name"), z, alliance(n.get("r") or n.get("react")),
                         first_number(n.get("cost")) or 0, 1 if stock not in (None, -1) else 0])
        sold.sort(key=lambda v: -v[2])
        if sold:
            entry["v"] = sold[:6]
        drops = []
        for n in src.get("drop") or []:
            z = (n.get("loc") or n.get("location") or [None])[0]
            used_zones.add(z)
            count, outof = n.get("c", n.get("count")), n.get("o", n.get("outof"))
            pct = round(100.0 * count / outof, 2) if count and outof and outof > 0 else 0
            drops.append([n.get("n") or n.get("name"), z, n.get("lv") or n.get("maxlevel") or 0, pct])
        if drops:
            entry["d"] = drops[:6]
            entry["dn"] = src.get("dropTotal") or len(drops)
        quests = [[q.get("n") or q.get("name"), q.get("lv") or q.get("level") or 0, q.get("side") or 0]
                  for q in (src.get("quest") or [])][:4]
        if quests:
            entry["q"] = quests
        objs = []
        for o in (src.get("cont") or [])[:3]:
            z = (o.get("loc") or o.get("location") or [None])[0]
            used_zones.add(z)
            objs.append([o.get("n") or o.get("name"), z])
        if objs:
            entry["o"] = objs
        # Fall back on the list page's short source info. It names a few NPCs
        # but not whether they sell or drop it, unless the item has one kind.
        if not entry:
            ri = recipe_items.get(str(rid), {})
            kinds = set(ri.get("source") or [])
            key = "v" if kinds & {5} and not kinds & {2} else "d" if kinds & {2} and not kinds & {5} else "n"
            for m in ri.get("sourcemore") or ri.get("sm") or []:
                if m.get("t") == 1 and m.get("n"):
                    used_zones.add(m.get("z"))
                    row = {"v": [m["n"], m.get("z"), None, 0, 0], "d": [m["n"], m.get("z"), 0, 0],
                           "n": [m["n"], m.get("z")]}[key]
                    entry.setdefault(key, []).append(row)
                elif m.get("t") == 5 and m.get("n"):
                    entry.setdefault("q", []).append([m["n"], 0, 0])
        if entry:
            learn_out[rid] = entry

    out_items = {}
    for iid in sorted(used_items):
        meta = items.get(str(iid)) or {}
        name = meta.get("name") or (recipe_items.get(str(iid)) or {}).get("name")
        if not name:
            continue
        quality = meta.get("quality", (recipe_items.get(str(iid)) or {}).get("quality", 1))
        vbuy = meta.get("vbuy") if meta.get("whx") and "vqty" in meta else None
        out_items[iid] = [name, quality, round(vbuy) if vbuy else None, meta.get("vendor") or None]

    return out_spells, out_items, {z: zones[z] for z in used_zones if z in zones}, learn_out


def entry_lua(entry):
    parts = []
    for k in ("v", "d", "n", "q", "o"):
        if k in entry:
            parts.append(f"{k}={{" + ",".join(lua_table(row) for row in entry[k]) + "}")
    if "dn" in entry:
        parts.append(f"dn={entry['dn']}")
    return "{" + ",".join(parts) + "}"


def write(path, spells, items, zones, learn, stamp):
    lines = ["-- Generated by wowah/recipe_export.py from Wowhead Forever. Do not edit.",
             "WoWAH_Recipes = {", f"  version = {lua_val(stamp)},",
             "  profs = {" + ",".join(f"[{k}]={lua_val(v)}" for k, v in PROFS.items()) + "},",
             "  spells = {"]
    for sid in sorted(spells):
        v = spells[sid]
        mats = "{" + ",".join(str(x) for x in v[12]) + "}"
        made = int(v[7]) if float(v[7]).is_integer() else round(v[7], 2)
        lines.append(f"    [{sid}]={{" + ",".join(lua_val(x) for x in v[:7] + [made] + v[8:12]) + "," + mats + "},")
    lines += ["  },", "  items = {"]
    for iid in sorted(items):
        lines.append(f"    [{iid}]={lua_table(items[iid])},")
    lines += ["  },", "  zones = {" + ",".join(f"[{k}]={lua_val(v)}" for k, v in sorted(zones.items())) + "},",
              "  learn = {"]
    for rid in sorted(learn):
        lines.append(f"    [{rid}]={entry_lua(learn[rid])},")
    lines += ["  },", "}", ""]
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))


def main(argv):
    with gzip.open(SCRAPE, "rt", encoding="utf-8") as f:
        scrape = json.load(f)
    items = {}
    if len(argv) > 1:
        with open(argv[1], encoding="utf-8") as f:
            items = json.load(f)
    spells, its, zones, learn = build(scrape, items)
    write(OUT, spells, its, zones, learn, scrape.get("date", ""))
    print(f"{len(spells)} recipes, {len(its)} items, {len(learn)} recipe items with sources -> {OUT}")


if __name__ == "__main__":
    main(sys.argv)
