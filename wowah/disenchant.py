"""What an item gives when disenchanted, and what that is worth on the AH.

The result depends on the item's ITEM LEVEL, its quality and whether it is a
weapon or armor (the game's own disenchant bands; required level plays no
part). Checked against what players actually got in WoW Forever (Wowhead's
per-item disenchant counts, e.g. Precision Bow, ilvl 27: Greater Magic
Essence 76 %, Soul Dust 18 %, Large Glimmering Shard 6 % from 163 disenchants)
and the Forever disenchanting guide, whose required-level table is this
armor table shifted by 5 levels.

Forever quirk: green weapons of item level 21-30 give Greater Magic Essence,
not Astral Essence as armor does.
"""

# Material item ids.
STRANGE_DUST, SOUL_DUST, VISION_DUST, DREAM_DUST, ILLUSION_DUST = 10940, 11083, 11137, 11176, 16204
LESSER_MAGIC, GREATER_MAGIC, LESSER_ASTRAL, GREATER_ASTRAL = 10938, 10939, 10998, 11082
LESSER_MYSTIC, GREATER_MYSTIC, LESSER_NETHER, GREATER_NETHER = 11134, 11135, 11174, 11175
LESSER_ETERNAL, GREATER_ETERNAL = 16202, 16203
SMALL_GLIMMERING, LARGE_GLIMMERING, SMALL_GLOWING, LARGE_GLOWING = 10978, 11084, 11138, 11139
SMALL_RADIANT, LARGE_RADIANT, SMALL_BRILLIANT, LARGE_BRILLIANT = 11177, 11178, 14343, 14344
NEXUS_CRYSTAL = 20725

MATERIALS = {
    STRANGE_DUST: "Strange Dust", SOUL_DUST: "Soul Dust", VISION_DUST: "Vision Dust",
    DREAM_DUST: "Dream Dust", ILLUSION_DUST: "Illusion Dust",
    LESSER_MAGIC: "Lesser Magic Essence", GREATER_MAGIC: "Greater Magic Essence",
    LESSER_ASTRAL: "Lesser Astral Essence", GREATER_ASTRAL: "Greater Astral Essence",
    LESSER_MYSTIC: "Lesser Mystic Essence", GREATER_MYSTIC: "Greater Mystic Essence",
    LESSER_NETHER: "Lesser Nether Essence", GREATER_NETHER: "Greater Nether Essence",
    LESSER_ETERNAL: "Lesser Eternal Essence", GREATER_ETERNAL: "Greater Eternal Essence",
    SMALL_GLIMMERING: "Small Glimmering Shard", LARGE_GLIMMERING: "Large Glimmering Shard",
    SMALL_GLOWING: "Small Glowing Shard", LARGE_GLOWING: "Large Glowing Shard",
    SMALL_RADIANT: "Small Radiant Shard", LARGE_RADIANT: "Large Radiant Shard",
    SMALL_BRILLIANT: "Small Brilliant Shard", LARGE_BRILLIANT: "Large Brilliant Shard",
    NEXUS_CRYSTAL: "Nexus Crystal",
}

# Item level bracket -> (dust, dust qty), (essence, essence qty), shard,
# and the armor chances (dust, essence, shard) for uncommon items.
BRACKETS = [
    (5, 15, (STRANGE_DUST, 1, 2), (LESSER_MAGIC, 1, 2), None, (0.80, 0.20, 0)),
    (16, 20, (STRANGE_DUST, 2, 3), (GREATER_MAGIC, 1, 2), SMALL_GLIMMERING, (0.75, 0.20, 0.05)),
    (21, 25, (STRANGE_DUST, 4, 6), (LESSER_ASTRAL, 1, 2), SMALL_GLIMMERING, (0.75, 0.15, 0.10)),
    (26, 30, (SOUL_DUST, 1, 2), (GREATER_ASTRAL, 1, 2), LARGE_GLIMMERING, (0.75, 0.20, 0.05)),
    (31, 35, (SOUL_DUST, 2, 5), (LESSER_MYSTIC, 1, 2), SMALL_GLOWING, (0.75, 0.20, 0.05)),
    (36, 40, (VISION_DUST, 1, 2), (GREATER_MYSTIC, 1, 2), LARGE_GLOWING, (0.75, 0.20, 0.05)),
    (41, 45, (VISION_DUST, 2, 5), (LESSER_NETHER, 1, 2), SMALL_RADIANT, (0.75, 0.20, 0.05)),
    (46, 50, (DREAM_DUST, 1, 2), (GREATER_NETHER, 1, 2), LARGE_RADIANT, (0.75, 0.20, 0.05)),
    (51, 55, (DREAM_DUST, 2, 5), (LESSER_ETERNAL, 1, 2), SMALL_BRILLIANT, (0.75, 0.20, 0.05)),
    (56, 60, (ILLUSION_DUST, 1, 2), (GREATER_ETERNAL, 1, 2), LARGE_BRILLIANT, (0.75, 0.20, 0.05)),
    (61, 999, (ILLUSION_DUST, 2, 5), (GREATER_ETERNAL, 2, 3), LARGE_BRILLIANT, (0.75, 0.20, 0.05)),
]
# Green weapons: essence is the main result. Forever gives Greater Magic
# Essence where armor gives Astral.
WEAPON_ESSENCE = {21: (GREATER_MAGIC, 1, 2), 26: (GREATER_MAGIC, 1, 2)}

