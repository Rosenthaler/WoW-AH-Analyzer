"""Write the analysis as a Lua file the in-game addon (WoWAHTooltip) loads.

Addons can't fetch anything from the internet, so a small sync script on the
PC downloads this file from GitHub Pages into the addon folder; the game reads
it on login or /reload.

Format (positional, to keep the file small):
    WoWAH_Data = {
      ts = <unix time of the AH snapshot>, house = "...", cut = 0.05,
      items = { [itemId] = {market, buy_below, sell_above, sold_per_day,
                            cur_min, cur_qty, vendor_buy, flag, rec, a, b, c,
                            vendor_sell, trend_pct, supply_days,
                            best_day_buy, best_day_sell, best_day_gain_pct,
                            best_hour_buy, best_hour_sell, best_hour_gain_pct,
                            de_value, de_index, de_skill}, ... },
      de = { {mat, min, max, chance_pct, mat, min, max, chance_pct, ...}, ... },
      mats = { [matId] = {name, normal price}, ... },
    }
de_value is the expected AH value of the materials after the cut; de_index
points into `de`, the shared list of disenchant outcomes; de_skill is the
Enchanting skill needed (Classic rules).
Missing values are nil. best_day_*: 0 = Monday; best_hour_*: local hour (0-23).
flag: 1 = grey junk (never recommended), 2 = a vendor sells it for about the
      same or less (never worth buying on the AH).
rec:  1 = buy (a = suggested quantity, b = buy at or below this price per unit,
          c = expected profit in total), 2 = buy to sell to a vendor (same
          fields), 3 = sell now (a = premium over normal price, in %),
          4 = buy to disenchant (same fields as 1).
"""
import os

from . import disenchant

FLAG_JUNK = 1
FLAG_VENDOR = 2
REC_BUY = 1
REC_BUY_VENDOR = 2
REC_SELL = 3
REC_BUY_DE = 4


def lua_str(s):
    s = str(s)
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n").replace("\r", "") + '"'


def lua_val(v):
    if v is None:
        return "nil"
    if isinstance(v, bool):
        return "true" if v else "false"
    if isinstance(v, float):
        return f"{v:.2f}".rstrip("0").rstrip(".") or "0"
    if isinstance(v, int):
        return str(v)
    return lua_str(v)


def item_row(it, deal, sell, cut, de_index=None):
    flag = None
    if it.get("quality") == 0:
        flag = FLAG_JUNK
    elif it.get("vendor_buy") and it.get("cur_min") is not None and it["cur_min"] >= it["vendor_buy"] * (1 - cut):
        flag = FLAG_VENDOR
    rec, extra = None, ()
    if flag is None and deal:
        rec = {"vendor": REC_BUY_VENDOR, "disenchant": REC_BUY_DE}.get(deal["sell_to"], REC_BUY)
        extra = (deal["suggest_qty"], deal.get("limit"), deal["profit_total"])
    elif flag is None and sell:
        rec = REC_SELL
        extra = (int(round(sell["premium"] * 100)),)
    row = [it.get("market"), it.get("buy_below"), it.get("sell_above"), it.get("sold_per_day"),
           it.get("cur_min"), it.get("cur_qty"), it.get("vendor_buy"), flag]
    row += [rec or None, *extra] + [None] * (3 - len(extra))
    trend = it.get("trend")
    row += [it.get("vendor") or None, None if trend is None else int(round(trend * 100)), it.get("supply_days")]
    for best in (it.get("best_day"), it.get("best_hour")):
        row += [best["buy"], best["sell"], int(round(best["gain"] * 100))] if best else [None] * 3
    if it.get("de_value"):
        row += [it["de_value"], de_index, it.get("de_skill")]
    while row and row[-1] is None:
        row.pop()
    return row


SELL_TO = {"ah": 1, "vendor": 2, "disenchant": 3}
LIST_MAX = 150


