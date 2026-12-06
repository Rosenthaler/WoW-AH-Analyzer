"""History storage: gzipped CSV files, one per UTC day, plus small JSON state.

data/
  hourly/YYYY-MM-DD.csv.gz   one row per item per snapshot (kept hourly_retention_days)
  daily.csv.gz               one row per item per day (kept forever)
  state.json                 house, last snapshot time, Last-Modified
  last_snapshot.json.gz      auction ids of the previous snapshot (for sales estimates)
  items.json                 item id -> name/quality cache
"""
import csv
import gzip
import io
import json
import os
from datetime import datetime, timedelta, timezone

# mv = market value (TSM-style, from the cheapest 15-30 % of the quantity).
# sv = version of the sales estimate; rows without it predate the relist and
# cheapest-first checks, so their sales counts are not used.
HOURLY_FIELDS = ["ts", "item", "min", "p10", "median", "qty", "auctions", "sold", "sold_value", "mv", "sv"]
DAILY_FIELDS = ["date", "item", "min", "p10", "median", "qty", "sold", "sold_value", "snapshots", "mv"]
INT_FIELDS = {"ts", "min", "p10", "median", "qty", "auctions", "sold", "sold_value", "snapshots", "mv", "sv"}


def _path(data_dir, *parts):
    return os.path.join(data_dir, *parts)


def read_json(path, default):
    if not os.path.exists(path):
        return default
    opener = gzip.open if path.endswith(".gz") else open
    with opener(path, "rt", encoding="utf-8") as fh:
        return json.load(fh)


def write_json(path, data, compact=False):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    opener = gzip.open if path.endswith(".gz") else open
    tmp = path + ".tmp"
    with opener(tmp, "wt", encoding="utf-8") as fh:
        if compact:
            json.dump(data, fh, separators=(",", ":"))
        else:
            json.dump(data, fh, indent=1, ensure_ascii=False, sort_keys=True)
    os.replace(tmp, path)


def _read_csv_gz(path):
    if not os.path.exists(path):
        return []
    with gzip.open(path, "rt", encoding="utf-8", newline="") as fh:
        rows = []
        for row in csv.DictReader(fh):
            for key in row:
                if key in INT_FIELDS:
                    row[key] = int(row[key]) if row[key] not in ("", None) else None
            rows.append(row)
        return rows


def _write_csv_gz(path, fields, rows):
    os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
    buf = io.StringIO()
    writer = csv.DictWriter(buf, fieldnames=fields, extrasaction="ignore", lineterminator="\n")
    writer.writeheader()
    for row in rows:
        writer.writerow({k: ("" if row.get(k) is None else row.get(k)) for k in fields})
    tmp = path + ".tmp"
    # mtime=0 keeps the gzip bytes stable when the content is unchanged.
    with open(tmp, "wb") as raw, gzip.GzipFile(fileobj=raw, mode="wb", mtime=0) as gz:
        gz.write(buf.getvalue().encode("utf-8"))
    os.replace(tmp, path)


def day_of(ts):
    return datetime.fromtimestamp(ts, tz=timezone.utc).strftime("%Y-%m-%d")


def append_hourly(data_dir, rows):
    """Append snapshot rows (all with the same ts) to that day's file."""
    if not rows:
        return
    ts = rows[0]["ts"]
    path = _path(data_dir, "hourly", f"{day_of(ts)}.csv.gz")
    existing = [r for r in _read_csv_gz(path) if r["ts"] != ts]
    _write_csv_gz(path, HOURLY_FIELDS, existing + rows)


def load_hourly(data_dir, days, now_ts):
    """Rows from the last `days` days."""
    cutoff = now_ts - days * 86400
    rows = []
    folder = _path(data_dir, "hourly")
    if not os.path.isdir(folder):
        return rows
    first_day = day_of(cutoff)
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".csv.gz") or name[:10] < first_day:
            continue
        rows.extend(r for r in _read_csv_gz(os.path.join(folder, name)) if r["ts"] >= cutoff)
    return rows


def load_daily(data_dir):
    return _read_csv_gz(_path(data_dir, "daily.csv.gz"))


def _summarize_day(date, rows):
    """Daily row per item: median of hourly prices, mean qty, summed sales."""
    by_item = {}
    for r in rows:
        by_item.setdefault(r["item"], []).append(r)
    out = []
    for item, items in by_item.items():
        def med(key):
            vals = sorted(x.get(key) for x in items if x.get(key) is not None)
            return vals[len(vals) // 2] if vals else None
        out.append({
            "date": date,
            "item": item,
            "min": med("min"),
            "p10": med("p10"),
            "median": med("median"),
            "mv": med("mv"),
            "qty": round(sum(x["qty"] or 0 for x in items) / len(items)),
            "sold": sum(x["sold"] or 0 for x in items),
            "sold_value": sum(x["sold_value"] or 0 for x in items),
            "snapshots": len(items),
        })
    return out


def rebuild_daily_and_prune(data_dir, retention_days, now_ts):
    """Refresh daily summaries for every day that still has hourly files, then
    delete hourly files older than the retention window."""
    folder = _path(data_dir, "hourly")
    if not os.path.isdir(folder):
        return
    daily = {(r["date"], r["item"]): r for r in load_daily(data_dir)}
    cutoff_day = day_of(now_ts - retention_days * 86400)
    for name in sorted(os.listdir(folder)):
        if not name.endswith(".csv.gz"):
            continue
        date = name[:10]
        path = os.path.join(folder, name)
        # Only recompute recent days; older ones are already final.
        if date >= day_of(now_ts - 2 * 86400) or not any(k[0] == date for k in daily):
            for row in _summarize_day(date, _read_csv_gz(path)):
                daily[(date, row["item"])] = row
        if date < cutoff_day:
            os.remove(path)
    rows = sorted(daily.values(), key=lambda r: (r["date"], r["item"]))
    _write_csv_gz(_path(data_dir, "daily.csv.gz"), DAILY_FIELDS, rows)


def utcnow_ts():
    return int(datetime.now(tz=timezone.utc).timestamp())


def iso(ts):
    return datetime.fromtimestamp(ts, tz=timezone.utc).isoformat().replace("+00:00", "Z")


__all__ = [
    "append_hourly", "load_hourly", "load_daily", "rebuild_daily_and_prune",
    "read_json", "write_json", "utcnow_ts", "iso", "day_of", "timedelta",
]
