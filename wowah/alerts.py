"""Shopping list alarms: a push message to your phone when an item on
watchlist.txt is listed at or below your price.

Messages go through ntfy (https://ntfy.sh): install the ntfy app, subscribe to
a topic name only you know, and store that name as the repository secret
NTFY_TOPIC. Without the secret, alarms are only written to the job log.

You get one message when an item drops to your price. You get a new one only
after the price has been above your limit again, or when it falls a further
10 % below the price you were last told about.
"""
import os
import re
import urllib.request

from . import storage
from .suffixes import name as variant_name

NTFY_SERVER = "https://ntfy.sh"
DASHBOARD = "https://rosenthaler.github.io/WoW-AH-Analyzer/"
FURTHER_DROP = 0.9

_PRICE = re.compile(r"^(?:(\d+)g)?(?:(\d+)s)?(?:(\d+)c)?$")


def parse_price(text):
    """'80g', '1g50s', '45s', '12c' or a bare number of gold -> copper."""
    t = text.lower().replace(" ", "")
    if re.fullmatch(r"\d+(\.\d+)?", t):
        return round(float(t) * 10000)
    m = _PRICE.match(t)
    if not t or not m:
        return None
    g, s, c = (int(x or 0) for x in m.groups())
    return g * 10000 + s * 100 + c


def money(copper):
    g, rest = divmod(int(copper), 10000)
    s, c = divmod(rest, 100)
    parts = [f"{g}g" if g else "", f"{s}s" if s else "", f"{c}c" if c and not g else ""]
    return " ".join(p for p in parts if p) or "0c"


def parse_watchlist(text):
    """Lines like 'Black Lotus 80g', '13468 <= 80g' or 'Runecloth 45s x20'.
    The last word (or the word after the price) is the price; an optional
    'xN' asks for at least N units at or under the price. '#' starts a comment."""
    out = []
    for raw in text.splitlines():
        line = raw.split("#", 1)[0].strip()
        if not line:
            continue
        words = line.replace("<=", " ").replace("<", " ").replace(";", " ").split()
        min_qty = 1
        if len(words) > 1 and re.fullmatch(r"x\d+", words[-1].lower()):
            min_qty = int(words.pop()[1:])
        if len(words) < 2:
            continue
        price = parse_price(words[-1])
        # Allow a price split like "1g 50s".
        if price is not None and len(words) > 2 and parse_price(words[-2]) is not None \
                and re.fullmatch(r"\d+g", words[-2].lower()):
            price += parse_price(words.pop(-2))
        if price is None or price <= 0:
            continue
        item = " ".join(words[:-1]).strip()
        out.append({"item": item, "limit": price, "min_qty": min_qty, "line": line})
    return out


def _norm(text):
    return re.sub(r"[^a-z0-9]+", " ", (text or "").lower()).strip()


def match_keys(watch, keys, names):
    """Which auction keys a watch line means. An item id or 'id:suffix' is
    exact; a name matches the item and, without a suffix, all its variants."""
    item = watch["item"]
    if re.fullmatch(r"\d+(:\d+)?", item):
        if ":" in item:
            return [item] if item in keys else []
        return [k for k in keys if k.split(":")[0] == item]
    want = _norm(item)
    return [k for k in keys if want in (_norm(names.get(k)), _norm(names.get(k.split(":")[0])))]


def check(watchlist, flat, items, state, mv=None):
    """Return (messages to send, new state). flat = {auction: (key, unit, qty, left)}."""
    by_key = {}
    for key, unit, qty, _left in flat.values():
        if unit:
            by_key.setdefault(key, []).append((unit, qty))
    names = {}
    for key in by_key:
        base = (items.get(key.split(":")[0]) or {}).get("name")
        if base:
            names[key] = variant_name(base, key)
            names.setdefault(key.split(":")[0], base)
    new_state, messages, unknown = {}, [], []
    for w in watchlist:
        keys = match_keys(w, by_key, names)
        if not keys and not re.fullmatch(r"\d+(:\d+)?", w["item"]):
            unknown.append(w["item"])
        for key in keys:
            cheap = sorted(p for p in by_key[key] if p[0] <= w["limit"])
            qty = sum(n for _, n in cheap)
            sid = f"{key}@{w['limit']}"
            if qty < w["min_qty"]:
                continue
            best = cheap[0][0]
            last = state.get(sid)
            if last and best > last * FURTHER_DROP:
                new_state[sid] = last  # already told; wait for the price to go back up or fall further
                continue
            new_state[sid] = best
            cost = sum(u * n for u, n in cheap)
            title = f"{names.get(key, 'Item ' + key)}: {money(best)}"
            body = f"{qty} stk. til din grænse på {money(w['limit'])} eller derunder (i alt {money(cost)})."
            if mv and mv.get(key):
                body += f" Markedsværdi lige nu: {money(mv[key])}."
            messages.append({"key": key, "sid": sid, "title": title, "body": body})
    return messages, new_state, unknown


def send(topic, msg, log=print):
    base = msg["key"].split(":")[0]
    bonus = msg["key"].split(":")[1] if ":" in msg["key"] else None
    link = f"https://www.wowhead.com/forever/item={base}" + (f"?bonus={bonus}" if bonus else "")
    req = urllib.request.Request(
        f"{NTFY_SERVER}/{topic}", data=msg["body"].encode("utf-8"), method="POST",
        headers={"Title": msg["title"].encode("utf-8"), "Tags": "moneybag", "Priority": "high",
                 "Click": DASHBOARD, "Actions": f"view, Wowhead, {link}"})
    try:
        with urllib.request.urlopen(req, timeout=15) as r:
            r.read()
        return True
    except Exception as err:  # never let a push failure stop the collector
        log(f"  push failed: {err}")
        return False


def run(flat, rows, data_dir, watch_path="watchlist.txt", log=print):
    if not os.path.exists(watch_path):
        return
    with open(watch_path, encoding="utf-8") as f:
        watchlist = parse_watchlist(f.read())
    if not watchlist:
        return
    items = storage.read_json(os.path.join(data_dir, "items.json"), {})
    state_path = os.path.join(data_dir, "alerts.json")
    state = storage.read_json(state_path, {})
    mv = {r["item"]: r.get("mv") for r in rows}
    messages, new_state, unknown = check(watchlist, flat, items, state, mv)
    for name in unknown:
        log(f"Watchlist: no item named {name!r} is listed right now (check the spelling, or use the item id).")
    topic = os.environ.get("NTFY_TOPIC", "").strip()
    log(f"Watchlist: {len(watchlist)} lines, {len(messages)} new alarm(s)"
        + ("" if topic else " (NTFY_TOPIC not set: not sent)"))
    for m in messages:
        log(f"  {m['title']} | {m['body']}")
        if topic and not send(topic, m, log):
            # Try again next run.
            if m["sid"] in state:
                new_state[m["sid"]] = state[m["sid"]]
            else:
                new_state.pop(m["sid"], None)
    storage.write_json(state_path, new_state)
    if messages and os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a", encoding="utf-8") as f:
            f.write("### Watchlist\n" + "".join(f"- {m['title']}: {m['body']}\n" for m in messages))
