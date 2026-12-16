-- WoW AH Tooltip: shows prices and buy/sell advice from WoW-AH-Analyzer in item tooltips.
-- The data lives in Data.lua (WoWAH_Data), which the sync script on the PC refreshes.
-- The game only reads it on login or /reload.

local ADDON = ...
WoWAHTooltipDB = WoWAHTooltipDB or {}

-- Field positions in WoWAH_Data.items[itemId] (see wowah/addon_export.py).
local MARKET, BUY_BELOW, SELL_ABOVE, SOLD_DAY, CUR_MIN, CUR_QTY, VENDOR_BUY, FLAG, REC, A, B, C =
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
local VENDOR_SELL, TREND, SUPPLY, DAY_BUY, DAY_SELL, DAY_GAIN, HOUR_BUY, HOUR_SELL, HOUR_GAIN =
  13, 14, 15, 16, 17, 18, 19, 20, 21
local DE_VALUE, DE_INDEX, DE_SKILL = 22, 23, 24
local FLAG_JUNK, FLAG_VENDOR = 1, 2
local REC_BUY, REC_BUY_VENDOR, REC_SELL, REC_BUY_DE = 1, 2, 3, 4
local STALE_HOURS = 3
local WEEKDAYS = { [0] = "mandag", "tirsdag", "onsdag", "torsdag", "fredag", "lørdag", "søndag" }

local WHITE = { 1, 1, 1 }
local GREY = { 0.6, 0.6, 0.6 }
local GREEN = { 0.2, 1, 0.2 }
local YELLOW = { 1, 0.85, 0.1 }
local ORANGE = { 1, 0.6, 0.2 }
local RED = { 1, 0.35, 0.35 }
local BLUE = { 0.4, 0.8, 1 }
local PURPLE = { 0.75, 0.55, 1 }

local function money(copper)
  if not copper then return "?" end
  copper = math.floor(copper + 0.5)
  if GetCoinTextureString then
    return GetCoinTextureString(copper)
  end
  local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
  if g > 0 then return string.format("%dg %ds", g, s) end
  if s > 0 then return string.format("%ds %dc", s, c) end
  return string.format("%dc", c)
end

-- Item info that never throws: Forever has C_Item.GetItemInfo, and the old
-- global GetItemInfo can fail there for some arguments.
local unpackAll = unpack or table.unpack
local function safeCall(fns, x)
  for i = 1, 2 do
    local f = fns[i]
    if f then
      local r = { pcall(f, x) }
      if r[1] and r[2] ~= nil then return unpackAll(r, 2, 20) end
    end
  end
  return nil
end

local function itemInfo(x)
  if x == nil then return nil end
  return safeCall({ C_Item and C_Item.GetItemInfo, GetItemInfo }, x)
end

local function itemInfoInstant(x)
  if x == nil then return nil end
  return safeCall({ C_Item and C_Item.GetItemInfoInstant, GetItemInfoInstant }, x)
end

local function dataAgeHours()
  local ts = WoWAH_Data and WoWAH_Data.ts
  if not ts then return nil end
  return (time() - ts) / 3600
end

local function ageText()
  local h = dataAgeHours()
  if not h then return "ukendt alder", GREY end
  if h < 1 then
    return string.format("%d min. gammel", math.max(0, math.floor(h * 60))), GREY
  end
  local text = string.format("%.0f t. gammel", h)
  if h >= STALE_HOURS then return text, RED end
  return text, GREY
end

local function decimal(x)
  if x >= 10 then return string.format("%.0f", x) end
  return (string.format("%.1f", x):gsub("%.", ","))
end

local function pct(p)
  if p > 0 then return "+" .. p .. "%" end
  return p .. "%"
end

local function line(tooltip, left, right, lc, rc)
  lc, rc = lc or WHITE, rc or WHITE
  tooltip:AddDoubleLine(left, right, lc[1], lc[2], lc[3], rc[1], rc[2], rc[3])
end

local function note(tooltip, text, c)
  c = c or WHITE
  tooltip:AddLine(text, c[1], c[2], c[3], true)
end

local function tooLowSkill(d)
  local skill = WoWAHTooltipDB.enchanting
  return skill and d[DE_SKILL] and d[DE_SKILL] > skill
end

-- The headline verdict (right side of the header) and one line explaining it.
local function verdict(d, cut)
  local market, vendor = d[MARKET], d[VENDOR_SELL]
  local net = market and market * (1 - cut)
  if d[FLAG] == FLAG_JUNK then
    return "SKRALD", GREY, vendor and ("Gråt skrald: sælg det til en vendor for " .. money(vendor) .. ".")
      or "Gråt skrald: ingen anbefaling."
  elseif d[FLAG] == FLAG_VENDOR then
    return "VENDOR-VARE", ORANGE, "En vendor sælger den for " .. money(d[VENDOR_BUY]) .. ": køb den ikke på AH."
  elseif d[REC] == REC_BUY or d[REC] == REC_BUY_VENDOR or (d[REC] == REC_BUY_DE and not tooLowSkill(d)) then
    local text = string.format("Køb op til %d stk à højst %s", d[A] or 0, money(d[B]))
    if d[REC] == REC_BUY_VENDOR then text = text .. " og sælg dem til en vendor" end
    if d[REC] == REC_BUY_DE then text = text .. " og disenchant dem" end
    if d[C] then text = text .. string.format(". Forventet profit ca. %s.", money(d[C])) end
    local head = (d[REC] == REC_BUY_VENDOR and "KØB TIL VENDOR") or (d[REC] == REC_BUY_DE and "KØB TIL DISENCHANT") or "KØB"
    return head, GREEN, text
  end
  -- Holding one: which of AH, vendor and disenchanting pays most?
  local de = d[DE_VALUE]
  if tooLowSkill(d) then de = nil end  -- can't disenchant it yet
  if de and net and de > net and de > (vendor or 0) then
    local other, where = net, "AH"
    if d[REC] == REC_SELL and d[CUR_MIN] then other = math.max(other, d[CUR_MIN] * (1 - cut)) end
    if vendor and vendor > other then other, where = vendor, "vendor" end
    if de > other then
      return "DISENCHANT", PURPLE, "Giver ca. " .. money(de - other) .. " mere end " .. where
        .. " (materialerne solgt på AH, efter gebyr)."
    end
  end
  if d[REC] == REC_SELL then
    return "SÆLG NU", YELLOW, string.format("Prisen er %d%% over normalen lige nu: godt tidspunkt at sælge.", d[A] or 0)
  elseif net and vendor and vendor >= net then
    return "SÆLG TIL VENDOR", ORANGE, "Giver " .. money(vendor - net) .. " mere end AH (efter AH-gebyr)."
  elseif net and d[SOLD_DAY] and d[SOLD_DAY] < 1 then
    return "SÆLGER SJÆLDENT", GREY, vendor and ("Sælger under 1 gang om dagen. AH giver " .. money(net - vendor)
      .. " mere end vendor, hvis den sælger.") or "Sælger under 1 gang om dagen på AH."
  elseif net then
    return "SÆLG PÅ AH", BLUE, vendor and ("Giver " .. money(net - vendor) .. " mere end vendor (efter AH-gebyr).")
      or "Kan ikke sælges til vendor."
  end
end

-- What to list it for: undercut the cheapest by 1c while that is near normal;
-- otherwise list at the normal price and wait. Never below the vendor price.
local function postPrice(d, cut)
  local market, cur = d[MARKET], d[CUR_MIN]
  if not market then return nil end
  local price, hint
  if cur and cur >= market * 0.97 then
    price, hint = cur - 1, "underbyd billigste med 1c"
  elseif cur then
    price, hint = market, "de billigste er under normalen: vent, eller sæt til normalpris"
  else
    price, hint = d[SELL_ABOVE] or market, "ingen andre sælger den lige nu"
  end
  local vendor = d[VENDOR_SELL]
  if vendor then
    local floor = math.ceil(vendor / (1 - cut)) + 1
    if price < floor then price, hint = floor, "mindst hvad en vendor betaler, efter gebyr" end
  end
  return price, hint
end

local function bestTime(d, which)
  local dayIdx, hourIdx = d[which == "buy" and DAY_BUY or DAY_SELL], d[which == "buy" and HOUR_BUY or HOUR_SELL]
  local parts = {}
  if dayIdx and WEEKDAYS[dayIdx] then table.insert(parts, WEEKDAYS[dayIdx]) end
  if hourIdx then table.insert(parts, string.format("kl. %02d", hourIdx)) end
  if #parts == 0 then return nil end
  local gain = math.max(d[DAY_GAIN] or 0, d[HOUR_GAIN] or 0)
  local text = table.concat(parts, ", ")
  if which == "sell" and gain > 0 then text = text .. string.format(" (+%d%%)", gain) end
  return text
end

