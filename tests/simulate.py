"""Fill a data folder with simulated hourly snapshots and build the dashboard,
so the pipeline and the page can be checked without API access.

Usage: python tests/simulate.py /tmp/sim   (then open /tmp/sim/site/index.html via a web server)
The output is clearly fake data: item names start with "TEST".
"""
import json
import math
import os
import random
import shutil
import sys

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from wowah import analyze, collect, storage  # noqa: E402
from wowah.config import Config  # noqa: E402


def main(out):
    random.seed(7)
    shutil.rmtree(out, ignore_errors=True)
    data_dir, site_dir = os.path.join(out, "data"), os.path.join(out, "site")
    shutil.copytree(os.path.join(os.path.dirname(__file__), "..", "site"), site_dir)
    items = {str(1000 + i): (random.choice([500, 2500, 12000, 80000, 450000]), random.uniform(0.3, 3)) for i in range(60)}
    icon = ("data:image/svg+xml," + "%3Csvg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 10 10'%3E"
            "%3Crect width='10' height='10' fill='%23345'/%3E%3Ccircle cx='5' cy='5' r='3' fill='%23c93'/%3E%3C/svg%3E")
    tt = [["Binds when equipped", "", "plain", None], ["Back", "", "plain", None], ["32 Armor", "", "plain", None],
          ["+10 Stamina", "", "plain", None], ["Requires Level 44", "", "req", None],
          ["Equip: Restores 3 mana per 5 sec.", "", "equip", None], ['"Simulated flavour text."', "", "desc", None]]
    names = {k: {"name": f"TEST vare {k}", "quality": random.randint(1, 4), "tried": 0, "icon": icon,
                 "class": random.choice(["Armor", "Trade Goods", "Consumable"]), "tt": tt, "vendor": int(items[k][0] * 0.3), "vbuy": int(items[k][0] * 1.2), "v": 4}
             for k in items}
    keys = sorted(items, key=lambda k: items[k][0])
    for i, k in enumerate(keys[20:40]):
        mats = [[int(keys[i]), random.randint(1, 4)], [int(keys[i + 1]), random.randint(1, 3)], [9999, 1]]
        names[k]["craft"] = [{"sp": 50000 + i, "sk": random.choice([171, 197, 202, 165, 164]), "n": 1, "m": mats}]
    names["9999"] = {"name": "TEST tråd (forhandler)", "quality": 1, "icon": icon, "whx": 1, "vqty": 1, "vbuy": 150, "reagent": True}
    for k in names:
        names[k].setdefault("whx", 1)
        names[k].setdefault("vqty", 1)
    os.makedirs(data_dir, exist_ok=True)
    storage.write_json(os.path.join(data_dir, "items.json"), names)
    storage.write_json(os.path.join(data_dir, "state.json"), {"house_name": "SIMULERET", "last_auction_count": 0})
    now = storage.utcnow_ts()
    start = now - 10 * 86400
    live = {}
    next_id = 1
    prev = {}
    for h in range(10 * 24):
        ts = start + h * 3600
        weekday_factor = 1 + 0.08 * math.sin(2 * math.pi * (ts / 86400) / 7)
        hour_factor = 1 + 0.05 * math.sin(2 * math.pi * (ts % 86400) / 86400)
        # sales and expiry
        for aid in list(live):
            k, unit, qty, left, expires = live[aid]
            base, rate = items[k]
            if expires <= ts or random.random() < 0.08 * rate * (base / unit) ** 3:
                del live[aid]
        # new listings
        for k, (base, rate) in items.items():
            for _ in range(random.randint(0, int(3 * rate))):
                price = int(base * weekday_factor * hour_factor * random.lognormvariate(0, 0.12))
                if random.random() < 0.03:
                    price = int(price * 0.6)  # occasional cheap listing
                dur = random.choice([2, 8, 24]) * 3600
                live[next_id] = [k, price, random.choice([1, 1, 5, 20]), "VERY_LONG", ts + dur]
                next_id += 1
        for a in live.values():
            rem = a[4] - ts
            a[3] = "SHORT" if rem < 1800 else "MEDIUM" if rem < 7200 else "LONG" if rem < 43200 else "VERY_LONG"
        flat = {aid: (a[0], a[1], a[2], a[3]) for aid, a in live.items()}
        sold = collect.estimate_sales(prev, flat, 1)
        storage.append_hourly(data_dir, collect.summarize(flat, sold, ts))
        prev = flat
    storage.write_json(os.path.join(data_dir, "last_snapshot.json.gz"), {"ts": ts, "auctions": {str(k): v for k, v in prev.items()}}, compact=True)
    state = storage.read_json(os.path.join(data_dir, "state.json"), {})
    state["last_auction_count"] = len(prev)
    storage.write_json(os.path.join(data_dir, "state.json"), state)
    storage.rebuild_daily_and_prune(data_dir, 60, now)
    os.environ.update(DATA_DIR=data_dir, SITE_DIR=site_dir)
    analyze.build(Config())
    summary = json.load(open(os.path.join(site_dir, "data", "summary.json")))
    assert summary["items"], "no items analyzed"
    print("OK:", len(summary["items"]), "items,", len(summary["deals"]), "deals")


if __name__ == "__main__":
    main(sys.argv[1] if len(sys.argv) > 1 else "/tmp/wowah-sim")
