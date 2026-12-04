"""Settings, read from environment variables so GitHub Actions can set them.

REGION        eu / us / kr / tw                      (default: eu)
RULESET       ruleset name or id to look for         (default: pvp)
FACTION       alliance / horde / neutral             (default: alliance)
HOUSE_ID      skip discovery and use this house id   (optional)
DATA_DIR      where history is stored                (default: data)
SITE_DIR      where the dashboard is written         (default: site)
TIMEZONE      time zone for weekday/hour patterns    (default: Europe/Copenhagen)
AH_CUT        auction house cut on a sale            (default: 0.05)
"""
import os
from dataclasses import dataclass, field


def _env(name, default):
    value = os.environ.get(name, "").strip()
    return value if value else default


@dataclass
class Config:
    region: str = field(default_factory=lambda: _env("REGION", "eu").lower())
    ruleset: str = field(default_factory=lambda: _env("RULESET", "pvp").lower())
    faction: str = field(default_factory=lambda: _env("FACTION", "alliance").lower())
    house_id: str = field(default_factory=lambda: _env("HOUSE_ID", ""))
    data_dir: str = field(default_factory=lambda: _env("DATA_DIR", "data"))
    site_dir: str = field(default_factory=lambda: _env("SITE_DIR", "site"))
    timezone: str = field(default_factory=lambda: _env("TIMEZONE", "Europe/Copenhagen"))
    ah_cut: float = field(default_factory=lambda: float(_env("AH_CUT", "0.05")))
    client_id: str = field(default_factory=lambda: os.environ.get("BLIZZARD_CLIENT_ID", ""))
    client_secret: str = field(default_factory=lambda: os.environ.get("BLIZZARD_CLIENT_SECRET", ""))
    # How long hourly rows are kept before only the daily summary remains.
    hourly_retention_days: int = 30
    # How many hours of history the analysis looks at.
    analysis_days: int = 14
