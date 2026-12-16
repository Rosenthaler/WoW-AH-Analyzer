"""Turn stored history into dashboard data (site/data/*.json).

Run: python -m wowah.analyze
"""
import math
import os
import shutil
import sys
from datetime import datetime, timezone
from zoneinfo import ZoneInfo

from . import addon_export, disenchant, storage, suffixes
from .config import Config
from .collect import SALES_VERSION
from .wowhead import PROFESSIONS

MIN_HOURS = 12          # hourly points before an item gets recommendations
MIN_SOLD_PER_DAY = 1.0  # liquidity floor for buy/sell lists
TARGET_MARGIN = 0.15
MIN_SALES_FOR_PRICE = 5
MIN_VENDOR_ROI = 0.10
BAND_MIN = 1.5           # an item may always move +-50 % without being an outlier
BAND_MAX = 5
BAND_K = 4               # band = 4 robust standard deviations
RECENT_HOURS = 72        # window for the normal price
VENDOR_DOUBT = 0.7       # sales below 70 % of the vendor price: vendor price is wrong
VENDOR_DOUBT_SALES = 200 # ... when it sells at least this many a day
LIMITED_VENDOR = 2       # AH price this far above a vendor's: limited vendor stock
SELL_MAX = 2.0           # "sell now" only when the cheapest is at most 2x normal
MAX_ITEM_FILES = 2000
MIN_TIME_GAIN = 0.05     # best day/hour only shown when it is at least 5 % dearer
MAX_DAYS_TO_SELL = 7     # skip buys that would sit on the AH longer than this
BUY_DAYS = 2             # buy at most this many days of sales
WALL_DAYS = 1            # a "wall" of cheap supply: more than this many days of sales ...
WALL_SHARE = 0.5         # ... and more than this share of what is listed, below the normal price
MAX_CRAFTS = 600
MAX_DE_BUY = 10        # at most this many of one item to disenchant per deal
MIN_DE_ROI = 0.05      # the disenchant page lists buys that earn at least this much
MAX_DE_LIST = 20       # suggested quantity per item on the disenchant page
TREND_MIN_HOURS = 12   # hourly points needed on each side for a 24-hour trend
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


def profile(rows, tz, market, bucket, counts=None):
    """Median price relative to the item's normal price per weekday or hour.

    `counts`, if given, is filled with the number of samples per bucket."""
    groups = {}
    for r in rows:
        if price_of(r) is None or not market:
            continue
        local = datetime.fromtimestamp(r["ts"], tz=timezone.utc).astimezone(tz)
        k = local.weekday() if bucket == "weekday" else local.hour
        groups.setdefault(k, []).append(price_of(r) / market)
    size = 7 if bucket == "weekday" else 24
    if counts is not None:
        counts.extend(len(groups.get(i, ())) for i in range(size))
    return [round(median(groups[i]), 3) if i in groups else None for i in range(size)]


def best_times(values, counts, min_samples, min_buckets):
    """Cheapest and dearest bucket, and how much dearer, when the data allows it."""
    ok = [(v, i) for i, (v, n) in enumerate(zip(values, counts)) if v is not None and n >= min_samples]
    if len(ok) < min_buckets:
        return None
    lo, hi = min(ok), max(ok)
    gain = hi[0] / lo[0] - 1 if lo[0] else 0
    if gain < MIN_TIME_GAIN:
        return None
    return {"buy": lo[1], "sell": hi[1], "gain": round(gain, 3)}


def price_of(r):
    """The hour's market value; older rows only have the 10th percentile."""
    return r.get("mv") if r.get("mv") is not None else r.get("p10")


def band_width(values, ref):
    """How far from its usual price this item normally moves (a factor).

    Uses the median absolute deviation of log prices, so a few wild hours
    don't widen the band. Between BAND_MIN and BAND_MAX.
    """
    if not ref:
        return BAND_MAX
    devs = [abs(math.log(v / ref)) for v in values if v and v > 0]
    mad = median(devs) or 0
    return min(BAND_MAX, max(BAND_MIN, math.exp(BAND_K * 1.4826 * mad)))


