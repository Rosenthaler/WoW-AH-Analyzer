"""Turn stored history into dashboard data (site/data/*.json).

Run: python -m wowah.analyze
"""
import os
import shutil
import sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from . import storage
from .config import Config

MIN_HOURS = 12          # hourly points before an item gets recommendations
MIN_SOLD_PER_DAY = 1.0  # liquidity floor for buy/sell lists
TARGET_MARGIN = 0.15    # wanted profit on top of the AH cut
MAX_ITEM_FILES = 2000
TOOLTIP_SHARDS = 64


def quantile(values, q):
    vals = sorted(v for v in values if v is not None)
    if not vals:
        return None
    pos = (len(vals) - 1) * q
    lo = int(pos)
    hi = min(lo + 1, len(vals) - 1)
    return vals[lo] + (vals[hi] - vals[lo]) * (pos - lo)


def median(values):
    return quantile(values, 0.5)


def rint(x):
    return None if x is None else int(round(x))


def profile(rows, tz, market, bucket):
    """Median price relative to the item's normal price per weekday or hour."""
    groups = {}
    for r in rows:
        if r["p10"] is None or not market:
            continue
        local = datetime.fromtimestamp(r["ts"], tz=timezone.utc).astimezone(tz)
        k = local.weekday() if bucket == "weekday" else local.hour
        groups.setdefault(k, []).append(r["p10"] / market)
    size = 7 if bucket == "weekday" else 24
    return [round(median(groups[i]), 3) if i in groups else None for i in range(size)]


def analyze_item(key, rows, last_rows_by_item, cfg, tz, days_covered):
    rows = sorted(rows, key=lambda r: r["ts"])
    priced = [r for r in rows if r["p10"] is not None]
    if not priced:
        return None
    mins = [r["min"] for r in priced]
    p10s = [r["p10"] for r in priced]
    market = median(p10s)
    q25_min = quantile(mins, 0.25)
    q75_p10 = quantile(p10s, 0.75)
    iqr = (quantile(p10s, 0.75) or 0) - (quantile(p10s, 0.25) or 0)
    sold = sum(r["sold"] or 0 for r in rows)
    sold_value = sum(r["sold_value"] or 0 for r in rows)
    sold_per_day = sold / days_covered if days_covered else 0
    cut = cfg.ah_cut
    buy_below = min(q25_min, market * (1 - cut) / (1 + TARGET_MARGIN))
    sell_above = max(market, q75_p10)
    current = last_rows_by_item.get(key)
    cur_min = current["min"] if current else None
    cur_qty = current["qty"] if current else 0
    return {
        "key": key,
        "hours": len(priced),
        "market": rint(market),
        "buy_below": rint(buy_below),
        "sell_above": rint(sell_above),
        "volatility": round(iqr / market, 3) if market else None,
        "sold_per_day": round(sold_per_day, 2),
        "gold_per_day": rint(sold_value / days_covered) if days_covered else 0,
        "avg_qty": rint(sum(r["qty"] for r in rows) / len(rows)),
        "cur_min": cur_min,
        "cur_qty": cur_qty,
        "cur_vs_market": round(cur_min / market, 3) if cur_min and market else None,
        "weekday": profile(priced, tz, market, "weekday"),
        "hour": profile(priced, tz, market, "hour"),
    }


def cheap_quantity(snapshot, key, limit):
    """Units listed at or below `limit`, and what they cost in total."""
    qty = cost = 0
    for unit, n in snapshot.get(key, ()):
        if unit is not None and unit <= limit:
            qty += n
            cost += unit * n
    return qty, cost