-- Random-suffix gear ("... of the Owl") has its own prices, stored under
-- "itemID:bonusID". The suffix is one of the bonus IDs in the item link:
-- item:id:enchant:gem1:gem2:gem3:gem4:suffix:unique:level:spec:mods:context:numBonus:bonus1:...
local function variantKey(itemID, link)
  local sfx = WoWAH_Data and WoWAH_Data.sfx
  local str = sfx and link and link:match("item:([%-%d:]*)")
  if not str then return nil end
  local f = {}
  for v in (str .. ":"):gmatch("([^:]*):") do f[#f + 1] = tonumber(v) end
  local n = f[13] or 0
  for i = 14, 13 + n do
    if f[i] and sfx[f[i]] then return itemID .. ":" .. f[i] end
  end
  return nil
end

local function addLines(tooltip, itemID, count, link)
  if WoWAHTooltipDB.off or not itemID then return end
  local items = WoWAH_Data and WoWAH_Data.items
  if not link and tooltip.GetItem then link = select(2, tooltip:GetItem()) end
  local vkey = variantKey(itemID, link)
  local d = items and ((vkey and items[vkey]) or items[itemID])
  if not d then return end
  local shownKey = vkey or itemID
  if tooltip.wowahShown == shownKey then return end  -- some hooks fire twice
  tooltip.wowahShown = shownKey
  local cut = (WoWAH_Data and WoWAH_Data.cut) or 0.05
  local short = WoWAHTooltipDB.short and not IsShiftKeyDown()

  local head, headColor, why = verdict(d, cut)
  tooltip:AddLine(" ")
  line(tooltip, "AH-analyse", head or "", BLUE, headColor)
  if why then note(tooltip, why, headColor) end

  local market, cur = d[MARKET], d[CUR_MIN]
  if market then
    local right = money(market)
    if d[TREND] and d[TREND] ~= 0 and not short then
      right = right .. string.format(" (%s %s)", d[TREND] > 0 and "steget" or "faldet", pct(d[TREND]))
    end
    line(tooltip, "Normalpris", right)
  end
  if cur then
    local right = money(cur)
    if market and market > 0 then
      right = right .. " (" .. pct(math.floor((cur / market - 1) * 100 + 0.5)) .. ")"
    end
    line(tooltip, string.format("Billigst nu (%d stk)", d[CUR_QTY] or 0), right)
  end
  if not short then
    if d[BUY_BELOW] and d[SELL_ABOVE] then
      line(tooltip, "Køb under / sælg over", money(d[BUY_BELOW]) .. " / " .. money(d[SELL_ABOVE]))
    end
    if d[VENDOR_SELL] then
      line(tooltip, "Vendor betaler", money(d[VENDOR_SELL]))
    end
    if d[SOLD_DAY] then
      local right = decimal(d[SOLD_DAY])
      if d[SUPPLY] then right = right .. " (udbud: " .. decimal(d[SUPPLY]) .. " dage)" end
      line(tooltip, "Salg pr. dag", right)
    end
  end
  local head2 = head or ""
  if head2 ~= "SKRALD" and head2 ~= "VENDOR-VARE" and head2 ~= "SÆLG TIL VENDOR" and head2 ~= "DISENCHANT"
      and head2 ~= "KØB TIL DISENCHANT" then
    local price, hint = postPrice(d, cut)
    if price then
      line(tooltip, "Sæt til salg for", money(price), WHITE, GREEN)
      if not short then note(tooltip, "  " .. hint, GREY) end
    end
  end
  if not short then
    local sell, buy = bestTime(d, "sell"), bestTime(d, "buy")
    if sell then line(tooltip, "Bedst at sælge", sell) end
    if buy then line(tooltip, "Bedst at købe", buy) end
  end
  if d[DE_VALUE] then
    local left = "Disenchant giver ca."
    if d[DE_SKILL] and d[DE_SKILL] > 1 then
      local skill = WoWAHTooltipDB.enchanting
      local color = (skill and skill < d[DE_SKILL]) and "|cffff5555" or "|cff999999"
      left = left .. string.format(" %s(ench. %d)|r", color, d[DE_SKILL])
    end
    line(tooltip, left, money(d[DE_VALUE]), WHITE, PURPLE)
    local tpl = not short and d[DE_INDEX] and WoWAH_Data.de and WoWAH_Data.de[d[DE_INDEX]]
    if tpl then
      for i = 1, #tpl, 4 do
        local mat, lo, hi, chance = tpl[i], tpl[i + 1], tpl[i + 2], tpl[i + 3]
        local info = WoWAH_Data.mats and WoWAH_Data.mats[mat]
        local qty = lo == hi and ("x" .. lo) or string.format("x%d-%d", lo, hi)
        local price = info and info[2] and ("  " .. money(info[2]) .. " stk") or ""
        line(tooltip, string.format("  %s %s%s", info and info[1] or ("Item " .. mat), qty, price),
          (string.format("%g%%", chance):gsub("%.", ",")), GREY, GREY)
      end
    end
  end
  if count and count > 1 and market then
    local stack = market * count * (1 - cut)
    if d[VENDOR_SELL] and d[VENDOR_SELL] * count > stack then stack = d[VENDOR_SELL] * count end
    if d[DE_VALUE] and d[DE_VALUE] * count > stack then stack = d[DE_VALUE] * count end
    line(tooltip, string.format("Din stak (%d), netto", count), money(stack))
  end
  local age, ageColor = ageText()
  line(tooltip, "Data", age, GREY, ageColor)
  tooltip:Show()
end

local function idFromLink(link)
  return link and tonumber(link:match("item:(%d+)"))
end

local function bagCount(bag, slot)
  if not (bag and slot) then return nil end
  if C_Container and C_Container.GetContainerItemInfo then
    local info = C_Container.GetContainerItemInfo(bag, slot)
    return info and info.stackCount
  elseif GetContainerItemInfo then
    return select(2, GetContainerItemInfo(bag, slot))
  end
end

local function clearFlag(tooltip)
  tooltip.wowahShown = nil
end

if TooltipDataProcessor and Enum and Enum.TooltipDataType then
  TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
    if not tooltip or (tooltip.IsForbidden and tooltip:IsForbidden()) then return end
    local itemID = data and data.id
    if not itemID and tooltip.GetItem then
      itemID = idFromLink(select(2, tooltip:GetItem()))
    end
    local count
    local info = tooltip.info or tooltip.processingInfo
    if info and info.getterName == "GetBagItem" and info.getterArgs then
      count = bagCount(info.getterArgs[1], info.getterArgs[2])
    end
    clearFlag(tooltip)
    addLines(tooltip, itemID, count)
  end)
else
  -- Older tooltip API.
  for _, tt in ipairs({ GameTooltip, ItemRefTooltip, ShoppingTooltip1, ShoppingTooltip2 }) do
    if tt then
      tt:HookScript("OnTooltipCleared", clearFlag)
      tt:HookScript("OnTooltipSetItem", function(tooltip)
        addLines(tooltip, idFromLink(select(2, tooltip:GetItem())))
      end)
    end
  end
  hooksecurefunc(GameTooltip, "SetBagItem", function(tooltip, bag, slot)
    local count = bagCount(bag, slot)
    if count and count > 1 then
      clearFlag(tooltip)
      addLines(tooltip, idFromLink(select(2, tooltip:GetItem())), count)
    end
  end)
end

local function countItems()
  local n = 0
  for _ in pairs((WoWAH_Data and WoWAH_Data.items) or {}) do n = n + 1 end
  return n
end

local function status()
  local h = dataAgeHours()
  if not h then
    print("|cff66ccffAH Tooltip:|r ingen data endnu. Kør sync og skriv /reload.")
    return
  end
  print(string.format("|cff66ccffAH Tooltip:|r %d varer, AH-data er %s. %s %s", countItems(), (ageText()),
    WoWAHTooltipDB.off and "Slået FRA (/ahtt on)." or "Slået til.",
    WoWAHTooltipDB.short and "Kort visning (/ahtt lang, eller hold Shift)." or "Fuld visning (/ahtt kort)."))
end