def weighted_quantile(pairs, q):
    """The value at quantile `q` of (value, weight) pairs."""
    pairs = sorted(pairs)
    if not pairs:
        return None
    total = sum(w for _, w in pairs)
    run = 0
    for v, w in pairs:
        run += w
        if run >= total * q:
            return v
    return pairs[-1][0]


def weighted_median(pairs):
    return weighted_quantile(pairs, 0.5)


def sale_price(r):
    return r["sold_value"] / r["sold"]


def counted(r):
    """A row whose sales come from the current estimate and has some."""
    return (r.get("sv") or 0) >= SALES_VERSION and bool(r["sold"])


def cap_sales(sales, hours, priced):
    """Damp hours where far more vanished than this item usually sells.

    A seller cancelling a whole batch of cheap listings at once looks like a
    run of sales. Each hour is capped at 3x the item's 75th-percentile hour
    (zero-sale hours included), but never below one typical stack.
    """
    if not sales or hours <= 0:
        return sales
    counts = sorted([0] * max(0, hours - len(sales)) + [r["sold"] for r in sales])
    q75 = counts[min(len(counts) - 1, int(0.75 * len(counts)))]
    stacks = [r["qty"] / r["auctions"] for r in priced if r.get("auctions")]
    stack = median(stacks) if stacks else 1
    cap = max(3 * q75, stack, 1)
    out = []
    for r in sales:
        if r["sold"] > cap:
            r = {**r, "sold_value": r["sold_value"] * cap / r["sold"], "sold": cap}
        out.append(r)
    return out