def list_lines(items, deals, sells, flips, de_buys, crafts=(), reagents=None):
    """The recommendation lists for the addon's Auction House panel.

    Each row starts with the item key (id, or "id:bonus" for random-suffix
    gear), its name and quality, then the numbers that list shows:
      buy  = qty, pay at most (per unit), profit in total, roi %, sell to (1 AH, 2 vendor, 3 disenchant),
             units listed under the normal price (AH resale only)
      sell = cheapest now, normal price, % over normal
      flip = buy below, sell above, margin per unit after the cut, sold per day
      de   = qty, pay at most, profit in total, roi %, enchanting skill needed
      craft = profession, skill level to learn (0 unknown), profit per craft, profit per day, number made,
              then the materials as id, count, unit price, 1 if bought from a vendor else 0 (repeated)
    """
    by_key = {it["key"]: it for it in items}

    def key(k):
        return int(k) if k.isdigit() else k

    def rows(name, entries, fields):
        out = [f"    {name} = {{"]
        for e in entries[:LIST_MAX]:
            it = by_key.get(e["key"])
            if not it:
                continue
            vals = [key(e["key"]), it.get("name"), it.get("quality")] + fields(e, it)
            out.append("      {" + ",".join(lua_val(v) for v in vals) + "},")
        out.append("    },")
        return out

    pct = lambda x: None if x is None else int(round(x * 100))  # noqa: E731
    out = ["  lists = {"]
    out += rows("buy", deals, lambda e, it: [e["suggest_qty"], e.get("limit"), e["profit_total"], pct(e.get("roi")),
                                              SELL_TO.get(e.get("sell_to"), 1), e.get("below")])
    out += rows("sell", sells, lambda e, it: [it.get("cur_min"), it.get("market"), pct(e["premium"])])
    out += rows("flip", flips, lambda e, it: [it.get("buy_below"), it.get("sell_above"), e["spread"], it.get("sold_per_day")])
    out += rows("de", [d for d in de_buys if d.get("mats_ok")],
                lambda e, it: [e["suggest_qty"], e["limit"], e["profit_total"], pct(e["roi"]), e.get("skill")])
    craft_rows = sorted(crafts, key=lambda c: -(c.get("profit_day") or 0))
    # No nils inside a craft row (Lua's # needs that): 0 = unknown level / unknown price / from the AH.
    out += rows("craft", craft_rows, lambda e, it: [e["skill"], e.get("learn") or 0, e["profit"], e.get("profit_day") or 0,
                                                    e.get("n") or 1]
                + [v for m in e["mats"] for v in (m[0], m[1], m[2] or 0, 1 if m[3] == "vendor" else 0)])
    # Names of the materials that aren't AH items themselves.
    names = {}
    for c in craft_rows[:LIST_MAX]:
        for m in c["mats"]:
            mid = m[0]
            it = by_key.get(str(mid))
            name = (it or {}).get("name") or (reagents or {}).get(str(mid), {}).get("name")
            if name:
                names[mid] = name
    out.append("    names = {" + ",".join(f"[{k}]={lua_val(v)}" for k, v in sorted(names.items())) + "},")
    out.append("  },")
    return out


def write(path, items, deals, sells, cut, snapshot_ts, generated_ts, house, flips=(), de_buys=(), crafts=(), reagents=None):
    deals_by = {d["key"]: d for d in deals}
    sells_by = {s["key"]: s for s in sells}
    by_id = {it["id"]: it for it in items if ":" not in it["key"]}
    lines = [
        "-- Generated by WoW-AH-Analyzer. Do not edit: the sync script overwrites it.",
        "WoWAH_Data = {",
        f"  ts = {lua_val(snapshot_ts)},",
        f"  generated = {lua_val(generated_ts)},",
        f"  house = {lua_val(house)},",
        f"  cut = {lua_val(float(cut))},",
        "  items = {",
    ]
    templates, mats, sfx = {}, set(), set()
    for it in sorted(items, key=lambda it: (it["id"], it["key"])):
        if not it.get("market"):
            continue
        de_index = None
        if it.get("de"):
            tpl = tuple(tuple(x) for x in it["de"])
            de_index = templates.setdefault(tpl, len(templates) + 1)  # Lua lists start at 1
            mats.update(x[0] for x in it["de"])
        row = item_row(it, deals_by.get(it["key"]), sells_by.get(it["key"]), cut, de_index)
        if ":" in it["key"]:  # random suffix: looked up by "itemID:bonusID"
            sfx.add(int(it["key"].split(":", 1)[1]))
            lines.append(f"    [{lua_val(it['key'])}]={{{','.join(lua_val(v) for v in row)}}},")
        else:
            lines.append(f"    [{it['id']}]={{{','.join(lua_val(v) for v in row)}}},")
    count = len(lines) - 7
    lines += ["  },", "  de = {"]
    for tpl in sorted(templates, key=templates.get):
        flat = [v for m, lo, hi, c in tpl for v in (m, lo, hi, round(c * 100, 1))]
        lines.append("    {" + ",".join(lua_val(v) for v in flat) + "},")
    lines += ["  },", "  mats = {"]
    for m in sorted(mats):
        name = disenchant.MATERIALS.get(m) or by_id.get(m, {}).get("name")
        lines.append(f"    [{m}]={{{lua_val(name)},{lua_val(by_id.get(m, {}).get('market'))}}},")
    lines += ["  },", "  sfx = {" + ",".join(f"[{b}]=true" for b in sorted(sfx)) + "},"]
    lines += list_lines(items, deals, sells, flips, de_buys, crafts, reagents or {})
    lines += ["}", ""]
    os.makedirs(os.path.dirname(path), exist_ok=True)
    tmp = path + ".tmp"
    with open(tmp, "w", encoding="utf-8", newline="\n") as f:
        f.write("\n".join(lines))
    os.replace(tmp, path)
    return count