-- ===================================================================
-- Auction House panel: the dashboard's lists next to the AH window.
-- Click a row to search for the item on the AH (Auctionator's shopping
-- search when it is installed, otherwise Blizzard's own search).
-- ===================================================================
local Panel = {}

-- ===================================================================
-- Selling tools: Post (list bag items at the right price), Cancel (find
-- undercut auctions) and Regnskab (own purchases and sales from AH mail).
-- Posting and cancelling need a click per auction (the game requires it).
-- Uses the modern auction house API (C_AuctionHouse).
-- ===================================================================
local Trade = { scan = {}, queue = {}, busy = nil }
local POST_DURATION = 2          -- 1 = 12 h, 2 = 24 h, 3 = 48 h
local MIN_OF_NORMAL = 0.8        -- never post below 80 % of the normal price ...
local MAX_OF_NORMAL = 3          -- ... nor undercut down from silly prices above 3x normal
local SCAN_TIMEOUT = 6
local MAIL_DAYS = 30             -- AH mails last 30 days

local function hasModernAH()
  return C_AuctionHouse and C_AuctionHouse.PostItem and C_AuctionHouse.SendSearchQuery and true or false
end

local function itemData(itemID, link)
  local items = WoWAH_Data and WoWAH_Data.items
  if not items then return nil end
  local vkey = variantKey(itemID, link)
  return (vkey and items[vkey]) or items[itemID]
end

-- Lowest and highest acceptable listing price for an item, from the analysis.
local function priceLimits(d, cut)
  local market = d[MARKET]
  local floor = math.floor(market * MIN_OF_NORMAL)
  if d[VENDOR_SELL] then floor = math.max(floor, math.ceil(d[VENDOR_SELL] / (1 - cut)) + 1) end
  return floor, market * MAX_OF_NORMAL
end

-- Price to list at, given the cheapest competing unit price (nil if none).
function Trade.pickPrice(d, cheapest, cut)
  local floor, ceiling = priceLimits(d, cut)
  local market = d[MARKET]
  if not cheapest then
    return math.max(d[SELL_ABOVE] or market, floor), "ingen andre sælger den"
  end
  if cheapest < floor then
    return math.max(market, floor), "billigste er under minimum: sat til normalpris"
  end
  if cheapest > ceiling then
    return math.floor(ceiling), "billigste er meget dyr: sat til 3x normalpris"
  end
  return cheapest - 1, "underbyder billigste med 1c"
end

-- ---------- live search queue ----------
local sorts = { { sortOrder = Enum and Enum.AuctionHouseSortOrder and Enum.AuctionHouseSortOrder.Price or 0, reverseSort = false } }

local function cheapestOther(itemID, itemKey)
  -- Commodities
  local n = C_AuctionHouse.GetNumCommoditySearchResults and C_AuctionHouse.GetNumCommoditySearchResults(itemID) or 0
  if n > 0 then
    for i = 1, n do
      local r = C_AuctionHouse.GetCommoditySearchResultInfo(itemID, i)
      if r and (r.numOwnerItems or 0) < (r.quantity or 0) then return r.unitPrice, true end
    end
    return nil, true
  end
  n = C_AuctionHouse.GetNumItemSearchResults and C_AuctionHouse.GetNumItemSearchResults(itemKey) or 0
  for i = 1, n do
    local r = C_AuctionHouse.GetItemSearchResultInfo(itemKey, i)
    if r and not r.containsOwnerItem and r.buyoutAmount then
      return math.floor(r.buyoutAmount / math.max(1, r.quantity or 1)), false
    end
  end
  return nil, false
end

function Trade:NextScan()
  if self.busy or #self.queue == 0 then return end
  local job = table.remove(self.queue, 1)
  self.busy = job
  job.itemKey = job.itemKey or C_AuctionHouse.MakeItemKey(job.itemID)
  local ok, err = pcall(C_AuctionHouse.SendSearchQuery, job.itemKey, sorts, true)
  if not ok then
    Trade.lastError = "AH-søgning fejlede: " .. tostring(err)
    C_Timer.After(0, function() Trade:Finish(job, true) end)
    return
  end
  local this = job
  C_Timer.After(SCAN_TIMEOUT, function()
    if Trade.busy == this then Trade:Finish(this, true) end
  end)
end

function Trade:Finish(job, timedOut)
  self.busy = nil
  local cheapest, commodity
  if not timedOut then cheapest, commodity = cheapestOther(job.itemID, job.itemKey) end
  self.scan[job.itemID] = { at = time(), cheapest = cheapest, commodity = commodity, failed = timedOut }
  if job.done then job.done(cheapest, timedOut) end
  if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
  C_Timer.After(0.3, function() Trade:NextScan() end)
end

function Trade:Scan(itemID, itemKey, done)
  table.insert(self.queue, { itemID = itemID, itemKey = itemKey, done = done })
  self:NextScan()
end

local searchEvents = CreateFrame("Frame")
searchEvents:RegisterEvent("COMMODITY_SEARCH_RESULTS_UPDATED")
searchEvents:RegisterEvent("ITEM_SEARCH_RESULTS_UPDATED")
searchEvents:RegisterEvent("OWNED_AUCTIONS_UPDATED")
searchEvents:SetScript("OnEvent", function(_, event, arg)
  if event == "OWNED_AUCTIONS_UPDATED" then
    Trade:ReadOwned()
    return
  end
  local job = Trade.busy
  if not job then return end
  local id = event == "COMMODITY_SEARCH_RESULTS_UPDATED" and arg or (type(arg) == "table" and arg.itemID)
  if id == job.itemID then Trade:Finish(job, false) end
end)

-- ---------- Post ----------
-- Bag items the analysis knows and the AH accepts, one row per item id.
function Trade:PostRows()
  local rows, byId = {}, {}
  if not (C_Container and C_Container.GetContainerNumSlots and ItemLocation) then return rows end
  local cut = (WoWAH_Data and WoWAH_Data.cut) or 0.05
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID and not info.isBound then
        local d = itemData(info.itemID, info.hyperlink)
        local loc = ItemLocation:CreateFromBagAndSlot(bag, slot)
        local valid = true
        if C_AuctionHouse.IsSellItemValid then
          local ok, res = pcall(C_AuctionHouse.IsSellItemValid, loc, false)
          valid = not ok or res
        end
        if d and d[MARKET] and d[FLAG] ~= 1 and valid then
          local row = byId[info.itemID]
          if not row then
            local name, _, quality = itemInfo(info.hyperlink or info.itemID)
            row = { info.itemID, name or ("Item " .. info.itemID), quality or 1, 0, d = d, locs = {}, cut = cut }
            byId[info.itemID] = row
            rows[#rows + 1] = row
          end
          if row.isCommodity == nil and C_AuctionHouse.GetItemCommodityStatus and Enum and Enum.ItemCommodityStatus then
            local ok, st = pcall(C_AuctionHouse.GetItemCommodityStatus, loc)
            if ok then row.isCommodity = st == Enum.ItemCommodityStatus.Commodity end
          end
          row[4] = row[4] + (info.stackCount or 1)
          row.locs[#row.locs + 1] = { loc = loc, count = info.stackCount or 1 }
        end
      end
    end
  end
  table.sort(rows, function(a, b) return (a.d[MARKET] * a[4]) > (b.d[MARKET] * b[4]) end)
  for _, row in ipairs(rows) do
    local s = self.scan[row[1]]
    if s and not s.failed then
      row.price, row.why = Trade.pickPrice(row.d, s.cheapest, row.cut)
      row.commodity = row.isCommodity
      if row.commodity == nil then row.commodity = s.commodity end
    end
  end
  return rows
end

function Trade:ScanAll(rows)
  for _, row in ipairs(rows) do
    if not self.scan[row[1]] or time() - self.scan[row[1]].at > 300 then
      self:Scan(row[1])
    end
  end
end

-- Must be called from a click: the game only allows posting on a hardware event.
function Trade:PostNext(rows)
  for _, row in ipairs(rows) do
    if row.price and not row.posted then
      local first = row.locs[1]
      local ok, err
      if row.commodity then
        ok, err = pcall(C_AuctionHouse.PostCommodity, first.loc, POST_DURATION, row[4], row.price)
      else
        ok, err = pcall(C_AuctionHouse.PostItem, first.loc, POST_DURATION, first.count, nil, row.price * first.count)
      end
      row.posted = true
      self.scan[row[1]] = nil  -- re-scan before posting it again
      print(string.format("|cff66ccffAH Tooltip:|r %s %s x%d à %s", ok and "Satte op:" or "Kunne ikke sætte op:",
        row[2], row.commodity and row[4] or first.count, money(row.price)) .. (ok and "" or (" (" .. tostring(err) .. ")")))
      return true
    end
  end
  print("|cff66ccffAH Tooltip:|r Intet klar til at sætte op. Tryk Scan først.")
  return false
end

-- ---------- Cancel ----------
Trade.owned = {}

function Trade:QueryOwned()
  if C_AuctionHouse.QueryOwnedAuctions then C_AuctionHouse.QueryOwnedAuctions(sorts) end
end

function Trade:ReadOwned()
  local owned = {}
  local n = C_AuctionHouse.GetNumOwnedAuctions and C_AuctionHouse.GetNumOwnedAuctions() or 0
  for i = 1, n do
    local a = C_AuctionHouse.GetOwnedAuctionInfo(i)
    if a and a.status == 0 and a.itemKey and a.buyoutAmount then  -- 0 = active
      local name, _, quality = itemInfo(a.itemLink or a.itemKey.itemID)
      owned[#owned + 1] = { a.itemKey.itemID, name or ("Item " .. a.itemKey.itemID), quality or 1, a.quantity or 1,
        auctionID = a.auctionID, itemKey = a.itemKey, unit = math.floor(a.buyoutAmount / math.max(1, a.quantity or 1)) }
    end
  end
  self.owned = owned
  if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
end

function Trade:CancelRows()
  for _, row in ipairs(self.owned) do
    local s = self.scan[row[1]]
    row.cheapest = s and s.cheapest
    row.scanned = s ~= nil
    row.undercut = s and s.cheapest and s.cheapest < row.unit or false
  end
  return self.owned
end

function Trade:ScanOwned()
  local seen = {}
  for _, row in ipairs(self.owned) do
    if not seen[row[1]] then
      seen[row[1]] = true
      self.scan[row[1]] = nil
      self:Scan(row[1], row.itemKey)
    end
  end
end

-- Must be called from a click.
function Trade:CancelNext()
  for i, row in ipairs(self:CancelRows()) do
    if row.undercut and not row.cancelled then
      local ok, err = pcall(C_AuctionHouse.CancelAuction, row.auctionID)
      row.cancelled = true
      print(string.format("|cff66ccffAH Tooltip:|r %s %s (din pris %s, billigste %s)",
        ok and "Annullerede" or "Kunne ikke annullere", row[2], money(row.unit), money(row.cheapest))
        .. (ok and "" or (" (" .. tostring(err) .. ")")))
      return true
    end
  end
  print("|cff66ccffAH Tooltip:|r Ingen underbudte auktioner. Tryk Scan for at tjekke igen.")
  return false
end

-- ---------- Regnskab (ledger) ----------
-- Every AH invoice mail is stored once: sales ("seller") and purchases ("buyer").
local function ledger()
  WoWAHTooltipDB.ledger = WoWAHTooltipDB.ledger or {}
  return WoWAHTooltipDB.ledger
end

function Trade:ReadMail()
  if not (GetInboxNumItems and GetInboxInvoiceInfo) then return end
  local log, added = ledger(), 0
  local now = time()
  for i = 1, GetInboxNumItems() do
    local _, _, _, subject, mailMoney, _, daysLeft = GetInboxHeaderInfo(i)
    local invoiceType, itemName, _, bid, _, deposit, consignment, _, _, _, count = GetInboxInvoiceInfo(i)
    if (invoiceType == "seller" or invoiceType == "buyer") and itemName and daysLeft then
      -- When the mail arrived: AH mail lasts 30 days. Same mail = same hour (± 1).
      local when = now - math.floor((MAIL_DAYS - daysLeft) * 86400)
      local base = table.concat({ invoiceType, itemName, bid or 0, count or 1 }, "|") .. "|"
      local hour = math.floor(when / 3600 + 0.5)
      local known = log[base .. hour] or log[base .. (hour - 1)] or log[base .. (hour + 1)]
      if not known then
        local gold = bid or 0
        if invoiceType == "seller" then
          -- What the sale paid out: the mail's money, or from the invoice once the money is taken.
          gold = (mailMoney and mailMoney > 0) and mailMoney or ((bid or 0) - (consignment or 0) + (deposit or 0))
        end
        log[base .. hour] = { t = when, kind = invoiceType == "seller" and "s" or "b", name = itemName,
          n = count or 1, gold = gold }
        added = added + 1
      end
    end
  end
  if added > 0 then
    print(string.format("|cff66ccffAH Tooltip:|r Regnskab: %d nye AH-handler fra posten.", added))
    if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
  end
end

-- Totals for the last `days` days: sales income, purchase cost.
function Trade:Totals(days)
  local since, sold, bought = time() - days * 86400, 0, 0
  for _, e in pairs(ledger()) do
    if e.t >= since then
      if e.kind == "s" then sold = sold + e.gold else bought = bought + e.gold end
    end
  end
  return sold, bought
end

-- Per item over the last 30 days: units and gold sold and bought, and the
-- result (sales minus what the sold units cost, at the average purchase price).
function Trade:LedgerRows()
  local since, by = time() - 30 * 86400, {}
  for _, e in pairs(ledger()) do
    if e.t >= since then
      local r = by[e.name]
      if not r then
        r = { e.name, e.name, 1, soldN = 0, soldG = 0, boughtN = 0, boughtG = 0 }
        by[e.name] = r
      end
      if e.kind == "s" then r.soldN, r.soldG = r.soldN + e.n, r.soldG + e.gold
      else r.boughtN, r.boughtG = r.boughtN + e.n, r.boughtG + e.gold end
    end
  end
  local rows = {}
  for _, r in pairs(by) do
    local _, _, quality = itemInfo(r[2])
    r[3] = quality or 1
    local cost = r.boughtN > 0 and r.boughtG / r.boughtN * math.min(r.soldN, r.boughtN) or 0
    r.result = r.soldN > 0 and (r.soldG - cost) or nil  -- nil: bought, not sold yet
    rows[#rows + 1] = r
  end
  table.sort(rows, function(a, b) return (a.result or -1e15) > (b.result or -1e15) end)
  return rows
end

local mailEvents = CreateFrame("Frame")
mailEvents:RegisterEvent("MAIL_INBOX_UPDATE")
mailEvents:SetScript("OnEvent", function() Trade:ReadMail() end)

-- ---------- Watchlist (phone alarms) ----------
-- One list per character in WoWAHTooltipDB.watchChars["Name-Realm"].
-- WoWAHTooltipDB.watchLines holds all characters' entries as
-- "key;maxprice;minqty;name;character" for the sync script on the PC, which
-- checks them against each new price file and pushes to WoWAHTooltipDB.ntfy
-- (an ntfy.sh topic). The game writes SavedVariables on /reload and logout.
local Watch = {}

local function parseMoney(text)
  local t = (text or ""):lower():gsub("%s+", "")
  if t == "" then return nil end
  if t:match("^%d+%.?%d*$") then return math.floor(tonumber(t) * 10000 + 0.5) end
  if (t:gsub("%d+[gsc]", "")) ~= "" then return nil end
  local g, s, c = t:match("(%d+)g"), t:match("(%d+)s"), t:match("(%d+)c")
  return (tonumber(g) or 0) * 10000 + (tonumber(s) or 0) * 100 + (tonumber(c) or 0)
end

local function plainMoney(copper)
  local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
  local out = (g > 0 and (g .. "g") or "") .. (s > 0 and (s .. "s") or "") .. ((c > 0 and g == 0) and (c .. "c") or "")
  return out ~= "" and out or "1c"
end

local function charKey()
  return (UnitName and UnitName("player") or "?") .. "-" .. (GetRealmName and GetRealmName() or "?")
end

function Watch:List()
  local all = WoWAHTooltipDB.watchChars or {}
  WoWAHTooltipDB.watchChars = all
  local me = charKey()
  if not all[me] then
    -- Version 1.4 kept one shared list: it becomes the first character's list.
    all[me] = WoWAHTooltipDB.watch or {}
    WoWAHTooltipDB.watch = nil
  end
  return all[me]
end

-- watchlist.txt lines: "13468 80g x20  # Black Lotus"
function Watch:Save()
  self:List()
  local lines = {}
  for char, list in pairs(WoWAHTooltipDB.watchChars) do
    for _, w in ipairs(list) do
      lines[#lines + 1] = table.concat({ w.item, w.price, w.qty or 1,
        (tostring(w.name):gsub("[;\"\\]", "")), (char:gsub("[;\"\\]", "")) }, ";")
    end
  end
  table.sort(lines)
  WoWAHTooltipDB.watchLines = lines
  WoWAHTooltipDB.watchAt = time()
end

-- "Black Lotus 80g", "13468 1g 50s x20" or a shift-clicked item link plus a price.
function Watch:Parse(text)
  text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
  local key, name
  local link = text:match("|H(item:[^|]+)|h")
  if link then
    local id = tonumber(link:match("^item:(%d+)"))
    name = text:match("|h%[(.-)%]|h")
    key = id and (variantKey(id, link) or tostring(id))
    text = text:gsub("|c%x+|H.-|h.-|h|r", ""):gsub("|H.-|h.-|h", "")
  end
  local words = {}
  for w in text:gmatch("%S+") do words[#words + 1] = w end
  local qty = 1
  if #words > 0 and words[#words]:lower():match("^x%d+$") then
    qty = tonumber(words[#words]:sub(2)); table.remove(words)
  end
  -- The price is the last one or two words ("1g 50s").
  local price, used = nil, 0
  for n = math.min(3, #words), 1, -1 do
    local p = parseMoney(table.concat(words, "", #words - n + 1, #words))
    if p and p > 0 and (key or #words > n) then price, used = p, n; break end
  end
  if not price then return nil, "Skriv en pris, fx 80g eller 1g 50s." end
  for _ = 1, used do table.remove(words) end
  if not key then
    local rest = table.concat(words, " ")
    if rest == "" then return nil, "Skriv navnet på varen (eller shift-klik den)." end
    if rest:match("^%d+:?%d*$") then
      key = rest
      name = itemInfo(tonumber(rest:match("^(%d+)"))) or ("Item " .. rest)
    else
      local _, cachedLink = itemInfo(rest)
      local id = cachedLink and tonumber(cachedLink:match("item:(%d+)"))
      if not id then
        return nil, "Kender ikke \"" .. rest .. "\". Shift-klik varen ind i feltet, eller højreklik den i en fane."
      end
      key, name = tostring(id), rest
    end
  end
  return { item = key, name = name or key, price = price, qty = qty }
end

function Watch:Add(text)
  local w, err = self:Parse(text)
  if not w then
    print("|cff66ccffAH Tooltip:|r " .. err)
    return false
  end
  local list = self:List()
  for i, old in ipairs(list) do
    if old.item == w.item then table.remove(list, i); break end
  end
  list[#list + 1] = w
  self:Save()
  print(string.format("|cff66ccffAH Tooltip:|r %s er på watchlist: besked når den er til salg til %s%s. "
    .. (WoWAHTooltipDB.ntfy and "Telefonen får den efter /reload eller logout." or "Sæt telefon-alarm op med /ahtt ntfy <emne>."),
    w.name, money(w.price), (w.qty or 1) > 1 and (" (mindst " .. w.qty .. " stk.)") or ""))
  return true
end

function Watch:Remove(item)
  local list = self:List()
  for i, w in ipairs(list) do
    if w.item == item then
      table.remove(list, i)
      self:Save()
      print("|cff66ccffAH Tooltip:|r Fjernet fra watchlist: " .. w.name)
      return true
    end
  end
  return false
end

function Watch:Find(itemID, vkey)
  for _, w in ipairs(self:List()) do
    if w.item == vkey or w.item == tostring(itemID) then return w end
  end
end

-- A sensible starting price for an item: the analysis' buy limit, else 80 % of normal.
function Watch:Suggest(key)
  local items = WoWAH_Data and WoWAH_Data.items
  local id = tonumber(tostring(key):match("^(%d+)"))
  local d = items and (items[key] or items[id])
  if not d then return nil end
  return d[BUY_BELOW] or (d[MARKET] and math.floor(d[MARKET] * 0.8))
end

function Watch:Rows()
  local items = WoWAH_Data and WoWAH_Data.items
  local rows = {}
  for _, w in ipairs(self:List()) do
    local id = tonumber(w.item:match("^(%d+)"))
    local d = items and (items[w.item] or (id and tostring(id) == w.item and items[id]))
    local _, _, quality = id and itemInfo(id)
    rows[#rows + 1] = { w.item, w.name, quality or 1, w = w, d = d }
  end
  return rows
end

local WATCH_POPUP = {
  text = "Tilføj til watchlist (telefon-alarm):\nnavn eller shift-klik varen, maks-pris og evt. antal\nfx  Black Lotus 80g   eller   Runecloth 45s x20",
  button1 = ACCEPT or "OK",
  button2 = CANCEL or "Annuller",
  hasEditBox = true,
  editBoxWidth = 320,
  maxLetters = 200,
  OnShow = function(self, data)
    local box = self.editBox or self.EditBox
    box:SetText(data or "")
    box:SetFocus()
    Watch.popupBox = box
  end,
  OnHide = function() Watch.popupBox = nil end,
  OnAccept = function(self)
    local box = self.editBox or self.EditBox
    if Watch:Add(box:GetText()) and Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
  end,
  EditBoxOnEnterPressed = function(box)
    local parent = box:GetParent()
    if Watch:Add(box:GetText()) then
      parent:Hide()
      if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    end
  end,
  EditBoxOnEscapePressed = function(box) box:GetParent():Hide() end,
  timeout = 0,
  whileDead = true,
  hideOnEscape = true,
}
if StaticPopupDialogs then StaticPopupDialogs.WOWAH_WATCH_ADD = WATCH_POPUP end

-- text: prefilled, e.g. "Black Lotus 80g".
function Watch:Ask(text)
  if StaticPopup_Show then StaticPopup_Show("WOWAH_WATCH_ADD", nil, nil, text) end
end

-- Prefill from a panel row (right-click).
function Watch:AskRow(row)
  if not row then return end
  local key = tostring(row[1])
  local price = self:Suggest(key) or row.unit or row[5]
  local link = select(2, itemInfo(tonumber(key:match("^(%d+)")) or 0))
  local label = key:find(":") and key or (row[2] or key)
  self:Ask(label .. (price and (" " .. plainMoney(price)) or " "))
end

-- Shift-click an item (bags, AH, chat) while the box is open puts its link in the box.
if hooksecurefunc and HandleModifiedItemClick then
  hooksecurefunc("HandleModifiedItemClick", function(link)
    local box = Watch.popupBox
    if box and box:IsVisible() and link and IsModifiedClick and IsModifiedClick("CHATLINK") then
      local price = Watch:Suggest(tostring(tonumber(link:match("item:(%d+)")) or ""))
      box:SetText(link .. (price and (" " .. plainMoney(price)) or " "))
    end
  end)
end

local ROW_H = 20
local DEFAULT_W, DEFAULT_H = 800, 540      -- used when the AH window's size is unknown
local TOP_H, BOTTOM_H = 46, 62             -- title + column headers, footer + buttons
local NAME_SHARE = 0.30                    -- part of the width used by the item name
local SELL_TO = { "AH", "Vendor", "DE" }
local QCOLOR = { [0] = "9d9d9d", "ffffff", "1eff00", "0070dd", "a335ee", "ff8000" }

local function qname(row)
  return string.format("|cff%s%s|r", QCOLOR[row[3] or 1] or "ffffff", row[2] or "?")
end

local function short(copper)
  if not copper then return "–" end
  return money(copper)
end

local function deSkillOk(row)
  local skill = WoWAHTooltipDB.enchanting
  return not (skill and row[9] and row[9] > skill)
end

-- "Kun det jeg har råd til": hide what costs more than the gold on this character,
-- and count quantity and profit for what the gold covers.
local function purse() return GetMoney and GetMoney() or 0 end

local function affordQty(r)
  local qty, price = r[4] or 0, r[5]
  if not (WoWAHTooltipDB.afford and price and price > 0) then return qty end
  return math.min(qty, math.floor(purse() / price))
end

local function affordProfit(r)
  local qty, can = r[4] or 0, affordQty(r)
  if can == qty or qty == 0 or not r[6] then return r[6] end
  return math.floor(r[6] * can / qty)
end

-- A buy for resale on the AH only pays off once everything cheaper than your
-- price is gone. With "råd til" on, a buy stays only when you can buy all of
-- that up right now: on Forever new, cheaper listings arrive faster than the
-- old ones sell, so waiting for them to clear does not work (Daniel's rule).
-- AFFORD_CLEAR_DAYS > 0 would also keep buys whose leftovers sell within that time.
local AFFORD_CLEAR_DAYS = 0

local function clearsSoon(r)
  local below = r[9]
  if (r[8] or 1) ~= 1 or not below then return true end   -- vendor/disenchant, or older data
  local items = WoWAH_Data and WoWAH_Data.items
  local d = items and items[r[1]]
  local limit = r[5] or 0
  -- What buying everything under the normal price costs: the suggested units at
  -- the limit, the rest (dearer, or beyond two days of sales) at the normal price.
  local cheap = math.min(below, r[4] or 0)
  local cost = cheap * limit + (below - cheap) * ((d and d[MARKET]) or limit)
  local gold = purse()
  if gold >= cost then return true end
  local can = limit > 0 and math.min(below, math.floor(gold / limit)) or 0
  local perDay = d and d[SOLD_DAY] or 0
  return below - can <= perDay * AFFORD_CLEAR_DAYS
end

-- Columns after the name: { header, width, function(row) -> text, function(row) -> sort value }
-- afford(row) -> what one unit costs, for the "råd til" filter; affordOk(row) -> extra test.
local TABS = {
  { key = "buy", title = "Køb nu", hint = "Billigere end normalt: køb og sælg igen.",
    afford = function(r) return r[5] end,
    affordOk = clearsSoon,
    cols = { { "Antal", 50, function(r) return affordQty(r) end,
               function(r) return affordQty(r) end },
             { "Betal højst", 100, function(r) return short(r[5]) end,
               function(r) return r[5] end },
             { "Profit i alt", 110, function(r) return "|cff33ff33" .. short(affordProfit(r)) .. "|r" end,
               function(r) return affordProfit(r) end },
             { "Sælg til", 60, function(r) return SELL_TO[r[8]] or "AH" end,
               function(r) return SELL_TO[r[8]] or "AH" end } } },
  { key = "sell", title = "Sælg nu", hint = "Dyrere end normalt lige nu: sælg hvis du har dem.",
    cols = { { "Billigst nu", 100, function(r) return short(r[4]) end,
               function(r) return r[4] end },
             { "Normalpris", 100, function(r) return short(r[5]) end,
               function(r) return r[5] end },
             { "Over normal", 80, function(r) return "|cffffd919+" .. (r[6] or 0) .. "%|r" end,
               function(r) return r[6] end } } },
  { key = "flip", title = "Flip", hint = "Køb under, sælg over: stor afstand og godt salg.",
    afford = function(r) return r[4] end,
    cols = { { "Køb under", 100, function(r) return short(r[4]) end,
               function(r) return r[4] end },
             { "Sælg over", 100, function(r) return short(r[5]) end,
               function(r) return r[5] end },
             { "Margin", 90, function(r) return "|cff33ff33" .. short(r[6]) .. "|r" end,
               function(r) return r[6] end },
             { "Salg/dag", 50, function(r) return r[7] and string.format("%.0f", r[7]) or "–" end,
               function(r) return r[7] end } } },
  { key = "de", title = "Disenchant", hint = "Køb, disenchant og sælg materialerne på AH.",
    filter = deSkillOk,
    afford = function(r) return r[5] end,
    cols = { { "Antal", 50, function(r) return affordQty(r) end,
               function(r) return affordQty(r) end },
             { "Betal højst", 100, function(r) return short(r[5]) end,
               function(r) return r[5] end },
             { "Profit i alt", 110, function(r) return "|cff33ff33" .. short(affordProfit(r)) .. "|r" end,
               function(r) return affordProfit(r) end },
             { "Ench.", 50, function(r) return r[9] or "–" end,
               function(r) return r[9] end } } },
  { key = "snipe", title = "Sniper", hint = "Fuld scan af AH: opslag under din grænse (standard 60 % af normalpris) eller under vendorpris.",
    rows = function() return Trade.snipe.rows end,
    afford = function(r) return r.unit end,
    buttons = { { "Scan hele AH", function() Trade:SnipeScan() end } },
    cols = { { "Antal", 50, function(r) return r[4] end,
               function(r) return r[4] end },
             { "Pris/stk", 130, function(r) return short(r.unit) .. string.format(" |cff999999(%d%%)|r", r.pct) end,
               function(r) return r.unit end },
             { "Normalpris", 100, function(r) return short(r.market) end,
               function(r) return r.market end },
             { "Profit", 110, function(r) return "|cff33ff33" .. short(r.profit) .. "|r" .. (r.vendor and " V" or "") end,
               function(r) return r.profit end } } },
  { key = "craft", title = "Crafting", hint = "Opskrifter med overskud lige nu. Hold musen over for materialer, klik for at søge efter dem.",
    rows = function() return Trade:CraftRows() end,
    onClick = function(r) Trade:ShopForCraft(r) end,
    onEnter = function(owner, r) Trade:CraftTooltip(owner, r) end,
    cols = { { "Fag", 130, function(r) return r[4] .. ((r[5] or 0) > 0 and (" " .. r[5]) or "") end,
               function(r) return r[4] .. string.format("%04d", r[5] or 0) end },
             { "Profit/craft", 100, function(r) return "|cff33ff33" .. short(r[6]) .. "|r" end,
               function(r) return r[6] end },
             { "Profit/dag", 110, function(r) return short(r[7]) end,
               function(r) return r[7] end } } },
  { key = "post", title = "Post", hint = "Dine varer i tasken. Scan tjekker AH live, Post sætter næste op (ét klik pr. opslag, 24 t).",
    rows = function() Panel.postRows = Trade:PostRows(); return Panel.postRows end,
    onShow = function() Trade:ScanAll(Trade:PostRows()) end,
    buttons = { { "Scan", function() Trade:ScanAll(Panel.postRows or Trade:PostRows()) end },
                { "Post næste", function() Trade:PostNext(Panel.postRows or Trade:PostRows()); Panel:Refresh() end } },
    cols = { { "Antal", 50, function(r) return r[4] end,
               function(r) return r[4] end },
             { "Normalpris", 95, function(r) return short(r.d[MARKET]) end,
               function(r) return r.d[MARKET] end },
             { "Sæt op til", 95, function(r)
                 if r.posted then return "|cff999999sat op|r" end
                 local sc = Trade.scan[r[1]]
                 if not sc then return "|cff999999scanner …|r" end
                 if sc.failed then return "|cffff5555intet svar|r" end
                 return "|cff33ff33" .. short(r.price) .. "|r" end,
               function(r) return r.price end },
             { "Billigste", 95, function(r)
                 local sc = Trade.scan[r[1]]
                 return sc and not sc.failed and (sc.cheapest and short(sc.cheapest) or "ingen") or "" end,
               function(r) return Trade.scan[r[1]] and Trade.scan[r[1]].cheapest end } } },
  { key = "cancel", title = "Cancel", hint = "Dine auktioner. Røde er underbudt. Annuller næste (ét klik pr. auktion; depositum går tabt).",
    rows = function() Panel.cancelRows = Trade:CancelRows(); return Panel.cancelRows end,
    onShow = function() Trade:QueryOwned(); C_Timer.After(1, function() Trade:ScanOwned() end) end,
    buttons = { { "Scan", function() Trade:QueryOwned(); C_Timer.After(1, function() Trade:ScanOwned() end) end },
                { "Annuller næste", function() Trade:CancelNext(); Panel:Refresh() end } },
    cols = { { "Antal", 50, function(r) return r[4] end,
               function(r) return r[4] end },
             { "Din pris", 95, function(r) return short(r.unit) end,
               function(r) return r.unit end },
             { "Billigste", 95, function(r)
                 if not r.scanned then return "|cff999999scanner …|r" end
                 return r.cheapest and short(r.cheapest) or "ingen andre" end,
               function(r) return r.cheapest end },
             { "Status", 95, function(r)
                 if r.cancelled then return "|cff999999annulleret|r" end
                 if not r.scanned then return "" end
                 return r.undercut and "|cffff5555underbudt|r" or "|cff33ff33billigst|r" end,
               function(r) return r.scanned and (r.undercut and 1 or 0) or nil end } } },
  { key = "ledger", title = "Regnskab", hint = "Dine AH-køb og -salg fra posten (åbn postkassen for at opdatere). Sidste 30 dage.",
    rows = function() return Trade:LedgerRows() end,
    onClick = function() end,
    cols = { { "Solgt", 60, function(r) return r.soldN > 0 and r.soldN or "–" end,
               function(r) return r.soldN end },
             { "Indtægt", 95, function(r) return r.soldG > 0 and short(r.soldG) or "–" end,
               function(r) return r.soldG end },
             { "Købt for", 95, function(r) return r.boughtG > 0 and short(r.boughtG) .. " (" .. r.boughtN .. ")" or "–" end,
               function(r) return r.boughtG end },
             { "Resultat", 95, function(r)
                 if not r.result then return "|cff999999på lager|r" end
                 return (r.result >= 0 and "|cff33ff33" or "|cffff5555-") .. short(math.abs(r.result)) .. "|r" end,
               function(r) return r.result end } } },
  { key = "watch", title = "Watchlist", hint = "Telefon-alarm når en vare er til salg til din pris. Højreklik en vare i de andre faner for at tilføje.",
    rows = function() return Watch:Rows() end,
    always = true,
    buttons = { { "Tilføj vare", function() Watch:Ask("") end } },
    onRightClick = function(r) Watch:Remove(r[1]); Panel:Refresh() end,
    cols = { { "Maks pris", 100, function(r) return short(r.w.price) end,
               function(r) return r.w.price end },
             { "Min. antal", 60, function(r) return (r.w.qty or 1) > 1 and r.w.qty or "1" end,
               function(r) return r.w.qty or 1 end },
             { "Billigst nu", 100, function(r) return r.d and short(r.d[CUR_MIN]) or "–" end,
               function(r) return r.d and r.d[CUR_MIN] end },
             { "Status", 100, function(r)
                 local cur = r.d and r.d[CUR_MIN]
                 if not cur then return "|cff999999ukendt|r" end
                 return cur <= r.w.price and "|cff33ff33til din pris|r" or "|cff999999over grænsen|r" end,
               function(r) return r.d and r.d[CUR_MIN] and (r.d[CUR_MIN] <= r.w.price and 1 or 0) or nil end } } },
}

local function ahFrame()
  if AuctionHouseFrame and AuctionHouseFrame:IsShown() then return AuctionHouseFrame end
  if AuctionFrame and AuctionFrame:IsShown() then return AuctionFrame end
end

local function searchAH(name)
  if not name then return end
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact and pcall(api.MultiSearchExact, "WoWAHTooltip", { name }) then
    return
  end
  if AuctionHouseFrame and AuctionHouseFrame:IsShown() and AuctionHouseFrame.SearchBar then
    if AuctionHouseFrame.SetDisplayMode and AuctionHouseFrameDisplayMode then
      pcall(AuctionHouseFrame.SetDisplayMode, AuctionHouseFrame, AuctionHouseFrameDisplayMode.Buy)
    end
    AuctionHouseFrame.SearchBar.SearchBox:SetText(name)
    AuctionHouseFrame.SearchBar:StartSearch()
  elseif BrowseName and AuctionFrameBrowse_Search then
    BrowseName:SetText(name)
    AuctionFrameBrowse_Search()
  end
end

-- ---------- Sniper: whole-AH scan for listings far below normal ----------
local SNIPE_COOLDOWN = 15 * 60   -- the game allows a full scan every 15 minutes
local SNIPE_FRAME_MS = 10        -- work per frame while reading a scan
local SNIPE_CHUNK = 4000
local SNIPE_MIN_SALES = 0.5      -- skip items that hardly sell (except vendor flips)
Trade.snipe = { rows = {}, at = nil, busy = false }

function Trade:SnipeScan()
  if not (C_AuctionHouse and C_AuctionHouse.ReplicateItems) then
    print("|cff66ccffAH Tooltip:|r Fuld scan findes ikke i denne klient.")
    return
  end
  local last = WoWAHTooltipDB.snipeAt or 0
  if time() - last < SNIPE_COOLDOWN then
    print(string.format("|cff66ccffAH Tooltip:|r Spillet tillader en fuld scan hvert 15. minut. Vent %d min.",
      math.ceil((SNIPE_COOLDOWN - (time() - last)) / 60)))
    return
  end
  if self.snipe.busy then return end
  WoWAHTooltipDB.snipeAt = time()
  self.snipe.busy, self.snipe.reading = true, false
  C_AuctionHouse.ReplicateItems()
  -- No answer from the server: give up instead of showing "Scanner ..." forever.
  C_Timer.After(90, function()
    if Trade.snipe.busy and not Trade.snipe.reading then
      Trade.snipe.busy = false
      print("|cff66ccffAH Tooltip:|r Scan: intet svar fra auktionshuset. Prøv igen om lidt.")
      if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    end
  end)
  if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
end

-- Reads the scan a little each frame (about 10 ms), so the game keeps running.
-- The list event fires many times while a scan arrives: only one reader runs.
function Trade:SnipeRead()
  local items = WoWAH_Data and WoWAH_Data.items
  if not items then self.snipe.busy = false; return end
  if self.snipe.reading then return end
  self.snipe.reading = true
  local clock = debugprofilestop or function() return 0 end
  local cut = WoWAH_Data.cut or 0.05
  local pct = (WoWAHTooltipDB.snipePct or 60) / 100
  local n = C_AuctionHouse.GetNumReplicateItems()
  local found, live, i = {}, {}, 0
  local function trim(keep)
    table.sort(found, function(a, b) return a.profit > b.profit end)
    for k = #found, keep + 1, -1 do found[k] = nil end
  end
  local function read()
    local started = clock()
    local stop = math.min(n, i + SNIPE_CHUNK)
    while i < stop do
      if i % 200 == 0 and clock() - started > SNIPE_FRAME_MS then break end
      local name, _, count, quality, _, _, _, _, _, buyout, _, _, _, _, _, _, itemID = C_AuctionHouse.GetReplicateItemInfo(i)
      i = i + 1
      if itemID and buyout and buyout > 0 then
        local c = math.max(1, count or 1)
        local l = live[itemID]
        if not l then live[itemID] = { buyout / c, c }
        else l[1] = math.min(l[1], buyout / c); l[2] = l[2] + c end
      end
      local d = itemID and buyout and buyout > 0 and items[itemID]
      if d and d[MARKET] and d[FLAG] == nil then
        count = math.max(1, count or 1)
        local unit = buyout / count
        local market, vendor = d[MARKET], d[VENDOR_SELL] or 0
        local profit
        if vendor > 0 and unit < vendor then
          profit = (vendor - unit) * count                      -- a vendor pays more: sure profit
        elseif unit <= market * pct and (d[SOLD_DAY] or 0) >= SNIPE_MIN_SALES then
          profit = (market * (1 - cut) - unit) * count
        end
        if profit and profit > 0 then
          found[#found + 1] = { itemID, name or ("Item " .. itemID), quality or 1, count, unit = unit,
            market = market, pct = math.floor(unit / market * 100 + 0.5), profit = profit, vendor = vendor > 0 and unit < vendor }
        end
      end
    end
    if #found > 2000 then trim(200) end
    if i < n then
      return false
    else
      trim(200)
      Trade.snipe.rows, Trade.snipe.at, Trade.snipe.busy, Trade.snipe.reading = found, time(), false, false
      -- The scan is the whole AH right now: use it for "cheapest now" in tooltips and tabs.
      for id, d in pairs(items) do
        if type(id) == "number" then
          local l = live[id]
          d[CUR_MIN] = l and math.floor(l[1] + 0.5) or nil
          d[CUR_QTY] = l and l[2] or 0
        end
      end
      WoWAH_Data.liveAt = time()
      print(string.format("|cff66ccffAH Tooltip:|r Fuld scan: %d auktioner tjekket, %d gode køb.", n, #found))
      if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
      return true
    end
  end
  local function step()
    local ok, done = pcall(read)
    if not ok then
      Trade.snipe.busy, Trade.snipe.reading = false, false
      Trade.lastError = "Scan fejlede: " .. tostring(done)
      print("|cff66ccffAH Tooltip:|r " .. Trade.lastError)
      if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    elseif not done then
      C_Timer.After(0, step)
    end
  end
  step()
end

local snipeEvents = CreateFrame("Frame")
snipeEvents:RegisterEvent("REPLICATE_ITEM_LIST_UPDATE")
snipeEvents:SetScript("OnEvent", function()
  if Trade.snipe.busy then Trade:SnipeRead() end
end)

-- ---------- Crafting: profitable recipes for my professions ----------
local function myProfessions()
  local mine = {}
  if GetProfessions and GetProfessionInfo then
    for _, idx in ipairs({ GetProfessions() }) do
      if idx then
        local name, _, level = GetProfessionInfo(idx)
        if name then mine[name] = level or 0 end
      end
    end
  elseif GetNumSkillLines and GetSkillLineInfo then
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, level = GetSkillLineInfo(i)
      if name and not isHeader then mine[name] = level or 0 end
    end
  end
  return mine
end

function Trade:CraftRows()
  local all = (WoWAH_Data and WoWAH_Data.lists and WoWAH_Data.lists.craft) or {}
  if WoWAHTooltipDB.allCrafts then return all end
  local mine, any = myProfessions(), false
  for _ in pairs(mine) do any = true end
  if not any then return all end
  local out = {}
  for _, r in ipairs(all) do
    local level = mine[r[4]]
    if level and (not r[5] or r[5] == 0 or r[5] <= level) then out[#out + 1] = r end
  end
  return out
end

-- Materials of a craft row: { {id, count, unit price, from vendor}, ... }
local function craftMats(r)
  local mats = {}
  for i = 9, #r, 4 do
    if r[i] then mats[#mats + 1] = { r[i], r[i + 1], r[i + 2], r[i + 3] == 1 } end
  end
  return mats
end

local function matName(id)
  local names = WoWAH_Data and WoWAH_Data.lists and WoWAH_Data.lists.names
  return (names and names[id]) or itemInfo(id) or ("Item " .. id)
end

-- Click on a recipe: search for every AH material (Auctionator shopping list if installed).
function Trade:ShopForCraft(r)
  local names = {}
  for _, m in ipairs(craftMats(r)) do
    if not m[4] then names[#names + 1] = matName(m[1]) end
  end
  if #names == 0 then
    print("|cff66ccffAH Tooltip:|r Alle materialer købes hos en vendor.")
    return
  end
  local api = Auctionator and Auctionator.API and Auctionator.API.v1
  if api and api.MultiSearchExact and pcall(api.MultiSearchExact, "WoWAHTooltip", names) then return end
  searchAH(names[1])
  print("|cff66ccffAH Tooltip:|r Køb: " .. table.concat(names, ", "))
end

function Trade:CraftTooltip(owner, r)
  GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
  GameTooltip:AddLine(r[2] .. string.format("  (%s%s)", r[4], (r[5] or 0) > 0 and (" " .. r[5]) or ""), 1, 1, 1)
  local total = 0
  for _, m in ipairs(craftMats(r)) do
    local cost = (m[3] or 0) * m[2]
    total = total + cost
    GameTooltip:AddDoubleLine(string.format("%dx %s%s", m[2], matName(m[1]), m[4] and " (vendor)" or ""), money(cost),
      1, 1, 1, 1, 1, 1)
  end
  GameTooltip:AddDoubleLine("Materialer i alt", money(total), 0.4, 0.8, 1, 1, 1, 1)
  GameTooltip:AddDoubleLine("Fortjeneste pr. craft", money(r[6]), 0.4, 0.8, 1, 0.2, 1, 0.2)
  GameTooltip:AddLine("Klik: søg efter materialerne på AH", 0.6, 0.6, 0.6)
  GameTooltip:Show()
end

-- ---------- Mailbox: open all AH mail, send trade goods to an alt ----------
local Mail = {}

local function freeSlots()
  local free = 0
  if C_Container and C_Container.GetContainerNumFreeSlots then
    for bag = 0, (NUM_BAG_SLOTS or 4) do free = free + (C_Container.GetContainerNumFreeSlots(bag) or 0) end
  end
  return free
end

local function isAHMail(i)
  local _, _, sender = GetInboxHeaderInfo(i)
  if GetInboxInvoiceInfo(i) then return true end
  return sender and (sender:find("Auction") or sender:find("Auktion")) and true or false
end

function Mail:OpenAll()
  if self.running then return end
  Trade:ReadMail()  -- log the sales and purchases before the mail disappears
  self.running, self.taken = true, 0
  local function step()
    if not (MailFrame and MailFrame:IsShown()) then Mail.running = false; return end
    for i = GetInboxNumItems(), 1, -1 do
      if isAHMail(i) then
        local _, _, _, _, mailMoney, cod, _, itemCount = GetInboxHeaderInfo(i)
        if (cod or 0) == 0 and (mailMoney or 0) > 0 then
          TakeInboxMoney(i)
          Mail.taken = Mail.taken + 1
          C_Timer.After(0.4, step)
          return
        elseif (cod or 0) == 0 and (itemCount or 0) > 0 then
          if freeSlots() == 0 then
            print("|cff66ccffAH Tooltip:|r Tasken er fuld. Stoppede.")
            Mail.running = false
            return
          end
          AutoLootMailItem(i)
          Mail.taken = Mail.taken + 1
          C_Timer.After(0.6, step)
          return
        end
      end
    end
    Mail.running = false
    print(string.format("|cff66ccffAH Tooltip:|r Åbnede %d AH-breve.", Mail.taken))
  end
  step()
end

-- Attach up to 12 trade goods (and disenchant materials) for the alt; you press Send.
function Mail:FillForAlt()
  local alt = WoWAHTooltipDB.alt
  if not alt then
    print("|cff66ccffAH Tooltip:|r Sæt din alt først: /ahtt alt Navn")
    return
  end
  if not (SendMailFrame and SendMailFrame:IsShown()) then
    print("|cff66ccffAH Tooltip:|r Åbn fanen Send Mail først.")
    return
  end
  local mats = WoWAH_Data and WoWAH_Data.mats or {}
  local attached = 0
  for bag = 0, (NUM_BAG_SLOTS or 4) do
    for slot = 1, C_Container.GetContainerNumSlots(bag) do
      if attached >= (ATTACHMENTS_MAX_SEND or 12) then break end
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID and not info.isBound then
        local classID = select(6, itemInfoInstant(info.itemID))
        if classID == 7 or mats[info.itemID] then  -- 7 = Trade Goods
          C_Container.UseContainerItem(bag, slot)
          attached = attached + 1
        end
      end
    end
  end
  if SendMailNameEditBox then SendMailNameEditBox:SetText(alt) end
  if SendMailSubjectEditBox and SendMailSubjectEditBox:GetText() == "" then SendMailSubjectEditBox:SetText("Handelsvarer") end
  print(string.format("|cff66ccffAH Tooltip:|r Lagde %d varer i brevet til %s. Tryk Send.", attached, alt))
end

function Mail:Create()
  local f = CreateFrame("Frame", "WoWAHMailFrame", MailFrame, "BasicFrameTemplateWithInset")
  f:SetSize(200, 120)
  f:SetPoint("TOPLEFT", MailFrame, "TOPRIGHT", 4, 0)
  local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", f, "TOP", 0, -5)
  title:SetText("AH-post")
  local open = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  open:SetSize(176, 24)
  open:SetPoint("TOP", f, "TOP", 0, -32)
  open:SetText("Åbn al AH-post")
  open:SetScript("OnClick", function() Mail:OpenAll() end)
  local send = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  send:SetSize(176, 24)
  send:SetPoint("TOP", open, "BOTTOM", 0, -6)
  send:SetScript("OnClick", function() Mail:FillForAlt() end)
  f.send = send
  f.note = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.note:SetPoint("TOP", send, "BOTTOM", 0, -6)
  f.note:SetWidth(180)
  self.frame = f
end

function Mail:Show()
  if not self.frame then self:Create() end
  local alt = WoWAHTooltipDB.alt
  self.frame.send:SetText(alt and ("Handelsvarer til " .. alt) or "Send til alt")
  self.frame.note:SetText(alt and "Lægger op til 12 handelsvarer i brevet" or "Sæt alt: /ahtt alt Navn")
  self.frame:Show()
end

local mailShow = CreateFrame("Frame")
mailShow:RegisterEvent("MAIL_SHOW")
mailShow:SetScript("OnEvent", function()
  if MailFrame then C_Timer.After(0, function() Mail:Show() end) end
end)

-- After a full AH scan: is the item still for sale at or under the row's max price?
local function stillCheap(r)
  local items = WoWAH_Data and WoWAH_Data.items
  local d = items and type(r[1]) == "number" and items[r[1]]
  if not (WoWAH_Data.liveAt and d and r[5]) then return true end
  return d[CUR_MIN] ~= nil and d[CUR_MIN] <= r[5]
end

function Panel:Rows()
  local tab = TABS[self.tab]
  local rows = self:BaseRows()
  if not (WoWAHTooltipDB.afford and tab.afford) then return rows end
  local gold, out = purse(), {}
  for _, r in ipairs(rows) do
    local price = tab.afford(r)
    if (not price or price <= gold) and (not tab.affordOk or tab.affordOk(r)) then out[#out + 1] = r end
  end
  return out
end

function Panel:BaseRows()
  local tab = TABS[self.tab]
  if tab.rows then return tab.rows() end
  local lists = WoWAH_Data and WoWAH_Data.lists
  local all = (lists and lists[tab.key]) or {}
  local live = (tab.key == "buy" or tab.key == "de") and WoWAH_Data and WoWAH_Data.liveAt
  if not tab.filter and not live then return all end
  local out = {}
  for _, r in ipairs(all) do
    if (not tab.filter or tab.filter(r)) and (not live or stillCheap(r)) then out[#out + 1] = r end
  end
  return out
end

local function num(x) return type(x) == "number" and x or 0 end

Panel.sort = {}   -- per tab key: { col = 0 (name) or 1..4, desc = true/false }

-- Click a header: first click sorts (numbers high to low, names A to Z), the next flips it.
function Panel:SortBy(c)
  local tab = TABS[self.tab]
  if c > 0 and not tab.cols[c] then return end
  local cur = self.sort[tab.key]
  if cur and cur.col == c then
    cur.desc = not cur.desc
  else
    self.sort[tab.key] = { col = c, desc = c > 0 }
  end
  self.offset = 0
  self:Refresh()
end

function Panel:SortedRows()
  local rows = self:Rows()
  local tab = TABS[self.tab]
  local sort = self.sort[tab.key]
  if not sort then return rows end
  local key
  if sort.col == 0 then
    key = function(r) return tostring(r[2] or ""):lower() end
  else
    local col = tab.cols[sort.col]
    if not col then return rows end
    key = col[4] or function(r) return (tostring(col[3](r) or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
  end
  local keyed = {}
  for i, r in ipairs(rows) do
    local ok, v = pcall(key, r)
    if not ok or v == false then v = nil end
    keyed[i] = { r = r, v = v, i = i }
  end
  local desc = sort.desc
  table.sort(keyed, function(a, b)
    local x, y = a.v, b.v
    if x == nil or y == nil then              -- rows without a value always last
      if x == nil and y == nil then return a.i < b.i end
      return y == nil
    end
    if type(x) ~= type(y) then x, y = tostring(x), tostring(y) end
    if x == y then return a.i < b.i end
    if desc then return x > y end
    return x < y
  end)
  local out = {}
  for i, k in ipairs(keyed) do out[i] = k.r end
  return out
end

-- Same size as the AH window; the number of rows follows the height.
function Panel:Layout()
  local f, ah = self.frame, ahFrame()
  local w = ah and ah.GetWidth and num((ah:GetWidth())) or 0
  local h = ah and ah.GetHeight and num((ah:GetHeight())) or 0
  if w < 500 or h < 300 then w, h = DEFAULT_W, DEFAULT_H end
  local resized = self.width ~= w
  self.width, self.height = w, h
  self.rows = math.max(8, math.floor((h - TOP_H - BOTTOM_H) / ROW_H))
  self.nameW = math.max(192, math.floor(w * NAME_SHARE))
  f:SetSize(w, h)
  f.footer:SetWidth(w - 28 - 236)
  for i = #f.lines + 1, self.rows do self:CreateLine(i) end
  if resized and f.placeTabs then f.placeTabs() end
end

function Panel:SelectTab()
  local f = self.frame
  if f.nativeTabs and PanelTemplates_SetTab and pcall(PanelTemplates_SetTab, f, self.tab) then return end
  for i, b in ipairs(f.tabs) do
    if i == self.tab then b:LockHighlight() else b:UnlockHighlight() end
  end
end

-- Tabs under the window, like the AH window's own. Uses the game's tab
-- template when there is one, else plain buttons.
function Panel:CreateTabs()
  local f = self.frame
  f.tabs, f.Tabs = {}, {}
  local template
  for _, name in ipairs({ "PanelTabButtonTemplate", "CharacterFrameTabButtonTemplate" }) do
    local ok, b = pcall(CreateFrame, "Button", "WoWAHPanelFrameTab1", f, name)
    if ok and b then template, f.tabs[1] = name, b; break end
  end
  f.nativeTabs = template ~= nil
  for i, tab in ipairs(TABS) do
    local b = f.tabs[i]
    if not b then
      if template then
        b = CreateFrame("Button", "WoWAHPanelFrameTab" .. i, f, template)
      else
        b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
        b:SetSize(76, 22)
      end
      f.tabs[i] = b
    end
    f.Tabs[i] = b
    b:SetID(i)
    b:SetText(tab.title)
    b:SetScript("OnClick", function()
      Panel.tab = i; Panel.offset = 0; WoWAHTooltipDB.panelTab = i
      Trade.lastError = nil
      if tab.onShow and hasModernAH() then
        local ok, err = pcall(tab.onShow)
        if not ok then Trade.lastError = tostring(err) end
      end
      if PlaySound and SOUNDKIT and SOUNDKIT.IG_CHARACTER_INFO_TAB then pcall(PlaySound, SOUNDKIT.IG_CHARACTER_INFO_TAB) end
      Panel:Refresh()
    end)
  end
  -- The modern template has keyed textures and sits side by side; the classic one overlaps.
  -- (Forever has the modern one; Auctionator uses 3 px there and -14 on classic clients.)
  local gap = (template and not f.tabs[1].LeftActive) and -14 or 3
  local function place(padding)
    local total = 0
    for i, b in ipairs(f.tabs) do
      if template and PanelTemplates_TabResize then pcall(PanelTemplates_TabResize, b, padding) end
      b:ClearAllPoints()
      if i == 1 then
        b:SetPoint("TOPLEFT", f, "BOTTOMLEFT", template and 11 or 8, template and 2 or -2)
      else
        b:SetPoint("LEFT", f.tabs[i - 1], "RIGHT", template and gap or 2, 0)
      end
      total = total + num((b:GetWidth())) + (i > 1 and (template and gap or 2) or 0)
    end
    return total
  end
  -- Ten tabs must fit under the window: tighten the padding until they do.
  f.placeTabs = function()
    for _, padding in ipairs({ 0, -6, -12, -18, -24 }) do
      if place(padding) <= (Panel.width or DEFAULT_W) - 20 then break end
    end
  end
  f.placeTabs()
  if template and PanelTemplates_SetNumTabs then pcall(PanelTemplates_SetNumTabs, f, #TABS) end
end

function Panel:CreateLine(i)
  local f = self.frame
  local line = CreateFrame("Button", nil, f)
  line:SetSize((self.width or DEFAULT_W) - 24, ROW_H)
  line:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -TOP_H - (i - 1) * ROW_H)
  line:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
  line.name = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
  line.name:SetPoint("LEFT", line, "LEFT", 4, 0)
  line.name:SetWidth(192)
  line.name:SetJustifyH("LEFT")
  line.name:SetWordWrap(false)
  line.cells = {}
  for c = 1, 4 do
    local cell = line:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    cell:SetJustifyH("RIGHT")
    line.cells[c] = cell
  end
  line:RegisterForClicks("LeftButtonUp", "RightButtonUp")
  line:SetScript("OnClick", function(self, button)
    local tab = TABS[Panel.tab]
    if not self.row then return end
    if button == "RightButton" then
      if tab.onRightClick then tab.onRightClick(self.row) else Watch:AskRow(self.row) end
      return
    end
    if tab.onClick then tab.onClick(self.row) else searchAH(self.row[2]) end
  end)
  line:SetScript("OnEnter", function(self)
    local tab = TABS[Panel.tab]
    if tab.onEnter and self.row then tab.onEnter(self, self.row); return end
    local id = self.row and tonumber(tostring(self.row[1]):match("^(%d+)"))
    if id then
      GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
      GameTooltip:SetHyperlink("item:" .. id)
      GameTooltip:Show()
    end
  end)
  line:SetScript("OnLeave", function() GameTooltip:Hide() end)
  line:Hide()
  f.lines[i] = line
  return line
end

function Panel:Refresh()
  local f, tab = self.frame, TABS[self.tab]
  local liveMin = WoWAH_Data and WoWAH_Data.liveAt and math.floor((time() - WoWAH_Data.liveAt) / 60)
  if f.scan then f.scan:SetText(Trade.snipe.busy and "Scanner …" or "Scan AH") end
  f.title:SetText("AH-analyse  |cff999999data " .. ageText()
    .. (liveMin and string.format(", AH-scan for %d min siden", liveMin) or "") .. "|r")
  self:SelectTab()
  if f.afford then
    if tab.afford then
      f.afford:SetChecked(WoWAHTooltipDB.afford and true or false)
      f.afford:Show()
    else
      f.afford:Hide()
    end
  end
  for i, b in ipairs(f.actions) do
    local spec = tab.buttons and tab.buttons[i]
    if spec and (tab.always or hasModernAH()) then b:SetText(spec[1]); b.click = spec[2]; b:Show() else b:Hide() end
  end
  -- Column widths: the name takes a fixed share, the rest is split in the columns' proportions.
  local ROWS, nameW = self.rows, self.nameW
  local total = 0
  for _, col in ipairs(tab.cols) do total = total + col[2] end
  local scale = math.max(1, (self.width - 24 - nameW - 8) / math.max(1, total))
  local sort = self.sort[tab.key]
  local function arrow(c)
    if not (sort and sort.col == c) then return "" end
    return sort.desc and " |TInterface\\Buttons\\Arrow-Down-Up:12:12:0:-3|t" or " |TInterface\\Buttons\\Arrow-Up-Up:12:12:0:3|t"
  end
  f.nameHead.text:SetText("Vare" .. arrow(0))
  f.nameHead:SetWidth(nameW)
  local x = nameW + 8
  for i = 1, 4 do
    local col, h = tab.cols[i], f.headers[i]
    if col then
      local w = math.floor(col[2] * scale)
      h.text:SetText(col[1] .. arrow(i)); h:SetWidth(w); h:ClearAllPoints()
      h:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + x, -28); h:Show()
      x = x + w
    else
      h:Hide()
    end
  end
  local okRows, rows = pcall(self.SortedRows, self)
  if not okRows then
    Trade.lastError = tostring(rows)
    rows = {}
  end
  local maxOffset = math.max(0, #rows - ROWS)
  self.offset = math.min(self.offset or 0, maxOffset)
  for i, line in ipairs(f.lines) do
    local r = i <= ROWS and rows[self.offset + i] or nil
    line.row = r
    if r then
      line:SetWidth(self.width - 24)
      line.name:SetWidth(nameW - 4)
      line.name:SetText(qname(r))
      local cx = nameW + 8
      for c = 1, 4 do
        local col, cell = tab.cols[c], line.cells[c]
        if col then
          local w = math.floor(col[2] * scale)
          cell:SetText(col[3](r)); cell:SetWidth(w); cell:ClearAllPoints()
          cell:SetPoint("LEFT", line, "LEFT", cx, 0); cell:Show()
          cx = cx + w
        else
          cell:Hide()
        end
      end
      line:Show()
    else
      line:Hide()
    end
  end
  local age = ageText()
  local extra = ""
  if tab.key == "de" then
    extra = WoWAHTooltipDB.enchanting and string.format("  Ench. %d (/ahtt enchant)", WoWAHTooltipDB.enchanting)
      or "  Alle levels (/ahtt enchant 81 filtrerer)"
  end
  if tab.key == "snipe" then
    local last = Trade.snipe.at and math.floor((time() - Trade.snipe.at) / 60)
    extra = Trade.snipe.busy and "\nScanner hele AH …" or
      string.format("\nGrænse %d%% (/ahtt snipe 50). %s", WoWAHTooltipDB.snipePct or 60,
        last and ("Sidste scan for " .. last .. " min siden.") or "Tryk Scan hele AH (højst hvert 15. min).")
  elseif tab.key == "craft" then
    extra = WoWAHTooltipDB.allCrafts and "\nViser alle fag (/ahtt fag mine)." or "\nViser dine fag og niveauer (/ahtt fag alle)."
  end
  if tab.key == "ledger" then
    local function net(days) local s, b = Trade:Totals(days); return (s - b >= 0 and "" or "-") .. short(math.abs(s - b)) end
    extra = string.format("\nNetto (salg minus køb): i dag %s, 7 dage %s, 30 dage %s", net(1), net(7), net(30))
  end
  if tab.key == "watch" then
    extra = WoWAHTooltipDB.ntfy and ("\nAlarmer til ntfy-emnet " .. WoWAHTooltipDB.ntfy .. " efter /reload eller logout, mens PC'en er tændt.")
      or "\nIngen telefon endnu: /ahtt ntfy <emne> (se guiden)."
  end
  if tab.afford and WoWAHTooltipDB.afford then
    extra = extra .. "\n|cffffd919Viser kun det du har råd til (" .. money(purse()) .. ")"
      .. (tab.affordOk and ", og hvor du kan købe alt under normalprisen op" or "") .. ".|r"
  end
  if Trade.lastError then
    extra = extra .. "\n|cffff5555Fejl: " .. Trade.lastError:sub(1, 160) .. "|r"
  end
  if (tab.key == "post" or tab.key == "cancel") and not hasModernAH() then
    f.footer:SetText("Post og Cancel virker kun med det nye auktionshus (C_AuctionHouse), som spillet ikke har her.")
  elseif #rows == 0 then
    f.footer:SetText(tab.hint .. "\nIngen lige nu. Data " .. age .. "." .. extra)
  else
    f.footer:SetText(string.format("%s\n%d-%d af %d. Klik = søg på AH, %s, klik på en overskrift = sortér. Data %s.%s", tab.hint,
      self.offset + 1, math.min(self.offset + ROWS, #rows), #rows,
      tab.key == "watch" and "højreklik = fjern" or "højreklik = watchlist", age, extra))
  end
end

function Panel:Create()
  local f = CreateFrame("Frame", "WoWAHPanelFrame", UIParent, "BasicFrameTemplateWithInset")
  f:SetSize(DEFAULT_W, DEFAULT_H)
  f:SetFrameStrata("HIGH")
  if f.SetClampedToScreen then f:SetClampedToScreen(true) end
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", function(self)
    self:StopMovingOrSizing()
    -- Remember where it was dragged to (/ahtt panel nulstil puts it back beside the AH window).
    local point, _, relPoint, x, y = self:GetPoint(1)
    if point and x and y then WoWAHTooltipDB.panelPos = { point, relPoint or point, x, y } end
  end)
  if f.CloseButton then
    f.CloseButton:HookScript("OnClick", function() WoWAHTooltipDB.panelHidden = true end)
  end
  local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -5)
  title:SetText("AH-analyse")
  f.title = title

  -- The game only reads Data.lua at login or /reload, so this reloads the UI.
  local reload = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  reload:SetSize(120, 18)
  reload:SetPoint("TOPRIGHT", f, "TOPRIGHT", -28, -2)
  reload:SetText("Hent nye priser")
  reload:SetScript("OnClick", function() if ReloadUI then ReloadUI() end end)
  reload:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Hent nye priser")
    GameTooltip:AddLine("Indlæser de nyeste data fra sync-scriptet (samme som /reload).", 1, 1, 1, true)
    GameTooltip:AddLine("Sniper-fanens Scan hele AH opdaterer også \"billigst nu\" uden reload.", 1, 1, 1, true)
    GameTooltip:Show()
  end)
  reload:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.reload = reload

  -- Full AH scan (the same as the Sniper tab): live "cheapest now" everywhere.
  local scan = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
  scan:SetSize(90, 18)
  scan:SetPoint("RIGHT", reload, "LEFT", -4, 0)
  scan:SetText("Scan AH")
  scan:SetScript("OnClick", function() Trade:SnipeScan() end)
  scan:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
    GameTooltip:AddLine("Scan AH")
    GameTooltip:AddLine("Scanner hele auktionshuset nu (spillet tillader det hvert 15. minut). "
      .. "Opdaterer billigst nu og antal i tooltips og faner, fjerner udsolgte køb og fylder Sniper-fanen.", 1, 1, 1, true)
    local left = SNIPE_COOLDOWN - (time() - (WoWAHTooltipDB.snipeAt or 0))
    if left > 0 then GameTooltip:AddLine(string.format("Klar om %d min.", math.ceil(left / 60)), 1, 0.6, 0.2) end
    GameTooltip:Show()
  end)
  scan:SetScript("OnLeave", function() GameTooltip:Hide() end)
  f.scan = scan

  -- Column headers: click to sort.
  local function header(c, justify)
    local h = CreateFrame("Button", nil, f)
    h:SetHeight(16)
    h.text = h:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    h.text:SetAllPoints(h)
    h.text:SetJustifyH(justify)
    h:SetScript("OnClick", function() Panel:SortBy(c) end)
    h:SetScript("OnEnter", function(self) self.text:SetTextColor(1, 1, 1) end)
    h:SetScript("OnLeave", function(self) self.text:SetTextColor(1, 0.82, 0) end)
    return h
  end
  f.nameHead = header(0, "LEFT")
  f.nameHead:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -28)
  f.nameHead:SetWidth(192)
  f.headers = {}
  for i = 1, 4 do f.headers[i] = header(i, "RIGHT") end

  f.lines = {}

  f.actions = {}
  for i = 1, 2 do
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(110, 24)
    b:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -12 - (2 - i) * 114, 8)
    b:SetScript("OnClick", function(self) if self.click then self.click() end end)
    b:Hide()
    f.actions[i] = b
  end
  -- "Only what I can afford" on the buying tabs.
  local okCheck, check = pcall(CreateFrame, "CheckButton", "WoWAHPanelAfford", f, "UICheckButtonTemplate")
  if okCheck and check then
    check:SetSize(24, 24)
    check:SetPoint("BOTTOMRIGHT", f, "BOTTOMRIGHT", -214, 30)
    check.label = check:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    check.label:SetPoint("LEFT", check, "RIGHT", 2, 1)
    check.label:SetText("Kun det jeg har råd til")
    check:SetScript("OnClick", function(self)
      WoWAHTooltipDB.afford = self:GetChecked() and true or nil
      Panel.offset = 0
      Panel:Refresh()
    end)
    check:SetScript("OnEnter", function(self)
      GameTooltip:SetOwner(self, "ANCHOR_TOP")
      GameTooltip:AddLine("Kun det jeg har råd til")
      GameTooltip:AddLine("Skjuler varer, der koster mere end guldet på denne karakter. "
        .. "Antal og profit regnes for det, du kan købe.", 1, 1, 1, true)
      GameTooltip:AddLine("Køb nu: viser kun køb til videresalg, hvor du har råd til alt, "
        .. "der ligger under normalprisen lige nu. Ellers kan du ikke sælge til normalprisen.", 1, 1, 1, true)
      GameTooltip:Show()
    end)
    check:SetScript("OnLeave", function() GameTooltip:Hide() end)
    check:Hide()
    f.afford = check
  end
  f.footer = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.footer:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 10)
  f.footer:SetWidth(DEFAULT_W - 28 - 236)
  f.footer:SetJustifyH("LEFT")
  if f.footer.SetJustifyV then f.footer:SetJustifyV("BOTTOM") end

  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", function(_, delta)
    Panel.offset = math.max(0, (Panel.offset or 0) - delta * 3)
    Panel:Refresh()
  end)
  self.frame = f
  self:Layout()
  self:CreateTabs()
end

function Panel:Show()
  if not self.frame then self:Create() end
  self.tab = WoWAHTooltipDB.panelTab or self.tab or 1
  if not TABS[self.tab] then self.tab = 1 end
  local ah = ahFrame()
  self:Layout()
  self.frame:ClearAllPoints()
  local pos = WoWAHTooltipDB.panelPos
  if pos and pos[1] and pos[3] and pos[4] then
    self.frame:SetPoint(pos[1], UIParent, pos[2] or pos[1], pos[3], pos[4])
  elseif ah then
    self.frame:SetPoint("TOPLEFT", ah, "TOPRIGHT", 4, 0)
  else
    self.frame:SetPoint("CENTER")
  end
  self.frame:Show()
  local tab = TABS[self.tab]
  Trade.lastError = nil
  if tab.onShow and hasModernAH() then
    local ok, err = pcall(tab.onShow)
    if not ok then Trade.lastError = tostring(err) end
  end
  self:Refresh()
end

function Panel:Hide()
  if self.frame then self.frame:Hide() end
end

function Panel:Toggle()
  if self.frame and self.frame:IsShown() then
    WoWAHTooltipDB.panelHidden = true
    self:Hide()
  else
    WoWAHTooltipDB.panelHidden = nil
    self:Show()
  end
end

-- A small button just above the AH window that opens or closes the panel,
-- so it can be found again after closing it with X.
function Panel:AttachOpener()
  local ah = ahFrame()
  if not ah then return end
  if not self.opener then
    local b = CreateFrame("Button", nil, UIParent, "UIPanelButtonTemplate")
    b:SetSize(100, 20)
    b:SetText("AH-analyse")
    b:SetScript("OnClick", function() Panel:Toggle() end)
    b:SetScript("OnEnter", function(btn)
      GameTooltip:SetOwner(btn, "ANCHOR_TOP")
      GameTooltip:AddLine("Vis eller skjul AH-analyse-panelet (/ahtt panel)")
      GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function() GameTooltip:Hide() end)
    self.opener = b
  end
  self.opener:SetParent(ah)
  self.opener:ClearAllPoints()
  self.opener:SetPoint("BOTTOMRIGHT", ah, "TOPRIGHT", 0, 2)
  self.opener:Show()
end

-- Gold changed (bought or sold something): the "råd til" filter follows.
local moneyEvents = CreateFrame("Frame")
moneyEvents:RegisterEvent("PLAYER_MONEY")
moneyEvents:SetScript("OnEvent", function()
  if WoWAHTooltipDB.afford and Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
end)

local ahEvents = CreateFrame("Frame")
ahEvents:RegisterEvent("AUCTION_HOUSE_SHOW")
ahEvents:RegisterEvent("AUCTION_HOUSE_CLOSED")
ahEvents:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then
    -- The AH frame is shown right after the event; anchor once it is.
    local function onShow()
      Panel:AttachOpener()
      if not WoWAHTooltipDB.panelHidden then Panel:Show() end
    end
    if C_Timer and C_Timer.After then C_Timer.After(0, onShow) else onShow() end
  else
    Panel:Hide()
  end
end)

SLASH_WOWAHTOOLTIP1 = "/ahtt"
SlashCmdList.WOWAHTOOLTIP = function(msg)
  local raw = (msg or ""):match("^%s*(.-)%s*$")
  msg = raw:lower()
  if msg == "off" then
    WoWAHTooltipDB.off = true
  elseif msg == "on" then
    WoWAHTooltipDB.off = nil
  elseif msg:match("^enchant") then
    local n = tonumber(msg:match("(%d+)"))
    WoWAHTooltipDB.enchanting = n
    print(n and string.format("|cff66ccffAH Tooltip:|r enchanting sat til %d. Items der kræver mere, får ikke DISENCHANT.", n)
      or "|cff66ccffAH Tooltip:|r enchanting-filter slået fra (alle items kan få DISENCHANT).")
    if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
  elseif msg:match("^alt") then
    local alt = msg:match("^alt%s+(%S+)")
    WoWAHTooltipDB.alt = alt and (alt:sub(1, 1):upper() .. alt:sub(2)) or nil
    print("|cff66ccffAH Tooltip:|r Alt: " .. (WoWAHTooltipDB.alt or "ingen"))
    return
  elseif msg:match("^snipe") then
    WoWAHTooltipDB.snipePct = tonumber(msg:match("(%d+)")) or 60
    print(string.format("|cff66ccffAH Tooltip:|r Sniper-grænse: %d%% af normalpris.", WoWAHTooltipDB.snipePct))
    return
  elseif msg == "fag alle" then
    WoWAHTooltipDB.allCrafts = true
    if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    return
  elseif msg == "fag mine" or msg == "fag" then
    WoWAHTooltipDB.allCrafts = nil
    if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    return
  elseif msg:match("^watch") then
    local rest = raw:match("^%a+%s+(.+)")
    if rest then Watch:Add(rest) else Watch:Ask("") end
    if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    return
  elseif msg:match("^ntfy") then
    local topic = raw:match("^%a+%s+(%S+)")
    if topic and not topic:match("^[%w_%-]+$") then
      print("|cff66ccffAH Tooltip:|r Emnet må kun have bogstaver, tal, - og _.")
      return
    end
    WoWAHTooltipDB.ntfy = topic
    Watch:Save()
    print(topic and ("|cff66ccffAH Tooltip:|r Telefon-alarmer går til ntfy-emnet " .. topic
      .. ". Skriv /reload, så sender sync-scriptet en testbesked inden for et minut.")
      or "|cff66ccffAH Tooltip:|r Telefon-alarmer slået fra.")
    return
  elseif msg == "råd" or msg == "raad" then
    WoWAHTooltipDB.afford = (not WoWAHTooltipDB.afford) and true or nil
    print("|cff66ccffAH Tooltip:|r Kun det du har råd til: " .. (WoWAHTooltipDB.afford and "til" or "fra"))
    if Panel.frame and Panel.frame:IsShown() then Panel:Refresh() end
    return
  elseif msg == "panel nulstil" or msg == "panel reset" then
    WoWAHTooltipDB.panelPos, WoWAHTooltipDB.panelHidden = nil, nil
    if Panel.frame then Panel:Hide() end
    Panel:Show()
    return
  elseif msg == "panel" then
    Panel:Toggle()
    return
  elseif msg == "kort" then
    WoWAHTooltipDB.short = true
  elseif msg == "lang" then
    WoWAHTooltipDB.short = nil
  end
  status()
end

local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function()
  local h = dataAgeHours()
  if not h then
    status()
  elseif h >= STALE_HOURS then
    print(string.format("|cff66ccffAH Tooltip:|r |cffff5555AH-data er %.0f timer gammel.|r Kører sync-scriptet? Skriv /reload når der er nye data.", h))
  end
end)
