"""Minimal client for Blizzard's WoW: Forever Game Data API (stdlib only).

Forever has no realms. Auctions live under rulesets:
  /data/wow/ruleset/index                                  (dynamic-forever-{region})
  /data/wow/ruleset/{id}
  /data/wow/ruleset/{id}/auctions/index
  /data/wow/ruleset/{id}/auctions/{houseId}
  /data/wow/ruleset/{id}/auctions/{houseId}/commodities
The API is undocumented and has changed before, so calls try a few known
path variants and the collector logs what it finds.
"""
import base64
import gzip
import json
import time
import urllib.error
import urllib.parse
import urllib.request

USER_AGENT = "wow-ah-analyzer/1.0"


class ApiError(Exception):
    def __init__(self, status, url, body=""):
        super().__init__(f"HTTP {status} for {url} {body[:200]}")
        self.status = status


class Blizzard:
    def __init__(self, client_id, client_secret, region="eu"):
        if not client_id or not client_secret:
            raise SystemExit(
                "BLIZZARD_CLIENT_ID / BLIZZARD_CLIENT_SECRET are missing. "
                "Add them under Settings > Secrets and variables > Actions."
            )
        self.region = region
        self.host = f"https://{region}.api.blizzard.com"
        self._client_id = client_id
        self._client_secret = client_secret
        self._token = None
        self._token_expires = 0

    # -- auth -------------------------------------------------------------
    def token(self):
        if self._token and time.time() < self._token_expires - 60:
            return self._token
        creds = base64.b64encode(f"{self._client_id}:{self._client_secret}".encode()).decode()
        req = urllib.request.Request(
            "https://oauth.battle.net/token",
            data=b"grant_type=client_credentials",
            headers={
                "Authorization": f"Basic {creds}",
                "Content-Type": "application/x-www-form-urlencoded",
                "User-Agent": USER_AGENT,
            },
        )
        with urllib.request.urlopen(req, timeout=30) as resp:
            payload = json.load(resp)
        self._token = payload["access_token"]
        self._token_expires = time.time() + int(payload.get("expires_in", 3600))
        return self._token

    # -- requests ---------------------------------------------------------
    def get(self, path, namespace, params=None, retries=3):
        """Return (json, headers). Raises ApiError on 4xx."""
        query = {"namespace": f"{namespace}-{self.region}", "locale": "en_US"}
        query.update(params or {})
        url = f"{self.host}{path}?{urllib.parse.urlencode(query)}"
        last_error = None
        for attempt in range(retries):
            req = urllib.request.Request(
                url,
                headers={
                    "Authorization": f"Bearer {self.token()}",
                    "Accept-Encoding": "gzip",
                    "User-Agent": USER_AGENT,
                },
            )
            try:
                with urllib.request.urlopen(req, timeout=120) as resp:
                    raw = resp.read()
                    if resp.headers.get("Content-Encoding") == "gzip":
                        raw = gzip.decompress(raw)
                    return json.loads(raw), dict(resp.headers)
            except urllib.error.HTTPError as err:
                body = err.read().decode("utf-8", "replace")
                if err.code in (429, 500, 502, 503, 504):
                    last_error = ApiError(err.code, url, body)
                    time.sleep(2 ** attempt * 3)
                    continue
                raise ApiError(err.code, url, body) from None
            except (urllib.error.URLError, TimeoutError) as err:
                last_error = err
                time.sleep(2 ** attempt * 3)
        raise last_error

    def get_first(self, paths, namespace):
        """Try path variants in order; return (json, headers, path) of the first that works."""
        last = None
        for path in paths:
            try:
                data, headers = self.get(path, namespace)
                return data, headers, path
            except ApiError as err:
                if err.status != 404:
                    raise
                last = err
        raise last

    # -- endpoints --------------------------------------------------------
    def rulesets(self):
        data, _ = self.get("/data/wow/ruleset/index", "dynamic-forever")
        return [r["id"] for r in data.get("rulesets", [])]

    def ruleset(self, ruleset_id):
        data, _ = self.get(f"/data/wow/ruleset/{ruleset_id}", "dynamic-forever")
        return data

    def auction_houses(self, ruleset_id):
        base = f"/data/wow/ruleset/{ruleset_id}/auctions"
        data, _, _ = self.get_first([f"{base}/index", f"{base}/"], "dynamic-forever")
        return data.get("auctions", [])

    def auctions(self, ruleset_id, house_id):
        data, headers = self.get(f"/data/wow/ruleset/{ruleset_id}/auctions/{house_id}", "dynamic-forever")
        return data, headers

    def commodities(self, ruleset_id, house_id):
        try:
            data, headers = self.get(
                f"/data/wow/ruleset/{ruleset_id}/auctions/{house_id}/commodities", "dynamic-forever"
            )
        except ApiError as err:
            if err.status == 404:
                return {}, {}
            raise
        return data, headers

    def item(self, item_id):
        data, _ = self.get(f"/data/wow/item/{item_id}", "static-forever")
        return data