def analyze_item(key, rows, last_rows_by_item, cfg, tz, sales_days, vendor=None, vendor_buy=None):
    rows = sorted(rows, key=lambda r: r["ts"])
    priced = [r for r in rows if price_of(r) is not None]
    if not priced:
        return None
    # Each item gets its own band of normal movement, learned from its history.
    # Hours outside it (someone listing a 1s item at 500g) are left out.
    all_prices = [price_of(r) for r in priced]
    ref = median(all_prices)
    width = band_width(all_prices, ref)
    lo, hi = ref / width, ref * width
    # A price that has held for most of the last three days is the new level,
    # not an outlier, so the band stretches to take it in. A lower level always
    # counts: cheap listings nobody clears are real. A higher one only counts
    # when buyers have paid it (silly listings can sit unsold for days).
    since = priced[-1]["ts"] - RECENT_HOURS * 3600
    now_prices = [price_of(r) for r in priced if r["ts"] >= since]
    if len(now_prices) >= MIN_HOURS:
        level = median(now_prices)
        if level < lo:
            lo = level / width
        elif level > hi:
            paid = sum(r["sold"] for r in rows if r["ts"] >= since and counted(r)
                       and level / width <= sale_price(r) <= level * width)
            if paid >= MIN_SALES_FOR_PRICE:
                hi = level * width
    priced = [r for r in priced if lo <= price_of(r) <= hi] or priced
    # Sales: only rows from the current estimate (relists and undercut cancels
    # not counted), and not hours whose sales averaged a price above the band.
    sales = [r for r in rows if counted(r) and sale_price(r) <= hi]
    mins = [r["min"] for r in priced]
    prices = [price_of(r) for r in priced]
    # Normal price leans on the last three days, so a lasting price change
    # (a doubled price that keeps selling, a crash that stays) is picked up
    # within days.
    recent = [price_of(r) for r in priced if r["ts"] >= since]
    recent_listed = median(recent) if len(recent) >= MIN_HOURS else None
    listed = recent_listed or median(prices)
    q25_min = quantile(mins, 0.25)
    q75_price = quantile(prices, 0.75)
    iqr = (quantile(prices, 0.75) or 0) - (quantile(prices, 0.25) or 0)
    sales = cap_sales(sales, round(sales_days * 24), priced)
    sold = sum(r["sold"] for r in sales)
    sold_value = sum(r["sold_value"] for r in sales)
    sold_per_day = sold / sales_days if sales_days else 0
    # Normal price: what it sells for, not what it is listed for. Items that
    # sit unsold at silly prices (grey boots at 172g) would otherwise look
    # like huge bargains. Use the median sale price when there are sales:
    # those of the last three days when there are enough of them, so the
    # price of a week ago doesn't outvote today's.
    recent_sales = [r for r in sales if r["ts"] >= since]
    fresh = sum(r["sold"] for r in recent_sales) >= MIN_SALES_FOR_PRICE
    sale_prices = [(sale_price(r), r["sold"]) for r in (recent_sales if fresh else sales)]
    sale_median = weighted_median(sale_prices) if fresh or sold >= MIN_SALES_FOR_PRICE else None
    if sale_median and not fresh and recent_listed:
        # Too few sales lately to say what buyers pay now. Listings that have
        # stood cheaper than the old sales for days show it is no longer that.
        sale_median = min(sale_median, recent_listed)
    market = sale_median or listed
    if vendor_buy and sale_median and sale_median > LIMITED_VENDOR * vendor_buy:
        # Buyers pay far more than the vendor price, so the vendor's stock must
        # be limited (Black Lotus at 40s): the vendor is no cap.
        vendor_buy = None
    if vendor_buy:
        # A vendor sells it: nobody pays more than that on the AH.
        market = min(market, vendor_buy)
    cut = cfg.ah_cut
    vendor = vendor or 0
    if vendor and sale_median and sale_median < VENDOR_DOUBT * vendor and sold_per_day >= VENDOR_DOUBT_SALES:
        # Hundreds of sales a day far below what a vendor would pay: nobody would do
        # that, so the stored vendor price is wrong (e.g. changed by a patch).
        vendor = 0
    # Never worth less than a vendor pays: that is the floor for reselling.
    resale = max(market * (1 - cut), vendor)
    buy_below = min(q25_min, resale / (1 + TARGET_MARGIN))
    if vendor and buy_below < vendor:
        buy_below = max(buy_below, min(q25_min, vendor - 1))
    # Sell target: what the dearer sales actually fetched, not what is listed.
    if sale_median:
        q75_sale = weighted_quantile(sale_prices, 0.75)
        sell_above = max(market, min(q75_sale, market * 1.5))
        # The dearest price buyers have really paid (90th percentile).
        sale_hi = weighted_quantile(sale_prices, 0.9)
    else:
        sale_hi = None
        sell_above = max(market, min(q75_price, market * 1.5))
    if vendor_buy:
        sell_above = min(sell_above, vendor_buy)
    reliable = sold_per_day >= MIN_SOLD_PER_DAY
    # Trend: the last day's price against the days before it.
    day_ago = priced[-1]["ts"] - 24 * 3600
    last_day = [price_of(r) for r in priced if r["ts"] > day_ago]
    before = [price_of(r) for r in priced if r["ts"] <= day_ago]
    trend = None
    if len(last_day) >= TREND_MIN_HOURS and len(before) >= TREND_MIN_HOURS and median(before):
        trend = round(median(last_day) / median(before) - 1, 3)
    wd_n, h_n = [], []
    weekday = profile(priced, tz, market, "weekday", wd_n)
    hour = profile(priced, tz, market, "hour", h_n)
    current = last_rows_by_item.get(key)
    cur_min = current["min"] if current else None
    cur_qty = current["qty"] if current else 0
    return {
        "key": key,
        "lo": lo,
        "hi": hi,
        "sale_hi": rint(sale_hi),
        "vendor_buy": vendor_buy,
        "band": round(width, 2),
        "sales": sold,
        "hours": len(priced),
        "market": rint(market),
        "buy_below": rint(buy_below),
        "sell_above": rint(sell_above),
        "volatility": round(iqr / market, 3) if market else None,
        "sold_per_day": round(sold_per_day, 2),
        "gold_per_day": rint(sold_value / sales_days) if sales_days else 0,
        "avg_qty": rint(sum(r["qty"] for r in rows) / len(rows)),
        "cur_min": cur_min,
        "cur_qty": cur_qty,
        "cur_vs_market": round(cur_min / market, 3) if cur_min and market and reliable else None,
        "resale": rint(resale),
        "vendor_ok": bool(vendor),
        "trend": trend,
        "supply_days": round(cur_qty / sold_per_day, 1) if sold_per_day and cur_qty else None,
        "best_hour": best_times(hour, h_n, 2, 16) if reliable else None,
        "best_day": best_times(weekday, wd_n, 6, 5) if reliable else None,
        "weekday": weekday,
        "hour": hour,
    }


