"""Hourly collector: fetch one auction house snapshot and store per-item stats.

Run: python -m wowah.collect
"""
import json
import os
import re
import sys

from . import alerts, items, static_check, storage
from .blizzard import ApiError, Blizzard
from .config import Config
from .suffixes import suffix_of

TIME_LEFT_SOLD = {"VERY_LONG", "LONG"}  # disappearing before expiry => sold (or cancelled)


def norm(text):
    return re.sub(r"[^a-z0-9]", "", (text or "").lower())


def log(*args):
    print(*args, flush=True)


# --------------------------------------------------------------------------
# Discovery: which ruleset id and house id are "EU PvP Alliance"?
# --------------------------------------------------------------------------
def pick_ruleset(api, wanted):
    ids = api.rulesets()
    named = []
    for rid in ids:
        try:
            info = api.ruleset(rid)
        except ApiError:
            continue
        name = info.get("name") or ""
        status = (info.get("status") or {}).get("type")
        named.append((rid, name))
        log(f"  ruleset {rid}: {name!r} status={status}")
    if wanted.isdigit():
        return int(wanted), dict(named).get(int(wanted), wanted)
    exact = [(rid, n) for rid, n in named if norm(n) == norm(wanted)]
    loose = [(rid, n) for rid, n in named if norm(wanted) in norm(n)]
    match = exact or sorted(loose, key=lambda x: len(x[1]))
    if not match:
        raise SystemExit(f"No ruleset matches {wanted!r}. Set RULESET to one of: {named}")
    return match[0]


def pick_house(houses, ruleset_name, faction):
    """Choose the house whose name mentions the faction (and the ruleset, if
    names carry it). Returns house id or None."""
    log("  auction houses:", json.dumps([(h.get("id"), h.get("name")) for h in houses]))
    faction_n = norm(faction)
    with_faction = [h for h in houses if faction_n in norm(h.get("name"))]
    if not with_faction:
        return None
    if len(with_faction) == 1:
        return with_faction[0]["id"]
    # Several houses for this faction: compare what is left of the name with the ruleset.
    ruleset_n = norm(ruleset_name)
    for h in with_faction:
        rest = norm(h.get("name")).replace(faction_n, "")
        if rest == ruleset_n:
            return h["id"]
    for h in sorted(with_faction, key=lambda h: len(h.get("name") or "")):
        if ruleset_n and ruleset_n in norm(h.get("name")):
            return h["id"]
    return None


# House names don't say which ruleset they belong to (five houses are all
# called "Alliance Auction House"), and every ruleset path returns all 15
# houses. Community mapping (Blizzard API forum, Nov 2026), consistent with
# auction counts: ruleset id -> (alliance, horde, neutral/Blackwater).
KNOWN_HOUSES = {
    1: (110, 113, 116),   # PvP
    2: (111, 114, 117),   # Normal
    4: (112, 115, 118),   # Hardcore
    3: (119, 120, 121),   # Roleplay
    15: (123, 124, 125),  # Roleplay PvP
}
FACTION_INDEX = {"alliance": 0, "horde": 1, "neutral": 2, "blackwater": 2}


def known_house(houses, ruleset_id, faction):
    ids = KNOWN_HOUSES.get(ruleset_id)
    idx = FACTION_INDEX.get(norm(faction))
    if ids is None or idx is None:
        return None
    hid = ids[idx]
    return hid if any(h.get("id") == hid for h in houses) else None


def discover(api, cfg, state):
    key = f"{cfg.region}/{cfg.ruleset}/{cfg.faction}/{cfg.house_id}"
    if state.get("house_key") == key:
        return state["ruleset_id"], state["house_id"], state.get("house_name")
    log("Discovering ruleset and auction house ...")
    ruleset_id, ruleset_name = pick_ruleset(api, cfg.ruleset)
    houses = api.auction_houses(ruleset_id)
    if cfg.house_id:
        house_id = int(cfg.house_id)
    else:
        house_id = pick_house(houses, ruleset_name, cfg.faction)
        if house_id is None:
            house_id = known_house(houses, ruleset_id, cfg.faction)
        if house_id is None:
            raise SystemExit(
                "Could not tell which auction house is "
                f"{ruleset_name} {cfg.faction}. Look at the list above and set the "
                "repository variable HOUSE_ID to the right id."
            )
    house_name = next((h.get("name") for h in houses if h.get("id") == house_id), None)
    log(f"Using ruleset {ruleset_id} ({ruleset_name}), house {house_id} ({house_name})")
    state.update(house_key=key, ruleset_id=ruleset_id, house_id=house_id,
                 house_name=house_name, ruleset_name=ruleset_name)
    return ruleset_id, house_id, house_name


