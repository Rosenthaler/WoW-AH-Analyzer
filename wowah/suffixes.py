"""Random-suffix names ("of the Owl") by bonus list id, for WoW Forever.

Forever puts the classic random suffix in the auction item's bonus_lists.
The table (ItemBonus type 5 -> ItemNameDescription) was read from the
Forever client data on wago.tools (build 1.60.1.71309) and is stored in
suffixes.txt. Several ids share a name: they are stat tiers for different
item levels, so one item always uses the same id for a given suffix.
"""
import os

with open(os.path.join(os.path.dirname(__file__), "suffixes.txt")) as _f:
    SUFFIX = {int(k): "of " + v for k, v in (p.split("=", 1) for p in _f.read().strip().split("|"))}


def suffix_of(bonus_lists):
    """The suffix bonus id among an auction item's bonus lists, or None."""
    for b in bonus_lists or ():
        if b in SUFFIX:
            return b
    return None


def name(base_name, key):
    """Display name for a key like "9828:12720" -> "Scaled Leather Boots of the Owl"."""
    if ":" not in key:
        return base_name
    try:
        return f"{base_name} {SUFFIX[int(key.split(':', 1)[1])]}"
    except (KeyError, ValueError):
        return f"{base_name} (variant {key.split(':', 1)[1]})"