def cheap_quantity(snapshot, key, limit):
    """Units listed at or below `limit`, and what they cost in total."""
    qty = cost = 0
    for unit, n in snapshot.get(key, ()):
        if unit is not None and unit <= limit:
            qty += n
            cost += unit * n
    return qty, cost


def is_wall(below, listed, sold_per_day):
    """After a buy: `below` units are still listed under the normal price, out
    of `listed` in all. True when that is the going price rather than a dip:
    more than WALL_DAYS of sales and most of what is for sale."""
    return below > sold_per_day * WALL_DAYS and below > WALL_SHARE * listed


# Crafts with a daily (or longer) cooldown: transmutes and a few classics.
COOLDOWN_CRAFTS = {"Mooncloth", "Refined Deeprock Salt", "Cured Rugged Hide"}
TRANSMUTED = {"Arcanite Bar", "Living Essence", "Essence of Earth", "Essence of Water", "Essence of Air",
              "Essence of Fire", "Essence of Undeath", "Elemental Fire", "Truesilver Bar", "Gold Bar",
              "Mithril Bar"}


def is_cooldown(spell, product, skill):
    return ((spell or "").startswith("Transmute") or product in COOLDOWN_CRAFTS
            or (skill == 171 and product in TRANSMUTED))


def recipe_levels():
    """{spell id: (skill level it is learned at, source letters)} from Wowhead's
    Forever profession lists (T trainer, V vendor recipe, D drop, Q quest)."""
    path = os.path.join(os.path.dirname(__file__), "recipe_levels.txt")
    out, spell = {}, 0
    with open(path) as f:
        for tok in f.read().split():
            delta, rest = tok.split(".", 1)
            spell += int(delta, 36)
            i = len(rest.rstrip("TVDQCFPX"))
            out[spell] = (int(rest[:i], 36), "".join(c for c in rest[i:] if c in "TVDQ"))
    return out