# --------------------------------------------------------------------------
# Snapshot -> per-item stats
# --------------------------------------------------------------------------
def item_key(item):
    """Item id, plus the random suffix for gear like "... of the Owl" (their
    prices differ hugely). Other bonus lists are ignored: keying by all of
    them split items into ~29k keys and made the history too big."""
    suffix = suffix_of(item.get("bonus_lists"))
    return f"{item['id']}:{suffix}" if suffix else str(item["id"])


def flatten(auctions_json, commodities_json):
    """Return {auction_id: (key, unit_price or None, qty, time_left)}."""
    out = {}
    for a in auctions_json.get("auctions") or []:
        qty = a.get("quantity") or 1
        if "unit_price" in a:
            unit = a["unit_price"]
        elif a.get("buyout"):
            unit = a["buyout"] // qty
        else:
            unit = None  # bid-only
        out[a["id"]] = (item_key(a["item"]), unit, qty, a.get("time_left"))
    for a in commodities_json.get("auctions") or []:
        out[a["id"]] = (item_key(a["item"]), a.get("unit_price"), a.get("quantity") or 1, a.get("time_left"))
    return out


def weighted_quantile(pairs, q):
    """pairs: sorted [(price, qty)]; price at which cumulative qty reaches q."""
    total = sum(n for _, n in pairs)
    target = q * total
    run = 0
    for price, n in pairs:
        run += n
        if run >= target:
            return price
    return pairs[-1][0]


# A listing priced this many times above the item's typical listing (the
# quantity-weighted 25th percentile) is treated as a joke price: it is left
# out of the price stats, and its disappearance is not counted as a sale.
OUTLIER_LISTING = 8
OUTLIER_SALE = 3          # a vanished auction above 3x market value was not bought
CHEAPEST_SLACK = 1.05     # buyers take the cheapest first: see estimate_sales
SALES_VERSION = 2


def market_value(prices):
    """TSM-style market value from sorted [(unit, qty)].

    Take the cheapest 15 % of the quantity, then up to 30 % unless the price
    jumps more than 20 % from one listing to the next. Of those, drop prices
    more than 1.5 standard deviations from the mean and average the rest.
    """
    if not prices:
        return None
    total = sum(n for _, n in prices)
    picked, run, last = [], 0, None
    for unit, n in prices:
        if run >= 0.15 * total and (run >= 0.30 * total or (last and unit > last * 1.2)):
            break
        picked.append((unit, n))
        run += n
        last = unit
    qty = sum(n for _, n in picked)
    mean = sum(u * n for u, n in picked) / qty
    sd = (sum(n * (u - mean) ** 2 for u, n in picked) / qty) ** 0.5
    kept = [(u, n) for u, n in picked if abs(u - mean) <= 1.5 * sd] or picked
    return round(sum(u * n for u, n in kept) / sum(n for _, n in kept))
MIN_LISTINGS_FOR_FILTER = 3


def _listings(flat):
    by_item = {}
    for key, unit, qty, _left in flat.values():
        if unit:
            by_item.setdefault(key, []).append((unit, qty))
    return {key: sorted(p) for key, p in by_item.items()}


def clean_listings(prices):
    """Drop joke listings (far above the quantity-weighted 25th percentile)."""
    if len(prices) >= MIN_LISTINGS_FOR_FILTER:
        ref = weighted_quantile(prices, 0.25)
        prices = [p for p in prices if p[0] <= OUTLIER_LISTING * ref]
    return prices


def reference_prices(flat):
    """{key: market value} for every listed item, joke listings left out."""
    return {key: market_value(clean_listings(p)) for key, p in _listings(flat).items()}


