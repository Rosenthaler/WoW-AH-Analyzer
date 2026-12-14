"""What an item gives when disenchanted, and what that is worth on the AH.

WoW Forever disenchant results depend on the item's required level, its
quality and whether it is a weapon or armor. Any enchanter can disenchant any
item (no skill requirement in Forever).

Sources: wow-professions.com Forever disenchanting guide (required-level
brackets, materials, quantities) and warcraft.wiki.gg "Disenchanting tables"
(chances, epic quantities). Mastercraft's player-reported results in game
match (e.g. required level 26 armor: Soul Dust 2-5, Lesser Mystic Essence 1-2,
Small Glowing Shard).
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

# Required level bracket -> (dust, dust qty), (essence, essence qty), shard.
BRACKETS = [
    (1, 10, (STRANGE_DUST, 1, 2), (LESSER_MAGIC, 1, 2), None),
    (11, 15, (STRANGE_DUST, 2, 3), (GREATER_MAGIC, 1, 2), SMALL_GLIMMERING),
    (16, 20, (STRANGE_DUST, 4, 6), (LESSER_ASTRAL, 1, 2), SMALL_GLIMMERING),
    (21, 25, (SOUL_DUST, 1, 2), (GREATER_ASTRAL, 1, 2), LARGE_GLIMMERING),
    (26, 30, (SOUL_DUST, 2, 5), (LESSER_MYSTIC, 1, 2), SMALL_GLOWING),
    (31, 35, (VISION_DUST, 1, 2), (GREATER_MYSTIC, 1, 2), LARGE_GLOWING),
    (36, 40, (VISION_DUST, 2, 5), (LESSER_NETHER, 1, 2), SMALL_RADIANT),
    (41, 45, (DREAM_DUST, 1, 2), (GREATER_NETHER, 1, 2), LARGE_RADIANT),
    (46, 50, (DREAM_DUST, 2, 5), (LESSER_ETERNAL, 1, 2), SMALL_BRILLIANT),
    (51, 55, (ILLUSION_DUST, 1, 2), (GREATER_ETERNAL, 1, 2), LARGE_BRILLIANT),
    (56, 60, (ILLUSION_DUST, 2, 5), (GREATER_ETERNAL, 1, 3), LARGE_BRILLIANT),
]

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


def level_for(meta):
    req = meta.get("req")
    if req:
        return int(req)
    ilvl = meta.get("ilvl")
    return max(1, int(ilvl) - 5) if ilvl else None


def bracket(level):
    for row in BRACKETS:
        if row[0] <= level <= row[1]:
            return row
    return BRACKETS[-1] if level > BRACKETS[-1][1] else None


def outcomes(meta):
    """[(material id, min qty, max qty, chance)] or None if it can't be disenchanted."""
    quality, kind, level = meta.get("quality"), item_kind(meta), level_for(meta)
    if quality not in (2, 3, 4) or not kind or not level or not can_disenchant(meta):
        return None
    row = bracket(level)
    if not row:
        return None
    lo, _hi, dust, essence, shard = row
    if quality == 2:
        main, side = (dust, essence) if kind == ARMOR else (essence, dust)
        if shard is None:
            return [(main[0], main[1], main[2], MAIN + SHARD), (side[0], side[1], side[2], SIDE)]
        return [(main[0], main[1], main[2], MAIN), (side[0], side[1], side[2], SIDE), (shard, 1, 1, SHARD)]
    if quality == 3:
        shard = shard or SMALL_GLIMMERING
        if lo >= 51:
            return [(shard, 1, 1, 1 - NEXUS_FROM_RARE), (NEXUS_CRYSTAL, 1, 1, NEXUS_FROM_RARE)]
        return [(shard, 1, 1, 1.0)]
    # Epic
    if lo >= 51:
        # Classic gives 1-2 crystals from the highest epics, but Forever's crafted
        # level 56 epics sell steadily for less than 1.5 crystals, which nobody
        # would accept if they gave that. Count one until the game shows more.
        return [(NEXUS_CRYSTAL, 1, 1, 1.0)]
    return [(shard or SMALL_GLIMMERING, 2, 4, 1.0)]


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