def build(cfg):
    data_dir = cfg.data_dir
    now_ts = storage.utcnow_ts()
    tz = ZoneInfo(cfg.timezone)
    hourly = storage.load_hourly(data_dir, cfg.analysis_days, now_ts)
    daily = storage.load_daily(data_dir)
    names = storage.read_json(os.path.join(data_dir, "items.json"), {})
    state = storage.read_json(os.path.join(data_dir, "state.json"), {})
    snap_raw = storage.read_json(os.path.join(data_dir, "last_snapshot.json.gz"), {})
    snapshot = {}
    for k, unit, n, _left in snap_raw.get("auctions", {}).values():
        snapshot.setdefault(k, []).append((unit, n))

    by_item = {}
    for r in hourly:
        by_item.setdefault(r["item"], []).append(r)
    stamps = sorted({r["ts"] for r in hourly})
    last_ts = stamps[-1] if stamps else None
    days_covered = max(len(stamps), 1) / 24
    last_rows = {r["item"]: r for r in hourly if r["ts"] == last_ts}

    items = []
    for key, rows in by_item.items():
        info = analyze_item(key, rows, last_rows, cfg, tz, days_covered)
        if not info:
            continue
        base = key.split(":")[0]
        meta = names.get(base, {})
        info["id"] = int(base)
        info["name"] = meta.get("name") or f"Item {base}"
        if ":" in key:
            info["name"] += f" (variant {key.split(':', 1)[1]})"
        info["quality"] = meta.get("quality")
        info["vendor"] = meta.get("vendor")
        icon = meta.get("icon")
        if icon and not icon.startswith("http"):  # bare icon name from an older cache
            icon = f"https://render.worldofwarcraft.com/classic1x-eu/icons/56/{icon}.jpg"
        info["icon"] = icon
        info["cls"] = meta.get("class")
        items.append(info)

    cut = cfg.ah_cut
    deals, sells, flips = [], [], []
    for it in items:
        if it["hours"] < MIN_HOURS or it["sold_per_day"] < MIN_SOLD_PER_DAY:
            continue
        market = it["market"]
        if it["cur_min"] is not None and it["cur_min"] <= it["buy_below"]:
            qty, cost = cheap_quantity(snapshot, it["key"], it["buy_below"])
            # Don't buy more than roughly two days of sales.
            take = min(qty, max(1, round(it["sold_per_day"] * 2))) if qty else 0
            avg_cost = cost / qty if qty else it["cur_min"]
            profit_unit = market * (1 - cut) - avg_cost
            if profit_unit > 0 and take:
                # The individual cheap auctions (whole lots, cheapest first) for the budget planner.
                lots = sorted((unit, n) for unit, n in snapshot.get(it["key"], ())
                              if unit is not None and unit <= it["buy_below"])[:40]
                deals.append({"key": it["key"], "qty_cheap": qty, "suggest_qty": take,
                              "lots": [list(lot) for lot in lots],
                              "profit_unit": rint(profit_unit),
                              "profit_total": rint(profit_unit * take),
                              "roi": round(profit_unit / avg_cost, 2) if avg_cost else None})
        if it["cur_min"] is not None and it["cur_min"] >= it["sell_above"]:
            sells.append({"key": it["key"], "premium": round(it["cur_min"] / market - 1, 3)})
        spread = it["sell_above"] * (1 - cut) - it["buy_below"]
        if spread > 0:
            flips.append({"key": it["key"], "spread": rint(spread),
                          "score": rint(spread * min(it["sold_per_day"], 20))})
    deals.sort(key=lambda d: -d["profit_total"])
    sells.sort(key=lambda d: -d["premium"])
    flips.sort(key=lambda d: -d["score"])

    # Market-wide patterns: when is everything cheap / when does stuff sell?
    rel = {}
    sold_by = {"weekday": [0] * 7, "hour": [0] * 24}
    markets = {it["key"]: it["market"] for it in items if it["sold_per_day"] >= MIN_SOLD_PER_DAY}
    for r in hourly:
        local = datetime.fromtimestamp(r["ts"], tz=timezone.utc).astimezone(tz)
        sold_by["weekday"][local.weekday()] += r["sold_value"] or 0
        sold_by["hour"][local.hour] += r["sold_value"] or 0
        m = markets.get(r["item"])
        if m and r["p10"]:
            rel.setdefault(("w", local.weekday()), []).append(r["p10"] / m)
            rel.setdefault(("h", local.hour), []).append(r["p10"] / m)
    market_pattern = {
        "weekday_price": [round(median(rel[("w", i)]), 3) if ("w", i) in rel else None for i in range(7)],
        "hour_price": [round(median(rel[("h", i)]), 3) if ("h", i) in rel else None for i in range(24)],
        "weekday_sold": sold_by["weekday"],
        "hour_sold": sold_by["hour"],
    }

    site = cfg.site_dir
    out_dir = os.path.join(site, "data")
    items_dir = os.path.join(out_dir, "items")
    shutil.rmtree(items_dir, ignore_errors=True)
    os.makedirs(items_dir, exist_ok=True)

    items.sort(key=lambda it: -(it["gold_per_day"] or 0))
    daily_by_item = {}
    for r in daily:
        daily_by_item.setdefault(r["item"], []).append(r)
    for it in items[:MAX_ITEM_FILES]:
        rows = sorted(by_item[it["key"]], key=lambda r: r["ts"])
        series = {
            "hourly": [[r["ts"], r["min"], r["p10"], r["median"], r["qty"], r["sold"]] for r in rows],
            "daily": [[r["date"], r["min"], r["p10"], r["median"], r["qty"], r["sold"]]
                      for r in daily_by_item.get(it["key"], [])],
            "weekday": it["weekday"],
            "hour": it["hour"],
        }
        storage.write_json(os.path.join(items_dir, it["key"].replace(":", "_") + ".json"), series, compact=True)
        it["has_chart"] = True

    # Every item goes in the summary so search finds all of them; the
    # weekday/hour profiles live in the per-item files to keep it small.
    shown = items
    for it in items:
        it.pop("weekday", None)
        it.pop("hour", None)
    summary = {
        "generated": storage.iso(now_ts),
        "last_snapshot": storage.iso(last_ts) if last_ts else None,
        "hours_of_data": len(stamps),
        "first_snapshot": storage.iso(stamps[0]) if stamps else None,
        "house": state.get("house_name") or state.get("house_id"),
        "ruleset": state.get("ruleset_name"),
        "region": cfg.region,
        "faction": cfg.faction,
        "timezone": cfg.timezone,
        "ah_cut": cut,
        "auctions": state.get("last_auction_count"),
        "items": shown,
        "deals": deals[:300],
        "sells": sells[:100],
        "flips": flips[:100],
        "market_pattern": market_pattern,
    }
    storage.write_json(os.path.join(out_dir, "summary.json"), summary, compact=True)
    # Tooltips are split into shards (by item id) that the page loads on hover.
    shards = [{} for _ in range(TOOLTIP_SHARDS)]
    for it in shown:
        meta = names.get(str(it["id"]), {})
        shards[it["id"] % TOOLTIP_SHARDS][str(it["id"])] = {
            k: meta.get(k) for k in ("tt", "subclass", "ilvl", "req", "stack") if meta.get(k) is not None}
    tt_dir = os.path.join(out_dir, "tt")
    shutil.rmtree(tt_dir, ignore_errors=True)
    for i, shard in enumerate(shards):
        storage.write_json(os.path.join(tt_dir, f"{i}.json"), shard, compact=True)
    print(f"Analyzed {len(items)} items from {len(stamps)} snapshots: "
          f"{len(deals)} deals, {len(sells)} sell signals, {len(flips)} flip candidates.")


def main():
    build(Config())
    return 0


if __name__ == "__main__":
    sys.exit(main())