# Uncommon items: armor mostly gives dust, weapons mostly essence.
MAIN, SIDE, SHARD = 0.75, 0.20, 0.05
NEXUS_FROM_RARE = 0.005
ARMOR, WEAPON = "Armor", "Weapon"
WOWHEAD_CLASS = {2: WEAPON, 4: ARMOR}


# Wowhead's flags2 bit set on items the game won't disenchant (enchanter-made
# wands and rods: Greater Magic Wand, Runed Golden Rod ...). Ember Wand, a
# normal disenchantable wand, has 16388 (0x4004); Greater Magic Wand 24580 (0x6004).
NO_DISENCHANT_FLAG = 0x2000
ENCHANTING = 333


def can_disenchant(meta):
    flags = meta.get("wflags")
    if flags is not None:
        return not flags & NO_DISENCHANT_FLAG
    # Not checked on Wowhead yet: enchanter-made weapons (wands) can't be disenchanted.
    made_by_enchanter = any(r.get("sk") == ENCHANTING for r in meta.get("craft") or ())
    return not (made_by_enchanter and item_kind(meta) == WEAPON)


def item_kind(meta):
    cls = meta.get("class") or WOWHEAD_CLASS.get(meta.get("wcls"))
    return cls if cls in (ARMOR, WEAPON) else None


# Shirts and tabards can't be disenchanted (Wowhead slot ids).
NO_DE_SLOTS = {4, 19}


def level_for(meta):
    """Item level; estimated from the required level when unknown."""
    ilvl = meta.get("ilvl")
    if ilvl:
        return int(ilvl)
    req = meta.get("req")
    return int(req) + 5 if req else None


def bracket(level):
    for row in BRACKETS:
        if row[0] <= level <= row[1]:
            return row
    return BRACKETS[-1] if level > BRACKETS[-1][1] else None


def outcomes(meta):
    """[(material id, min qty, max qty, chance)] or None if it can't be disenchanted."""
    quality, kind, level = meta.get("quality"), item_kind(meta), level_for(meta)
    if (quality not in (2, 3, 4) or not kind or not level or not can_disenchant(meta)
            or meta.get("wslot") in NO_DE_SLOTS):
        return None
    row = bracket(level)
    if not row:
        return None
    lo, _hi, dust, essence, shard, (p_dust, p_ess, p_shard) = row
    if quality == 2:
        if kind == ARMOR:
            out = [(*dust, p_dust), (*essence, p_ess)]
        else:
            weapon_essence = WEAPON_ESSENCE.get(lo, essence)
            out = [(*weapon_essence, MAIN if shard else MAIN + SHARD), (*dust, SIDE)]
        if shard:
            out.append((shard, 1, 1, p_shard if kind == ARMOR else SHARD))
        return out
    if quality == 3:
        shard = shard or SMALL_GLIMMERING
        if lo >= 56:
            return [(shard, 1, 1, 1 - NEXUS_FROM_RARE), (NEXUS_CRYSTAL, 1, 1, NEXUS_FROM_RARE)]
        return [(shard, 1, 1, 1.0)]
    # Epic
    if lo >= 56:
        # Classic gives 1-2 crystals from the highest epics; in Forever players
        # report 1 (and level 61 crafted epics sell for less than 1.5 crystals).
        return [(NEXUS_CRYSTAL, 1, 1, 1.0)]
    epic_shard = {36: SMALL_RADIANT, 41: SMALL_RADIANT, 46: LARGE_RADIANT, 51: SMALL_BRILLIANT}.get(lo, shard)
    return [(epic_shard or SMALL_GLIMMERING, 2, 4, 1.0)]


# Enchanting skill needed to disenchant, by item level (Classic rules). The
# Forever guide says any item can be disenchanted from skill 1; if that is
# so, this is only shown and the player leaves the skill filter empty.
SKILL_BY_ILVL = [(20, 1), (25, 25), (30, 50), (35, 75), (40, 100), (45, 125), (50, 150), (55, 175), (60, 200)]
MAX_SKILL = 225


def skill_needed(meta):
    ilvl = meta.get("ilvl") or ((meta.get("req") or 0) + 5 if meta.get("req") else None)
    if not ilvl:
        return None
    for top, skill in SKILL_BY_ILVL:
        if ilvl <= top:
            return skill
    return MAX_SKILL


def value(results, prices, cut):
    """Expected AH value after the cut, or None when a likely material has no price."""
    total = 0.0
    for mat, lo, hi, chance in results:
        price = prices.get(mat)
        if not price:
            if chance >= 0.1:
                return None
            continue  # a rare extra (a 5 % shard) without a price only lowers the estimate
        total += chance * (lo + hi) / 2 * price * (1 - cut)
    return total