def crafting(items, names, cut):
    """Craft-and-sell result for every known recipe.

    Each reagent costs the cheaper of its vendor price and its normal AH price.
    The product is worth its resale price (AH after cut, or what a vendor
    pays). Returns (profitable crafts for the Crafting list, every recipe
    including losses for the recipe search, reagent/product info for items
    that aren't AH items).
    """
    by_id = {}
    for it in items:
        if ":" not in it["key"]:
            by_id[it["id"]] = it
    good, every, extra = [], [], {}
    levels = recipe_levels()

    def info(item_id):
        meta = names.get(str(item_id), {})
        return {k: meta.get(k) for k in ("name", "quality", "icon")}

    for pid, pmeta in names.items():
        recipes = pmeta.get("craft")
        if not recipes or not pid.isdigit():
            continue
        it = by_id.get(int(pid))
        for rec in recipes:
            rec = {**rec, "n": rec.get("n") or 1}  # a few spells list 0 made
            mats, cost, missing = [], 0, []
            for mid, count in rec["m"]:
                meta = names.get(str(mid), {})
                ah = by_id.get(mid, {}).get("market")
                vbuy = by_id[mid].get("vendor_buy") if mid in by_id else (
                    meta.get("vbuy") if meta.get("whx") and "vqty" in meta else None)
                options = [(p, src) for p, src in ((vbuy, "vendor"), (ah, "ah")) if p]
                if mid not in by_id:
                    extra[str(mid)] = info(mid)
                if not options:
                    mats.append([mid, count, None, None])
                    missing.append(mid)
                    continue
                unit, src = min(options)
                mats.append([mid, count, rint(unit), src])
                cost += unit * count
            if it:
                value, sells_to = it["resale"] * rec["n"], "ah"
            elif pmeta.get("vendor"):
                value, sells_to = pmeta["vendor"] * rec["n"], "vendor"
            else:
                value, sells_to = None, None
            complete = not missing and value is not None and cost > 0
            profit = value - cost if complete else None
            cooldown = is_cooldown(rec.get("name"), pmeta.get("name"), rec["sk"])
            sold_per_day = it["sold_per_day"] if it else 0
            crafts_per_day = sold_per_day / rec["n"]
            if cooldown:
                crafts_per_day = min(crafts_per_day, 1)  # at most one a day
            entry = {"key": pid, "skill": PROFESSIONS.get(rec["sk"], str(rec["sk"])),
                     "spell": rec["sp"], "n": rec["n"], "mats": mats, "cooldown": cooldown,
                     "learn": levels.get(rec["sp"], (None, ""))[0] or None,
                     "src": levels.get(rec["sp"], (None, ""))[1],
                     "cost": rint(cost) if not missing else None, "value": rint(value),
                     "sells_to": sells_to, "missing": missing,
                     "profit": rint(profit), "roi": round(profit / cost, 2) if complete else None,
                     "profit_day": rint(profit * min(crafts_per_day, 20)) if complete else None}
            if not it:
                extra[pid] = info(pid)
            every.append(entry)
            if (it and complete and profit > 0 and it.get("quality") != 0
                    and it["hours"] >= MIN_HOURS):
                good.append(entry)
    good.sort(key=lambda c: -c["profit_day"])
    good = good[:MAX_CRAFTS]
    every.sort(key=lambda c: (c["skill"], c["learn"] or 0))
    used = {str(m[0]) for c in good for m in c["mats"]}
    return good, every, {k: v for k, v in extra.items() if k in used and v.get("name")}, \
        {k: v for k, v in extra.items() if v.get("name")}


