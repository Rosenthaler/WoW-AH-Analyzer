-- WoW AH Tooltip: profession window, opened from a minimap button or /ahprof.
-- For a chosen profession it shows
--   * Leveling: the cheapest route from your skill to the top, one recipe per
--     stretch of skill levels, priced with today's AH prices (Data.lua);
--   * Tjen penge: what each recipe earns when crafted and sold, filtered to the
--     recipes you know or all of them.
-- Clicking a recipe shows its materials and how to learn it (trainer, vendor,
-- drop, quest) from Recipes.lua (WoWAH_Recipes, built from Wowhead Forever).

local R -- WoWAH_Recipes, set at login
-- WoW Forever runs a modern client where some old globals are gone.
-- On Forever the global GetItemInfo exists but throws, so try C_Item first, inside pcall.
local function itemNameFromGame(id)
  for _, fn in ipairs({ C_Item and C_Item.GetItemInfo or false, GetItemInfo or false }) do
    if fn then
      local ok, name = pcall(fn, id)
      if ok and name then return name end
    end
  end
end
local Prof = {}
WoWAHProf = Prof

local PROFS = { -- skill line id, name shown, English name in the game
  { 171, "Alchemy" }, { 164, "Blacksmithing" }, { 333, "Enchanting" }, { 202, "Engineering" },
  { 165, "Leatherworking" }, { 197, "Tailoring" }, { 186, "Mining" }, { 185, "Cooking" }, { 129, "First Aid" },
}
local PROF_BY_NAME = {}
for _, p in ipairs(PROFS) do PROF_BY_NAME[p[2]:lower()] = p[1] end

-- Positions in WoWAH_Recipes.spells[spellId] (see wowah/recipe_export.py).
local S_SKILL, S_NAME, S_LEARN, S_YELLOW, S_GREEN, S_GREY, S_ITEM, S_MADE, S_SRC, S_TRAIN, S_RECIPE, S_UPS, S_MATS =
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13
-- WoWAH_Data.items[id] fields used here.
local MARKET, SOLD_DAY, CUR_MIN, VENDOR_BUY, VENDOR_SELL = 1, 4, 5, 7, 13

local ROWS, ROW_H = 18, 18
local QCOLOR = { [0] = "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000" }

local function money(copper)
  if not copper then return "?" end
  local neg = copper < 0
  copper = math.floor(math.abs(copper) + 0.5)
  local s
  if GetCoinTextureString then
    s = GetCoinTextureString(copper)
  else
    local g, sv, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
    if g > 0 then s = string.format("%dg %ds", g, sv)
    elseif sv > 0 then s = string.format("%ds %dc", sv, c)
    else s = string.format("%dc", c) end
  end
  return neg and ("-" .. s) or s
end