def estimate_sales(prev, curr, gap_hours):
    """{key: (qty, value)} sold since the previous snapshot."""
    sold = {}
    if not prev or gap_hours > 3:
        return sold
    ref = reference_prices(prev)
    # Buyers take the cheapest auctions. An auction that vanished while a
    # cheaper one is still up was most likely cancelled (undercut), not bought.
    cheapest = {key: p[0][0] for key, p in _listings(curr).items()}
    # Sellers cancel and relist to undercut. A vanished auction matched by a new
    # one for the same item and stack size is most likely that, not a sale.
    fresh = {}
    for aid, (key, _unit, qty, _left) in curr.items():
        if aid not in prev:
            fresh[(key, qty)] = fresh.get((key, qty), 0) + 1
    for aid, (key, unit, qty, left) in prev.items():
        if unit and ref.get(key) and unit > OUTLIER_SALE * ref[key]:
            continue  # a joke price vanishing is a cancel or expiry, not a sale
        now = curr.get(aid)
        if now is None:
            if fresh.get((key, qty)):
                fresh[(key, qty)] -= 1
                continue
            if unit and key in cheapest and unit > cheapest[key] * CHEAPEST_SLACK:
                continue
            if left in TIME_LEFT_SOLD or (left == "MEDIUM" and gap_hours <= 1.5):
                gone = qty
            else:
                continue
        elif now[2] < qty:
            gone = qty - now[2]
        else:
            continue
        if unit is None:
            continue
        s = sold.setdefault(key, [0, 0])
        s[0] += gone
        s[1] += gone * unit
    return sold


def summarize(flat, sold, ts):
    by_item = {}
    for key, unit, qty, _left in flat.values():
        entry = by_item.setdefault(key, {"prices": [], "qty": 0, "auctions": 0})
        entry["qty"] += qty
        entry["auctions"] += 1
        if unit:
            entry["prices"].append((unit, qty))
    rows = []
    for key in set(by_item) | set(sold):
        entry = by_item.get(key, {"prices": [], "qty": 0, "auctions": 0})
        prices = clean_listings(sorted(entry["prices"]))
        s = sold.get(key, (0, 0))
        rows.append({
            "ts": ts,
            "item": key,
            "min": prices[0][0] if prices else None,
            "p10": weighted_quantile(prices, 0.10) if prices else None,
            "median": weighted_quantile(prices, 0.50) if prices else None,
            "qty": entry["qty"],
            "auctions": entry["auctions"],
            "sold": s[0],
            "sold_value": s[1],
            "mv": market_value(prices),
            "sv": SALES_VERSION,
        })
    return sorted(rows, key=lambda r: r["item"])


# --------------------------------------------------------------------------
def main():
    cfg = Config()
    data_dir = cfg.data_dir
    os.makedirs(data_dir, exist_ok=True)
    state_path = os.path.join(data_dir, "state.json")
    state = storage.read_json(state_path, {})
    api = Blizzard(cfg.client_id, cfg.client_secret, cfg.region)

    ruleset_id, house_id, _ = discover(api, cfg, state)
    static_check.run(state, storage.utcnow_ts(), log)
    storage.write_json(state_path, state)

    auctions, headers = api.auctions(ruleset_id, house_id)
    commodities, _ = api.commodities(ruleset_id, house_id)
    last_modified = headers.get("Last-Modified")
    if last_modified and last_modified == state.get("last_modified"):
        log(f"Auction data unchanged since {last_modified}; nothing new to store.")
        return 0

    now_ts = storage.utcnow_ts()
    flat = flatten(auctions, commodities)
    log(f"Snapshot: {len(flat)} auctions, {len({v[0] for v in flat.values()})} distinct items")
    if not flat:
        log("Empty snapshot (house may be down); skipping.")
        return 0

    prev_path = os.path.join(data_dir, "last_snapshot.json.gz")
    prev_raw = storage.read_json(prev_path, {})
    prev = {int(k): tuple(v) for k, v in prev_raw.get("auctions", {}).items()}
    gap = (now_ts - prev_raw.get("ts", 0)) / 3600 if prev_raw else 99
    if prev and prev.keys() == flat.keys():
        # Blizzard refreshes the data roughly once an hour; same auctions = same snapshot.
        log("Auction data identical to the previous snapshot; nothing new to store.")
        items.update(api, data_dir, summarize(flat, {}, now_ts), now_ts, log)  # use the time for item lookups
        state.update(last_modified=last_modified)
        storage.write_json(state_path, state)
        return 0
    sold = estimate_sales(prev, flat, gap)

    rows = summarize(flat, sold, now_ts)
    storage.append_hourly(data_dir, rows)
    storage.write_json(prev_path, {"ts": now_ts, "auctions": {str(k): v for k, v in flat.items()}}, compact=True)
    storage.rebuild_daily_and_prune(data_dir, cfg.hourly_retention_days, now_ts)

    items.update(api, data_dir, rows, now_ts, log)
    alerts.run(flat, rows, data_dir, log=log)

    state.update(last_modified=last_modified, last_snapshot=now_ts,
                 last_auction_count=len(flat), region=cfg.region, faction=cfg.faction)
    storage.write_json(state_path, state)
    log(f"Stored {len(rows)} item rows; estimated {sum(s[0] for s in sold.values())} units sold since last snapshot.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
