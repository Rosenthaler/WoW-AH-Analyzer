"""Weekly check that the built-in disenchant table still matches the game.

The table in disenchant.py is game rules, not market data, so it is not
rewritten automatically from a web page (a changed page layout could silently
break every recommendation). Instead, once a week the collector compares it
with the WoW Forever disenchanting guide. If a bracket no longer lists the
same materials, it logs a warning and opens a GitHub issue (GitHub emails the
repository owner), so the table can be updated by hand.
"""
import html
import json
import os
import re
import urllib.request

from . import disenchant

GUIDE_URL = "https://www.wow-professions.com/forever/disenchanting-guide"
CHECK_EVERY = 7 * 86400
RETRY_AFTER = 86400
ISSUE_TITLE = "Disenchant-tabellen passer ikke længere med WoW Forever"
USER_AGENT = "Mozilla/5.0 (compatible; WoW-AH-Analyzer)"


def page_text(raw):
    text = re.sub(r"<(script|style)\b.*?</\1>", " ", raw, flags=re.S | re.I)
    text = html.unescape(re.sub(r"<[^>]+>", " ", text))
    return re.sub(r"\s+", " ", text)


def compare(text):
    """[(bracket, missing material names)] for brackets that don't match the page,
    or None when the page has no recognizable table at all."""
    problems, found_any = [], False
    for lo, hi, dust, essence, shard, _chances in disenchant.BRACKETS:
        # The guide lists armor results by required level, which is about
        # item level - 5: our item level 26-30 is its required level 21-25.
        lo, hi = (1, 10) if lo <= 5 else (lo - 5, min(hi - 5, 60))
        wanted = [disenchant.MATERIALS[dust[0]], disenchant.MATERIALS[essence[0]]]
        if shard:
            wanted.append(disenchant.MATERIALS[shard])
        spots = [m.end() for m in re.finditer(rf"(?<!\d){lo}\s*[-–]\s*{hi}(?!\d)", text)]
        if spots:
            found_any = True
        # The bracket matches if one of its mentions is followed by all its materials.
        best = None
        for pos in spots:
            window = text[pos:pos + 400]
            missing = [w for w in wanted if w.lower() not in window.lower()]
            if best is None or len(missing) < len(best):
                best = missing
        if best is None:
            best = wanted
        if best:
            problems.append((f"{lo}-{hi}", best))
    return problems if found_any else None


def fetch():
    req = urllib.request.Request(GUIDE_URL, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=20) as resp:
        return resp.read().decode("utf-8", "replace")


def open_issue(body, log):
    token, repo = os.environ.get("GITHUB_TOKEN"), os.environ.get("GITHUB_REPOSITORY")
    if not token or not repo:
        log("  (no GITHUB_TOKEN: issue not created)")
        return

    def call(method, path, data=None):
        req = urllib.request.Request(f"https://api.github.com/repos/{repo}{path}", method=method,
                                     data=json.dumps(data).encode() if data else None,
                                     headers={"Authorization": f"Bearer {token}", "Accept": "application/vnd.github+json",
                                              "User-Agent": USER_AGENT})
        with urllib.request.urlopen(req, timeout=20) as resp:
            return json.load(resp)

    try:
        if any(i.get("title") == ISSUE_TITLE for i in call("GET", "/issues?state=open&per_page=100")):
            log("  an issue about it is already open")
            return
        issue = call("POST", "/issues", {"title": ISSUE_TITLE, "body": body})
        log(f"  opened issue #{issue.get('number')}")
    except Exception as err:  # noqa: BLE001 - never stop the collector for this
        log(f"  could not open an issue: {err}")


def run(state, now_ts, log=print):
    if now_ts < state.get("de_check2_next", 0):
        return
    log("Checking the disenchant table against the WoW Forever guide ...")
    try:
        problems = compare(page_text(fetch()))
    except Exception as err:  # noqa: BLE001
        log(f"  could not read {GUIDE_URL}: {err}. Trying again tomorrow.")
        state["de_check2_next"] = now_ts + RETRY_AFTER
        return
    state["de_check2_next"] = now_ts + CHECK_EVERY
    if problems is None:
        log("  the guide has no table we recognize any more; check it by hand.")
        state["de_check"] = "unreadable"
        return
    if not problems:
        log(f"  all {len(disenchant.BRACKETS)} brackets match.")
        state["de_check"] = "ok"
        return
    state["de_check"] = "changed"
    lines = [f"- Krævet level {b}: guiden nævner ikke {', '.join(m)}" for b, m in problems]
    log("  differences:\n  " + "\n  ".join(lines))
    open_issue("Den ugentlige kontrol fandt forskelle mellem `wowah/disenchant.py` og "
               f"[WoW Forever disenchanting-guiden]({GUIDE_URL}):\n\n" + "\n".join(lines)
               + "\n\nTooltip og dashboard bruger stadig den gamle tabel, til den er rettet.", log)