local function db()
  WoWAHTooltipDB = WoWAHTooltipDB or {}
  local d = WoWAHTooltipDB
  d.prof = d.prof or {}
  local key = (UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
  d.prof[key] = d.prof[key] or { known = {}, scanned = {}, skill = {} }
  return d.prof[key], d
end

-- ---------- Prices ----------
local function ahRow(id)
  return WoWAH_Data and WoWAH_Data.items and WoWAH_Data.items[id]
end

-- Cheapest way to get one unit: a vendor or the AH's normal price.
local function unitCost(id)
  local d, info = ahRow(id), R.items[id]
  -- An AH item's vendor price comes from Data.lua only: the analysis drops
  -- vendor prices that don't hold up (limited stock, e.g. Black Lotus).
  local vendor
  if d then vendor = d[VENDOR_BUY] else vendor = info and info[3] end
  local ah = d and d[MARKET]
  if vendor and vendor > 0 and (not ah or vendor <= ah) then return vendor, "vendor" end
  if ah and ah > 0 then return ah, "ah" end
  return nil
end

-- What one unit sells for: AH normal price after the cut, or a vendor.
local function unitValue(id)
  local d, info = ahRow(id), R.items[id]
  local vendor = (d and d[VENDOR_SELL]) or (info and info[4]) or 0
  local ah = d and d[MARKET] and d[MARKET] * (1 - ((WoWAH_Data and WoWAH_Data.cut) or 0.05)) or 0
  return math.max(vendor, ah), ah > vendor and "ah" or "vendor", vendor
end

local function itemName(id)
  local info = R.items[id]
  local name = info and info[1] or itemNameFromGame(id) or ("Item " .. id)
  local q = info and info[2] or 1
  return string.format("|cff%s%s|r", QCOLOR[q] or "ffffff", name), name
end

-- Materials cost of one craft; nil if a material has no price.
local function matsCost(s)
  local total = 0
  local mats = s[S_MATS]
  for i = 1, #mats, 2 do
    local u = unitCost(mats[i])
    if not u then return nil, mats[i] end
    total = total + u * mats[i + 1]
  end
  return total
end

-- ---------- What the character knows ----------
local function skillOf(profId)
  local me = db()
  if GetProfessions and GetProfessionInfo then
    for _, idx in ipairs({ GetProfessions() }) do
      if idx then
        local name, _, level, maxLevel, _, _, line = GetProfessionInfo(idx)
        local id = (line and R.profs[line] and line) or (name and PROF_BY_NAME[name:lower()])
        if id then me.skill[id] = { level or 0, maxLevel or 0 } end
      end
    end
  elseif GetNumSkillLines and GetSkillLineInfo then
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, level, _, _, maxLevel = GetSkillLineInfo(i)
      local id = name and not isHeader and PROF_BY_NAME[name:lower()]
      if id then me.skill[id] = { level or 0, maxLevel or 0 } end
    end
  end
  local s = me.skill[profId]
  return s and s[1], s and s[2]
end

local nameIndex -- [profId][lower name] = spellId
local productIndex -- [profId][itemId] = spellId
local function buildIndexes()
  nameIndex, productIndex = {}, {}
  for sid, s in pairs(R.spells) do
    local p = s[S_SKILL]
    nameIndex[p] = nameIndex[p] or {}
    productIndex[p] = productIndex[p] or {}
    nameIndex[p][s[S_NAME]:lower()] = sid
    if s[S_ITEM] > 0 then productIndex[p][s[S_ITEM]] = sid end
  end
end

local function spellFromRecipe(profId, link, name, itemLink)
  local sid = link and tonumber(link:match("enchant:(%d+)") or link:match("spell:(%d+)"))
  if sid and R.spells[sid] then return sid end
  if itemLink then
    local iid = tonumber(itemLink:match("item:(%d+)"))
    sid = iid and productIndex[profId] and productIndex[profId][iid]
    if sid then return sid end
  end
  return name and nameIndex[profId] and nameIndex[profId][name:lower()]
end

-- Reads the open profession window (old trade skill API, the Craft API that
-- Classic uses for Enchanting, or the modern C_TradeSkillUI) and remembers
-- which recipes this character knows.
local function scanOpenWindow(kind)
  local me = db()
  local found, profId = 0, nil
  local function mark(sid)
    if sid then me.known[sid] = true; found = found + 1; profId = profId or R.spells[sid][S_SKILL] end
  end
  if kind == "craft" and GetNumCrafts then
    local line = GetCraftDisplaySkillLine and GetCraftDisplaySkillLine() or (GetCraftSkillLine and GetCraftSkillLine(1))
    local pid = line and PROF_BY_NAME[line:lower()] or 333
    for i = 1, GetNumCrafts() do
      local name, _, kindOf = GetCraftInfo(i)
      if name and kindOf ~= "header" then
        local link = GetCraftRecipeLink and GetCraftRecipeLink(i) or (GetCraftItemLink and GetCraftItemLink(i))
        mark(spellFromRecipe(pid, link, name, link))
      end
    end
    profId = pid
  elseif GetNumTradeSkills and GetTradeSkillInfo then
    local line, level, maxLevel = GetTradeSkillLine()
    local pid = line and PROF_BY_NAME[line:lower()]
    if pid then
      me.skill[pid] = { level or 0, maxLevel or 0 }
      for i = 1, GetNumTradeSkills() do
        local name, kindOf = GetTradeSkillInfo(i)
        if name and kindOf ~= "header" and kindOf ~= "subheader" then
          local link = GetTradeSkillRecipeLink and GetTradeSkillRecipeLink(i)
          mark(spellFromRecipe(pid, link, name, GetTradeSkillItemLink and GetTradeSkillItemLink(i)))
        end
      end
      profId = pid
    end
  elseif C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
    for _, rid in ipairs(C_TradeSkillUI.GetAllRecipeIDs() or {}) do
      local info = C_TradeSkillUI.GetRecipeInfo(rid)
      if info and info.learned and R.spells[rid] then mark(rid) end
    end
  end
  if profId and found > 0 then
    me.scanned[profId] = time()
    if Prof.frame and Prof.frame:IsShown() then Prof:Refresh() end
  end
end

local function isKnown(sid)
  local me = db()
  if me.known[sid] then return true end
  if IsPlayerSpell then
    local ok, yes = pcall(IsPlayerSpell, sid)
    if ok and yes then me.known[sid] = true; return true end
  end
  return false
end

local function hasSource(s, code)
  return s[S_SRC]:find(code, 1, true) ~= nil
end

-- Wowhead lists no source for many starter and trainer recipes (Smelt Copper,
-- Basic Campfire, ...), so those count as trainer recipes.
local function fromTrainer(s)
  local src = s[S_SRC]:gsub("C", "")
  return src == "" or src:find("T", 1, true) ~= nil
end

-- A recipe this character can get without luck: a trainer teaches it, or an
-- Alliance-friendly vendor or the AH sells the recipe item.
local function buyable(s)
  local rid = s[S_RECIPE]
  if rid == 0 then return false end
  local d = ahRow(rid)
  if d and d[CUR_MIN] then return true end
  local how = R.learn[rid]
  if how and how.v then
    for _, v in ipairs(how.v) do
      if v[3] == 1 or v[3] == nil then return true end -- nil: faction not known yet
    end
  end
  return false
end

-- What it costs to learn a recipe you don't know: the trainer fee, or the
-- cheapest Alliance vendor or AH listing of the recipe item (nil if unknown).
local function learnPrice(sid, s)
  if isKnown(sid) then return 0 end
  if fromTrainer(s) then return s[S_TRAIN] end
  local best
  local rid = s[S_RECIPE]
  if rid > 0 then
    local how = R.learn[rid]
    for _, v in ipairs(how and how.v or {}) do
      if (v[3] == 1 or v[3] == nil) and v[4] and v[4] > 0 and (not best or v[4] < best) then best = v[4] end
    end
    local d = ahRow(rid)
    local ah = d and d[CUR_MIN]
    if ah and (not best or ah < best) then best = ah end
  end
  return best
end

-- ---------- Colours and skill-up chance ----------
local function colorAt(s, skill)
  if skill < s[S_LEARN] then return "ff5555", "for lav" end
  if skill < s[S_YELLOW] then return "ff8040", "orange" end
  if skill < s[S_GREEN] then return "ffff00", "gul" end
  if skill < s[S_GREY] then return "40c040", "grøn" end
  return "808080", "grå"
end

-- Classic rule: certain until yellow, then (grey - skill) / (grey - yellow).
local function chance(s, skill)
  if skill < s[S_LEARN] or skill >= s[S_GREY] then return 0 end
  if skill < s[S_YELLOW] then return 1 end
  return (s[S_GREY] - skill) / math.max(1, s[S_GREY] - s[S_YELLOW])
end

-- ---------- Leveling route ----------
-- Greedy per skill point: the recipe with the lowest expected cost for the
-- next point (materials minus what a vendor pays for the result, divided by
-- the chance of a skill-up). Consecutive points on the same recipe form a step.
function Prof:Route(profId, from, withBuyable)
  local cands, target = {}, 0
  for sid, s in pairs(R.spells) do
    if s[S_SKILL] == profId then
      target = math.max(target, s[S_GREY])
      if not hasSource(s, "C") and (isKnown(sid) or fromTrainer(s) or (withBuyable and buyable(s))) then
        local cost = matsCost(s)
        if cost then
          local _, _, vsell = 0, 0, 0
          if s[S_ITEM] > 0 then _, _, vsell = unitValue(s[S_ITEM]) end
          cands[#cands + 1] = { sid = sid, s = s, cost = cost, net = cost - vsell * s[S_MADE] }
        end
      end
    end
  end
  target = math.min(target, (R.cap and R.cap[profId]) or 300)
  local steps, cur = {}, nil
  local skill = math.max(1, from or 1)
  while skill < target do
    local best, bestE, bestP
    for _, c in ipairs(cands) do
      local p = chance(c.s, skill)
      if p > 0 then
        local e = math.max(c.net, 0) / (p * c.s[S_UPS]) + c.cost * 1e-6 / p -- ties: cheaper mats, surer
        if not bestE or e < bestE then best, bestE, bestP = c, e, p end
      end
    end
    if not best then
      if cur and cur.gap then cur.to = skill + 1
      else cur = { gap = true, from = skill, to = skill + 1 }; steps[#steps + 1] = cur end
    else
      if not cur or cur.sid ~= best.sid then
        cur = { sid = best.sid, c = best, from = skill, to = skill, crafts = 0 }
        steps[#steps + 1] = cur
      end
      cur.to = skill + 1
      cur.crafts = cur.crafts + 1 / (bestP * best.s[S_UPS])
    end
    skill = skill + 1
  end
  local total, learnCost, counted = 0, 0, {}
  for _, st in ipairs(steps) do
    if not st.gap then
      st.n = math.ceil(st.crafts - 0.05)
      st.cost = st.n * st.c.cost
      total = total + st.cost
      if not counted[st.sid] then
        counted[st.sid] = true
        st.learn = learnPrice(st.sid, st.c.s)
        learnCost = learnCost + (st.learn or 0)
      end
    end
  end
  return steps, total, target, learnCost
end

-- ---------- Profit per recipe ----------
function Prof:ProfitRows(profId, knownOnly)
  local rows = {}
  for sid, s in pairs(R.spells) do
    if s[S_SKILL] == profId and s[S_ITEM] > 0 and (not knownOnly or isKnown(sid)) then
      local cost = matsCost(s)
      local value, to = unitValue(s[S_ITEM])
      if cost and value > 0 then
        local made = s[S_MADE]
        local d = ahRow(s[S_ITEM])
        local perDay = d and d[SOLD_DAY] or 0
        local profit = value * made - cost
        rows[#rows + 1] = { sid = sid, s = s, cost = cost, value = value * made, to = to, profit = profit,
                            sold = perDay, day = profit > 0 and to == "ah"
                              and profit * math.min(perDay / made, hasSource(s, "C") and 1 or 20) or 0 }
      end
    end
  end
  table.sort(rows, function(a, b)
    if (a.day > 0) ~= (b.day > 0) then return a.day > 0 end
    if a.day ~= b.day then return a.day > b.day end
    return a.profit > b.profit
  end)
  return rows
end

-- ---------- How to learn a recipe ----------
local REACT = { [1] = " (|cff33ff33Alliance OK|r)", [0] = " (neutral)", [-1] = " (|cffff5555kun Horde|r)", [-2] = " (|cffff5555fjendtlig|r)" }
local function zone(id) return id and R.zones[id] or "ukendt sted" end

function Prof:LearnText(sid)
  local s = R.spells[sid]
  local out = {}
  local function add(t) out[#out + 1] = t end
  if isKnown(sid) then add("|cff33ff33Du kender opskriften.|r") end
  add(string.format("Kræver %s %d.", R.profs[s[S_SKILL]] or "skill", s[S_LEARN]))
  if hasSource(s, "C") then add("|cffff8040Har cooldown|r: kan kun crafts få gange om dagen.") end
  if s[S_SRC]:gsub("C", "") == "" then
    add("|cffffd100Træner|r (Wowhead har ingen kilde; som regel en træner eller kendt fra start).")
  elseif hasSource(s, "T") then
    add("|cffffd100Træner:|r alle " .. (R.profs[s[S_SKILL]] or "") .. "-trænere" ..
      (s[S_TRAIN] > 0 and (", koster " .. money(s[S_TRAIN])) or "") .. ".")
  end
  local rid = s[S_RECIPE]
  if rid > 0 then
    local rname = itemName(rid)
    add(" ")
    add("|cffffd100Opskrift:|r " .. rname)
    local d = ahRow(rid)
    if d and (d[CUR_MIN] or d[MARKET]) then
      add(string.format("  På AH: billigst %s, normalt %s.", money(d[CUR_MIN]), money(d[MARKET])))
    end
    local how = R.learn[rid] or {}
    if how.v then
      add("|cffffd100Sælges af:|r")
      for _, v in ipairs(how.v) do
        add(string.format("  %s, %s%s%s%s", v[1], zone(v[2]), REACT[v[3]] or "",
          v[4] and v[4] > 0 and (", " .. money(v[4])) or "", v[5] and v[5] > 0 and ", begrænset antal" or ""))
      end
    end
    if how.d then
      add(string.format("|cffffd100Dropper fra|r (%d mobs i alt):", how.dn or #how.d))
      for _, m in ipairs(how.d) do
        add(string.format("  %s, %s%s%s", m[1], zone(m[2]),
          m[3] and m[3] > 0 and string.format(", lvl %d", m[3]) or "",
          m[4] and m[4] > 0 and string.format(", %s%%", m[4] >= 1 and string.format("%.0f", m[4]) or string.format("%.2f", m[4])) or ""))
      end
    end
    if how.n then
      add("|cffffd100Sælges af eller dropper fra:|r")
      for _, n in ipairs(how.n) do add(string.format("  %s, %s", n[1], zone(n[2]))) end
    end
    if how.q then
      add("|cffffd100Quest:|r")
      for _, q in ipairs(how.q) do
        add(string.format("  %s%s%s", q[1], q[2] and q[2] > 0 and (" (lvl " .. q[2] .. ")") or "",
          q[3] == 2 and " |cffff5555kun Horde|r" or ""))
      end
    end
    if how.o then
      add("|cffffd100Findes i:|r")
      for _, o in ipairs(how.o) do add(string.format("  %s, %s", o[1], zone(o[2]))) end
    end
    if not (how.v or how.d or how.n or how.q or how.o) and not (d and d[MARKET]) then
      add("  Wowhead kender ingen kilde.")
    end
  elseif not fromTrainer(s) then
    if hasSource(s, "Q") then add("|cffffd100Quest-belønning|r (se Wowhead).") end
    if hasSource(s, "X") then add("|cffffd100Opdages|r ved at crafte (discovery).") end
    if hasSource(s, "D") then add("|cffffd100Drop|r (se Wowhead).") end
  end
  add(" ")
  add(string.format("|cff999999wowhead.com/forever/spell=%d|r", sid))
  return table.concat(out, "\n")
end

function Prof:MatsText(s, times)
  local out = {}
  local mats = s[S_MATS]
  local total = 0
  for i = 1, #mats, 2 do
    local id, n = mats[i], mats[i + 1] * (times or 1)
    local u, src = unitCost(id)
    total = total + (u or 0) * n
    out[#out + 1] = string.format("  %dx %s  %s%s", n, (itemName(id)), u and money(u * n) or "?",
      src == "vendor" and " |cff999999(vendor)|r" or "")
  end
  return table.concat(out, "\n"), total
end

-- Search the AH for the materials (Auctionator shopping list if installed).
function Prof:Shop(spells)
  local names, seen = {}, {}
  for _, entry in ipairs(spells) do
    local mats = R.spells[entry][S_MATS]
    for i = 1, #mats, 2 do
      local _, src = unitCost(mats[i])
      local _, plain = itemName(mats[i])
      if src == "ah" and not seen[plain] then seen[plain] = true; names[#names + 1] = plain end
    end
  end
  if #names == 0 then
    print("|cff66ccffAH Tooltip:|r Alle materialer købes hos en vendor.")
    return
  end
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact and pcall(api.MultiSearchExact, "WoWAHTooltip", names) then return end
  if AuctionHouseFrame and AuctionHouseFrame:IsShown() and C_AuctionHouse and C_AuctionHouse.SendBrowseQuery then
    pcall(C_AuctionHouse.SendBrowseQuery, { searchString = names[1], sorts = {}, filters = {} })
  elseif BrowseName and AuctionFrame and AuctionFrame:IsShown() then
    BrowseName:SetText(names[1])
    if AuctionFrameBrowse_Search then AuctionFrameBrowse_Search() end
  end
  print("|cff66ccffAH Tooltip:|r Køb: " .. table.concat(names, ", "))
end

-- ---------- Window ----------
local MODES = { { "level", "Leveling" }, { "profit", "Tjen penge" } }

function Prof:Create()
  local f = CreateFrame("Frame", "WoWAHProfFrame", UIParent, "BasicFrameTemplateWithInset")
  f:SetSize(800, 150 + ROWS * ROW_H)
  f:SetPoint("CENTER")
  f:SetFrameStrata("HIGH")
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  f:Hide()
  tinsert(UISpecialFrames, "WoWAHProfFrame")
  local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", 0, -5)
  title:SetText("Professions")
  self.frame = f

  f.profButtons = {}
  for i, p in ipairs(PROFS) do
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(84, 22)
    b:SetPoint("TOPLEFT", 10 + (i - 1) * 86, -28)
    b:SetScript("OnClick", function() Prof.profId = p[1]; Prof.offset = 0; Prof.sel = nil; Prof:Refresh() end)
    b.prof = p
    f.profButtons[i] = b
  end

  f.modeButtons = {}
  for i, m in ipairs(MODES) do
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(100, 22)
    b:SetPoint("TOPLEFT", 10 + (i - 1) * 102, -54)
    b:SetText(m[2])
    b:SetScript("OnClick", function() Prof.mode = m[1]; Prof.offset = 0; Prof.sel = nil; Prof:Refresh() end)
    f.modeButtons[i] = b
  end

  local check = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  check:SetSize(24, 24)
  check:SetPoint("TOPLEFT", 222, -53)
  check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  check.label:SetPoint("LEFT", check, "RIGHT", 2, 0)
  check:SetScript("OnClick", function(self)
    local _, root = db()
    if Prof.mode == "profit" then root.profAll = not self:GetChecked() or nil
    else root.profBuyable = self:GetChecked() and true or false end
    Prof.offset = 0
    Prof:Refresh()
  end)
  f.check = check

  local shop = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  shop:SetSize(130, 22)
  shop:SetPoint("TOPRIGHT", -12, -54)
  shop:SetText("Søg mats på AH")
  shop:SetScript("OnClick", function() Prof:ShopSelected() end)
  f.shop = shop

  -- List on the left.
  f.header = CreateFrame("Frame", nil, f)
  f.header:SetSize(480, ROW_H)
  f.header:SetPoint("TOPLEFT", 12, -84)
  f.header.cols = {}
  f.rows = {}
  for i = 1, ROWS do
    local r = CreateFrame("Button", nil, f)
    r:SetSize(480, ROW_H)
    r:SetPoint("TOPLEFT", 12, -84 - i * ROW_H)
    r:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
    r.sel = r:CreateTexture(nil, "BACKGROUND")
    r.sel:SetAllPoints()
    r.sel:SetColorTexture(1, 0.82, 0, 0.15)
    r.cols = {}
    r:SetScript("OnClick", function(self) Prof.sel = self.data; Prof:Refresh() end)
    f.rows[i] = r
  end
  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", function(_, delta)
    Prof.offset = math.max(0, math.min((Prof.offset or 0) - delta * 3, math.max(0, #(Prof.rows or {}) - ROWS)))
    Prof:Refresh(true)
  end)

  -- Details on the right.
  local sf = CreateFrame("ScrollFrame", "WoWAHProfDetail", f, "UIPanelScrollFrameTemplate")
  sf:SetPoint("TOPLEFT", 505, -84)
  sf:SetPoint("BOTTOMRIGHT", -32, 40)
  local child = CreateFrame("Frame", nil, sf)
  child:SetSize(260, 10)
  sf:SetScrollChild(child)
  local text = child:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  text:SetPoint("TOPLEFT")
  text:SetWidth(260)
  text:SetJustifyH("LEFT")
  text:SetJustifyV("TOP")
  f.detail, f.detailChild, f.detailScroll = text, child, sf

  local footer = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  footer:SetPoint("BOTTOMLEFT", 14, 12)
  footer:SetWidth(770)
  footer:SetJustifyH("LEFT")
  f.footer = footer
end

local function setCols(holder, widths, texts, font)
  local x = 0
  for i, w in ipairs(widths) do
    local fs = holder.cols[i]
    if not fs then
      fs = holder:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
      fs:SetJustifyH("LEFT")
      fs:SetWordWrap(false)
      holder.cols[i] = fs
    end
    fs:ClearAllPoints()
    fs:SetPoint("LEFT", holder, "LEFT", x, 0)
    fs:SetWidth(w - 4)
    fs:SetText(texts[i] or "")
    fs:Show()
    x = x + w
  end
  for i = #widths + 1, #holder.cols do holder.cols[i]:Hide() end
end

local LEVEL_COLS = { 70, 210, 60, 140 }
local PROFIT_COLS = { 200, 45, 80, 85, 70 }

function Prof:DefaultProf()
  local best, bestLevel
  for _, p in ipairs(PROFS) do
    local level = skillOf(p[1])
    if level and level > 0 and p[1] ~= 186 and (not bestLevel or level > bestLevel) then best, bestLevel = p[1], level end
  end
  return best or 171
end

function Prof:Refresh(scrollOnly)
  local f = self.frame
  if not f or not R then return end
  self.profId = self.profId or self:DefaultProf()
  self.mode = self.mode or "level"
  local me, root = db()
  local profId = self.profId
  local level, maxLevel = skillOf(profId)

  for _, b in ipairs(f.profButtons) do
    local lv = skillOf(b.prof[1])
    b:SetText((lv and lv > 0) and (b.prof[2]:sub(1, 7) .. " " .. lv) or b.prof[2]:sub(1, 11))
    if b.prof[1] == profId then b:LockHighlight() else b:UnlockHighlight() end
  end
  for i, b in ipairs(f.modeButtons) do
    if MODES[i][1] == self.mode then b:LockHighlight() else b:UnlockHighlight() end
  end

  if not scrollOnly then
    if self.mode == "level" then
      f.check.label:SetText("Medtag opskrifter du kan købe (vendor/AH)")
      f.check:SetChecked(root.profBuyable ~= false)
      local steps, total, target, learnCost = self:Route(profId, level or 1, root.profBuyable ~= false)
      self.rows, self.total, self.target, self.learnCost = steps, total, target, learnCost
    else
      f.check.label:SetText("Kun opskrifter jeg kender")
      f.check:SetChecked(not root.profAll)
      self.rows = self:ProfitRows(profId, not root.profAll)
    end
  end
  local rows = self.rows
  self.offset = math.max(0, math.min(self.offset or 0, math.max(0, #rows - ROWS)))

  if self.mode == "level" then
    setCols(f.header, LEVEL_COLS, { "Skill", "Opskrift", "Antal", "Materialer" }, "GameFontNormalSmall")
  else
    setCols(f.header, PROFIT_COLS, { "Opskrift", "Lær", "Kost", "Profit", "Profit/dag" }, "GameFontNormalSmall")
  end
  for i = 1, ROWS do
    local r, e = f.rows[i], rows[self.offset + i]
    r.data = e
    if not e then
      r:Hide()
    else
      r:Show()
      if e == self.sel then r.sel:Show() else r.sel:Hide() end
      if self.mode == "level" then
        if e.gap then
          setCols(r, LEVEL_COLS, { e.from .. "-" .. e.to, root.profBuyable == false
            and "|cffff5555Ingen træner-opskrift: slå køb af opskrifter til|r"
            or "|cffff5555Ingen opskrift med kendt pris|r", "", "" })
        else
          local s = e.c.s
          local col = colorAt(s, e.from)
          setCols(r, LEVEL_COLS, { e.from .. "-" .. e.to,
            "|cff" .. col .. s[S_NAME] .. "|r" .. (isKnown(e.sid) and "" or fromTrainer(s) and " |cff66ccff(træner)|r"
              or " |cff66ccff(køb opskrift)|r"),
            tostring(e.n), money(e.cost) })
        end
      else
        local s = e.s
        local col = level and colorAt(s, level) or "ffffff"
        setCols(r, PROFIT_COLS, { "|cff" .. col .. s[S_NAME] .. "|r",
          tostring(s[S_LEARN]), money(e.cost),
          (e.profit >= 0 and "|cff33ff33" or "|cffff5555") .. money(e.profit) .. "|r",
          e.day > 0 and money(e.day) or "–" })
      end
    end
  end

  -- Details.
  local sel = self.sel
  local text
  if sel and not sel.gap then
    local sid = sel.sid
    local s = R.spells[sid]
    local parts = { "|cffffffff" .. s[S_NAME] .. "|r" }
    if s[S_ITEM] > 0 then
      parts[#parts + 1] = "Laver: " .. (s[S_MADE] ~= 1 and (s[S_MADE] .. "x ") or "") .. (itemName(s[S_ITEM]))
    end
    parts[#parts + 1] = string.format("Farver: |cffff8040%d|r |cffffff00%d|r |cff40c040%d|r |cff808080%d|r",
      s[S_LEARN], s[S_YELLOW], s[S_GREEN], s[S_GREY])
    local times = sel.n or 1
    local mats, cost = self:MatsText(s, times)
    parts[#parts + 1] = " "
    parts[#parts + 1] = sel.n and string.format("|cffffd100Materialer til %d crafts|r (%s):", times, money(cost))
      or string.format("|cffffd100Materialer|r (%s):", money(cost))
    parts[#parts + 1] = mats
    if sel.profit then
      parts[#parts + 1] = string.format("Værdi: %s (%s)", money(sel.value), sel.to == "ah" and "AH efter cut" or "vendor")
      parts[#parts + 1] = string.format("Solgt pr. dag på AH: %.0f", sel.sold or 0)
    end
    if sel.learn and sel.learn > 0 then
      parts[#parts + 1] = "Pris for at lære: " .. money(sel.learn)
    end
    parts[#parts + 1] = " "
    parts[#parts + 1] = self:LearnText(sid)
    text = table.concat(parts, "\n")
  elseif self.mode == "level" then
    text = (self.profId == 186 and "|cffffd100Mining leveles mest ved at mine. Ruten viser kun smelting.|r\n\n" or "") ..
      "Klik på et trin for materialer og hvor du lærer opskriften.\n\nRuten vælger for hvert skill-point den opskrift, der giver point billigst: materialer til AH-normalpris eller vendorpris, minus hvad en vendor betaler for det du laver. Gule og grønne opskrifter regnes med Classic-chancen for et point.\n\nAntal er et skøn; grønne kan kræve flere."
  else
    text = "Klik på en opskrift for materialer og hvordan du lærer den.\n\nProfit = salg på AH efter cut (eller vendor) minus materialer. Profit/dag bruger hvor mange der sælges om dagen (højst 20 crafts)."
  end
  f.detail:SetText(text)
  f.detailChild:SetHeight(f.detail:GetStringHeight() + 10)

  -- Footer.
  local scanned = me.scanned[profId]
  local hint = scanned and "" or "  |cffffd100Åbn dit fag-vindue én gang, så jeg kan se hvilke opskrifter du kender.|r"
  local age = WoWAH_Data and WoWAH_Data.ts and string.format("Priser %.0f t. gamle.", (time() - WoWAH_Data.ts) / 3600) or "Ingen AH-data."
  if self.mode == "level" then
    f.footer:SetText(string.format("%s %s fra %d til %d: ca. %s i materialer%s. %s%s",
      R.profs[profId] or "", level and "" or "(ikke lært)", level or 1, self.target or 300, money(self.total or 0),
      (self.learnCost or 0) > 0 and (" + " .. money(self.learnCost) .. " for opskrifter") or "", age, hint))
  else
    f.footer:SetText(string.format("%d opskrifter. %s Scroll for flere.%s", #rows, age, hint))
  end
end

function Prof:ShopSelected()
  local sel = self.sel
  if sel and sel.sid then self:Shop({ sel.sid }); return end
  if self.mode == "level" and self.rows then
    local list = {}
    for _, st in ipairs(self.rows) do if st.sid then list[#list + 1] = st.sid end end
    self:Shop(list)
  else
    print("|cff66ccffAH Tooltip:|r Vælg en opskrift først.")
  end
end

function Prof:Toggle()
  if not R then
    print("|cff66ccffAH Tooltip:|r Opskriftsdata (Recipes.lua) mangler. Genstart spillet efter næste sync.")
    return
  end
  if not self.frame then self:Create() end
  if self.frame:IsShown() then self.frame:Hide() else self.frame:Show(); self:Refresh() end
end

-- ---------- Minimap button ----------
local function placeButton(b)
  local _, root = db()
  local angle = math.rad(root.profMinimapAngle or 200)
  local radius = (Minimap:GetWidth() / 2) + 5
  b:ClearAllPoints()
  b:SetPoint("CENTER", Minimap, "CENTER", math.cos(angle) * radius, math.sin(angle) * radius)
end

local function createMinimapButton()
  local b = CreateFrame("Button", "WoWAHProfMinimapButton", Minimap)
  b:SetSize(31, 31)
  b:SetFrameStrata("MEDIUM")
  b:SetFrameLevel(8)
  b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
  local icon = b:CreateTexture(nil, "BACKGROUND")
  icon:SetSize(20, 20)
  icon:SetTexture("Interface\\Icons\\Trade_BlackSmithing")
  icon:SetPoint("TOPLEFT", 7, -5)
  local border = b:CreateTexture(nil, "OVERLAY")
  border:SetSize(53, 53)
  border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
  border:SetPoint("TOPLEFT")
  b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  b:RegisterForDrag("LeftButton")
  b:SetScript("OnClick", function() Prof:Toggle() end)
  b:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
      local mx, my = Minimap:GetCenter()
      local x, y = GetCursorPosition()
      local scale = Minimap:GetEffectiveScale()
      local _, root = db()
      root.profMinimapAngle = math.deg(math.atan2(y / scale - my, x / scale - mx))
      placeButton(self)
    end)
  end)
  b:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)
  b:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:AddLine("Professions")
    GameTooltip:AddLine("Klik: billigste leveling og hvad der tjener mest.", 1, 1, 1, true)
    GameTooltip:AddLine("Træk for at flytte knappen. /ahprof virker også.", 0.6, 0.6, 0.6, true)
    GameTooltip:Show()
  end)
  b:SetScript("OnLeave", function() GameTooltip:Hide() end)
  placeButton(b)
end

SLASH_WOWAHPROF1 = "/ahprof"
SlashCmdList.WOWAHPROF = function() Prof:Toggle() end

local ev = CreateFrame("Frame")
-- Each client has its own set of events, and registering an unknown one is an error.
for _, e in ipairs({ "PLAYER_LOGIN", "TRADE_SKILL_SHOW", "TRADE_SKILL_UPDATE", "TRADE_SKILL_LIST_UPDATE",
                     "CRAFT_SHOW", "CRAFT_UPDATE" }) do
  pcall(ev.RegisterEvent, ev, e)
end
ev:SetScript("OnEvent", function(_, event)
  if event == "PLAYER_LOGIN" then
    R = WoWAH_Recipes
    if R then buildIndexes() end
    local ok, err = pcall(createMinimapButton)
    if not ok then print("|cff66ccffAH Tooltip:|r Minimap-knappen fejlede (" .. tostring(err) .. "). Brug /ahprof.") end
    return
  end
  if not R then return end
  pcall(scanOpenWindow, (event == "CRAFT_SHOW" or event == "CRAFT_UPDATE") and "craft" or "trade")
end)
