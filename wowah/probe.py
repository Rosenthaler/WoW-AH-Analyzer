"""Debug helper: print what the item endpoints return. Run via the Probe workflow."""
import json
import sys

from .blizzard import ApiError, Blizzard
from .config import Config


def main():
    cfg = Config()
    api = Blizzard(cfg.client_id, cfg.client_secret, cfg.region)
    ids = sys.argv[1:] or ["2589", "10060"]
    for item_id in ids:
        for ns in ["static-forever", "static-classic1x", "static-classic", "static"]:
            try:
                data, _ = api.get(f"/data/wow/item/{item_id}", ns)
                print(f"== item {item_id} {ns}: OK")
                print(json.dumps(data, ensure_ascii=False)[:3000])
            except ApiError as err:
                print(f"== item {item_id} {ns}: HTTP {err.status}")
        for ns in ["static-forever", "static-classic1x"]:
            try:
                data, _ = api.get(f"/data/wow/media/item/{item_id}", ns)
                print(f"== media {item_id} {ns}: {json.dumps(data)[:500]}")
            except ApiError as err:
                print(f"== media {item_id} {ns}: HTTP {err.status}")


if __name__ == "__main__":
    main()