def add_disenchant(items, names, snapshot, cut, deals):
    """Expected disenchant value per item ("de_value", "de"), buy-to-disenchant
    deals, and the longer list for the disenchant page (returned).

    Materials are priced at their normal AH price after the cut. A deal needs
    every likely material to sell at least once a day; the page also lists
    the others, marked, and needs only MIN_DE_ROI profit."""
    page = []
    by_id = {it["id"]: it for it in items if ":" not in it["key"]}
    prices = {m: by_id[m]["market"] for m in disenchant.MATERIALS if m in by_id and by_id[m].get("market")}
    liquid = {m for m in disenchant.MATERIALS if m in by_id and by_id[m]["sold_per_day"] >= MIN_SOLD_PER_DAY}
    existing = {d["key"]: i for i, d in enumerate(deals)}
    for it in items:  # random-suffix variants disenchant like their base item
        meta = names.get(str(it["id"]), {})
        results = disenchant.outcomes(meta)
        if not results:
            continue
        value = disenchant.value(results, prices, cut)
        if not value:
            continue
        it["de"] = [[m, lo, hi, round(c, 3)] for m, lo, hi, c in results]
        it["de_value"] = rint(value)
        it["de_skill"] = disenchant.skill_needed(meta)
        cur = it["cur_min"]
        if cur is None or (it.get("vendor_buy") and cur >= it["vendor_buy"] * (1 - cut)):
            continue
        mats_ok = not any(c >= 0.2 and m not in liquid for m, _lo, _hi, c in results)
        page_limit = value / (1 + MIN_DE_ROI)
        if cur <= page_limit:
            qty, cost = cheap_quantity(snapshot, it["key"], page_limit)
            if qty:
                lots = sorted((unit, n) for unit, n in snapshot.get(it["key"], ())
                              if unit is not None and unit <= page_limit)
                take, spent = 0, 0
                for unit, n in lots:  # cheapest auctions first, whole lots
                    if take and take + n > MAX_DE_LIST:
                        break
                    take += n
                    spent += unit * n
                profit_unit = value - spent / take
                page.append({"key": it["key"], "de_value": rint(value), "limit": rint(page_limit),
                             "skill": it["de_skill"],
                             "qty_cheap": qty, "suggest_qty": take, "cost": rint(spent),
                             "profit_unit": rint(profit_unit), "profit_total": rint(profit_unit * take),
                             "roi": round(profit_unit / (spent / take), 2), "mats_ok": mats_ok,
                             "beats_ah": value > max(it["market"] * (1 - cut), it.get("vendor") or 0),
                             "mats": [[m, lo, hi, round(c, 3), prices.get(m)] for m, lo, hi, c in results]})
        if not mats_ok:
            continue
        limit = value / (1 + TARGET_MARGIN)
        if cur > limit:
            continue
        qty, cost = cheap_quantity(snapshot, it["key"], limit)
        if not qty:
            continue
        take = min(qty, MAX_DE_BUY)
        avg_cost = cost / qty
        profit_unit = value - avg_cost
        if profit_unit <= 0:
            continue
        old = existing.get(it["key"])
        if old is not None and deals[old]["profit_unit"] >= profit_unit:
            continue  # selling it on the AH (or to a vendor) pays more
        lots = sorted((unit, n) for unit, n in snapshot.get(it["key"], ()) if unit is not None and unit <= limit)[:40]
        deal = {"key": it["key"], "qty_cheap": qty, "suggest_qty": take, "limit": rint(limit),
                "lots": [list(lot) for lot in lots], "sell_net": rint(value), "sell_to": "disenchant",
                "days": None, "profit_unit": rint(profit_unit), "profit_total": rint(profit_unit * take),
                "roi": round(profit_unit / avg_cost, 2) if avg_cost else None}
        if old is not None:
            deals[old] = deal
        else:
            deals.append(deal)
    page.sort(key=lambda d: -d["profit_total"])
    return page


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
    sale_stamps = {r["ts"] for r in hourly if (r.get("sv") or 0) >= SALES_VERSION}
    # Too few hours of the current sales estimate are mostly noise (one mass
    # cancel looks like a day's trade): wait for MIN_HOURS before using them.
    sales_days = len(sale_stamps) / 24 if len(sale_stamps) >= MIN_HOURS else 0
    last_rows = {r["item"]: r for r in hourly if r["ts"] == last_ts}

    # Since random suffixes are kept apart, an item's old combined history
    # (all suffixes mixed) is dropped once its variants are tracked.
    split = {k.split(":")[0] for k in by_item if ":" in k}
    items = []
    for key, rows in by_item.items():
        if key in split and key not in last_rows:
            continue
        base = key.split(":")[0]
        meta = names.get(base, {})
        # Only Wowhead's check ("whx") says whether a vendor really sells the item.
        vendor_buy = meta.get("vbuy") if meta.get("whx") and "vqty" in meta else None
        info = analyze_item(key, rows, last_rows, cfg, tz, sales_days, meta.get("vendor"), vendor_buy)
        if not info:
            continue
        info["id"] = int(base)
        info["name"] = suffixes.name(meta.get("name") or f"Item {base}", key)
        if ":" in key:
            info["base_name"] = meta.get("name")
        info["quality"] = meta.get("quality")
        info["vendor"] = meta.get("vendor") if info.pop("vendor_ok") else None
        vendor_buy = info["vendor_buy"]  # dropped when the vendor's stock is limited
        icon = meta.get("icon")
        if icon and not icon.startswith("http"):  # bare icon name from an older cache
            icon = f"https://render.worldofwarcraft.com/classic1x-eu/icons/56/{icon}.jpg"
        info["icon"] = icon
        info["cls"] = meta.get("class")
        items.append(info)

    cut = cfg.ah_cut
    deals, sells, flips = [], [], []
    for it in items:
        if it.get("quality") == 0:
            continue  # grey junk: never a recommendation
        vendor = it.get("vendor") or 0
        cur = it["cur_min"]
        if it.get("vendor_buy") and cur is not None and cur >= it["vendor_buy"] * (1 - cut):
            continue  # a vendor sells it for about the same or less
        # Below what a vendor pays: a sure profit, however rarely it sells on the AH.
        vendor_flip = bool(vendor and cur is not None and cur < vendor)
        liquid = it["hours"] >= MIN_HOURS and it["sold_per_day"] >= MIN_SOLD_PER_DAY
        if not (liquid or vendor_flip):
            continue
        market = it["market"]
        resale = it["resale"]
        if cur is not None and (vendor_flip or cur <= it["buy_below"]):
            limit = it["buy_below"] if liquid else vendor - 1
            if vendor_flip:
                limit = max(limit, vendor - 1)
            qty, cost = cheap_quantity(snapshot, it["key"], limit)
            # Vendors buy any amount; otherwise don't buy more than ~two days of sales.
            vendor_sale = vendor >= market * (1 - cut) or not liquid
            if vendor_sale:
                resale = vendor  # rarely sells on the AH: count only on the vendor
            take = qty if vendor_sale else min(qty, max(1, round(it["sold_per_day"] * BUY_DAYS))) if qty else 0
            # Sales velocity: what is already listed below the normal price has to
            # sell before ours does. Skip buys that would pile up.
            days = below = None
            if not vendor_sale and take:
                # Everything still listed below the normal price after our buy
                # is cheaper than ours, including the cheap units we leave.
                below = cheap_quantity(snapshot, it["key"], market)[0]
                competing = max(0, below - take)
                days = round((competing + take) / it["sold_per_day"], 1)
                # A wall: most of what is left on the AH is below the normal
                # price and it is more than a day of sales. Then that is the
                # going price (a falling market), not a dip one buyer can lift.
                left = max(0, (it["cur_qty"] or 0) - take)
                if days > MAX_DAYS_TO_SELL or is_wall(competing, left, it["sold_per_day"]):
                    take = 0
            avg_cost = cost / qty if qty else cur
            profit_unit = resale - avg_cost
            # Skip vendor flips worth only a few copper.
            min_roi = MIN_VENDOR_ROI if vendor_sale else 0
            if profit_unit > 0 and take and avg_cost and profit_unit / avg_cost >= min_roi:
                # The individual cheap auctions (whole lots, cheapest first) for the budget planner.
                lots = sorted((unit, n) for unit, n in snapshot.get(it["key"], ())
                              if unit is not None and unit <= limit)[:40]
                deals.append({"key": it["key"], "qty_cheap": qty, "suggest_qty": take, "limit": rint(limit),
                              "lots": [list(lot) for lot in lots],
                              "sell_net": resale,
                              "sell_to": "vendor" if vendor_sale else "ah",
                              "days": days,
                              # Units listed under the normal price: cheaper than our resale.
                              "below": below,
                              "profit_unit": rint(profit_unit),
                              "profit_total": rint(profit_unit * take),
                              "roi": round(profit_unit / avg_cost, 2) if avg_cost else None})
        if not liquid:
            continue
        # Sell now: the cheapest listing is above what sales usually fetch, but
        # not so far above that nobody would pay it (a lone 100x listing).
        # And buyers must actually have paid about that much lately.
        if (cur is not None and it["sales"] >= MIN_SALES_FOR_PRICE and it["sell_above"] <= cur <= market * SELL_MAX
                and it["sale_hi"] and cur <= it["sale_hi"] * 1.02 and cur * (1 - cut) > vendor):
            sells.append({"key": it["key"], "premium": round(cur / market - 1, 3)})
        spread = it["sell_above"] * (1 - cut) - it["buy_below"]
        if spread > 0 and it["sell_above"] * (1 - cut) > vendor:
            flips.append({"key": it["key"], "spread": rint(spread), "best_hour": it.get("best_hour"),
                          "score": rint(spread * min(it["sold_per_day"], 20))})
    crafts, all_recipes, reagents, recipe_items = crafting(items, names, cut)
    de_buys = add_disenchant(items, names, snapshot, cut, deals)
    deals.sort(key=lambda d: -d["profit_total"])
    sells.sort(key=lambda d: -d["premium"])
    flips.sort(key=lambda d: -d["score"])

    # Market-wide patterns: when is everything cheap / when does stuff sell?
    rel = {}
    sold_by = {"weekday": [0] * 7, "hour": [0] * 24}
    markets = {it["key"]: it["market"] for it in items if it["sold_per_day"] >= MIN_SOLD_PER_DAY}
    for r in hourly:
        local = datetime.fromtimestamp(r["ts"], tz=timezone.utc).astimezone(tz)
        if (r.get("sv") or 0) >= SALES_VERSION:
            sold_by["weekday"][local.weekday()] += r["sold_value"] or 0
            sold_by["hour"][local.hour] += r["sold_value"] or 0
        m = markets.get(r["item"])
        if m and price_of(r):
            rel.setdefault(("w", local.weekday()), []).append(price_of(r) / m)
            rel.setdefault(("h", local.hour), []).append(price_of(r) / m)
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
        lo, hi = it.pop("lo", None), it.pop("hi", None)

        def clip(v, lo=lo, hi=hi):
            # Leave joke prices out of the charts too.
            return None if v is None or (hi and not lo <= v <= hi) else v
        series = {
            "hourly": [[r["ts"], clip(r["min"]), clip(price_of(r)), clip(r["median"]), r["qty"],
                        r["sold"] if (r.get("sv") or 0) >= SALES_VERSION else None] for r in rows],
            "daily": [[r["date"], clip(r["min"]), clip(price_of(r)), clip(r["median"]), r["qty"], r["sold"]]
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
        it.pop("lo", None)
        it.pop("hi", None)
        it.pop("band", None)
        it.pop("sale_hi", None)
        it.pop("weekday", None)
        it.pop("hour", None)
    summary = {
        "generated": storage.iso(now_ts),
        "last_snapshot": storage.iso(last_ts) if last_ts else None,
        "hours_of_data": len(stamps),
        "sales_hours": len(sale_stamps),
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
        "crafts": crafts,
        "de_buys": de_buys[:300],
        "reagents": reagents,
        "market_pattern": market_pattern,
    }
    storage.write_json(os.path.join(out_dir, "summary.json"), summary, compact=True)
    # Every recipe, losses included, for the recipe search (loaded on demand).
    storage.write_json(os.path.join(out_dir, "recipes.json"),
                       {"recipes": all_recipes, "items": recipe_items}, compact=True)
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
    n = addon_export.write(os.path.join(out_dir, "WoWAHData.lua"), shown, deals, sells, cut, last_ts, now_ts,
                           state.get("house_name") or state.get("house_id"), flips, de_buys, crafts, reagents)
    print(f"Wrote {n} items to the addon data file.")
    print(f"Analyzed {len(items)} items from {len(stamps)} snapshots: "
          f"{len(deals)} deals, {len(sells)} sell signals, {len(flips)} flip candidates.")


def main():
    build(Config())
    return 0


if __name__ == "__main__":
    sys.exit(main())
