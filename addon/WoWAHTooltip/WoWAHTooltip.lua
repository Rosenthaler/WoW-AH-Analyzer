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
local ROWS, ROW_H, WIDTH = 16, 20, 560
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

-- Columns after the name: { header, width, function(row) -> text }
local TABS = {
  { key = "buy", title = "Køb nu", hint = "Billigere end normalt: køb og sælg igen.",
    cols = { { "Antal", 50, function(r) return r[4] end },
             { "Betal højst", 100, function(r) return short(r[5]) end },
             { "Profit i alt", 110, function(r) return "|cff33ff33" .. short(r[6]) .. "|r" end },
             { "Sælg til", 60, function(r) return SELL_TO[r[8]] or "AH" end } } },
  { key = "sell", title = "Sælg nu", hint = "Dyrere end normalt lige nu: sælg hvis du har dem.",
    cols = { { "Billigst nu", 100, function(r) return short(r[4]) end },
             { "Normalpris", 100, function(r) return short(r[5]) end },
             { "Over normal", 80, function(r) return "|cffffd919+" .. (r[6] or 0) .. "%|r" end } } },
  { key = "flip", title = "Flip", hint = "Køb under, sælg over: stor afstand og godt salg.",
    cols = { { "Køb under", 100, function(r) return short(r[4]) end },
             { "Sælg over", 100, function(r) return short(r[5]) end },
             { "Margin", 90, function(r) return "|cff33ff33" .. short(r[6]) .. "|r" end },
             { "Salg/dag", 50, function(r) return r[7] and string.format("%.0f", r[7]) or "–" end } } },
  { key = "de", title = "Disenchant", hint = "Køb, disenchant og sælg materialerne på AH.",
    filter = deSkillOk,
    cols = { { "Antal", 50, function(r) return r[4] end },
             { "Betal højst", 100, function(r) return short(r[5]) end },
             { "Profit i alt", 110, function(r) return "|cff33ff33" .. short(r[6]) .. "|r" end },
             { "Ench.", 50, function(r) return r[9] or "–" end } } },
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

function Panel:Rows()
  local tab = TABS[self.tab]
  local lists = WoWAH_Data and WoWAH_Data.lists
  local all = (lists and lists[tab.key]) or {}
  if not tab.filter then return all end
  local out = {}
  for _, r in ipairs(all) do
    if tab.filter(r) then out[#out + 1] = r end
  end
  return out
end

function Panel:Refresh()
  local f, tab = self.frame, TABS[self.tab]
  for i, b in ipairs(f.tabs) do
    if i == self.tab then b:LockHighlight() else b:UnlockHighlight() end
  end
  -- Headers
  local x = 200
  for i = 1, 4 do
    local col, h = tab.cols[i], f.headers[i]
    if col then
      h:SetText(col[1]); h:SetWidth(col[2]); h:ClearAllPoints(); h:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + x, -58); h:Show()
      x = x + col[2]
    else
      h:Hide()
    end
  end
  local rows = self:Rows()
  local maxOffset = math.max(0, #rows - ROWS)
  self.offset = math.min(self.offset or 0, maxOffset)
  for i, line in ipairs(f.lines) do
    local r = rows[self.offset + i]
    line.row = r
    if r then
      line.name:SetText(qname(r))
      local cx = 200
      for c = 1, 4 do
        local col, cell = tab.cols[c], line.cells[c]
        if col then
          cell:SetText(col[3](r)); cell:SetWidth(col[2]); cell:ClearAllPoints()
          cell:SetPoint("LEFT", line, "LEFT", cx, 0); cell:Show()
          cx = cx + col[2]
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
  if #rows == 0 then
    f.footer:SetText(tab.hint .. "\nIngen lige nu. Data " .. age .. "." .. extra)
  else
    f.footer:SetText(string.format("%s\n%d-%d af %d. Klik = søg på AH, scroll for flere. Data %s.%s", tab.hint,
      self.offset + 1, math.min(self.offset + ROWS, #rows), #rows, age, extra))
  end
end

function Panel:Create()
  local f = CreateFrame("Frame", "WoWAHPanelFrame", UIParent, "BasicFrameTemplateWithInset")
  f:SetSize(WIDTH, 100 + ROWS * ROW_H)
  f:SetFrameStrata("HIGH")
  f:EnableMouse(true)
  f:SetMovable(true)
  f:RegisterForDrag("LeftButton")
  f:SetScript("OnDragStart", f.StartMoving)
  f:SetScript("OnDragStop", f.StopMovingOrSizing)
  if f.CloseButton then
    f.CloseButton:HookScript("OnClick", function() WoWAHTooltipDB.panelHidden = true end)
  end
  local title = f:CreateFontString(nil, "OVERLAY", "GameFontHighlight")
  title:SetPoint("TOP", f, "TOP", 0, -5)
  title:SetText("AH-analyse")

  f.tabs = {}
  for i, tab in ipairs(TABS) do
    local b = CreateFrame("Button", nil, f, "UIPanelButtonTemplate")
    b:SetSize(100, 22)
    b:SetPoint("TOPLEFT", f, "TOPLEFT", 12 + (i - 1) * 104, -28)
    b:SetText(tab.title)
    b:SetScript("OnClick", function() Panel.tab = i; Panel.offset = 0; WoWAHTooltipDB.panelTab = i; Panel:Refresh() end)
    f.tabs[i] = b
  end

  local nameHead = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
  nameHead:SetPoint("TOPLEFT", f, "TOPLEFT", 16, -58)
  nameHead:SetText("Vare")
  f.headers = {}
  for i = 1, 4 do
    local h = f:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    h:SetJustifyH("RIGHT")
    f.headers[i] = h
  end

  f.lines = {}
  for i = 1, ROWS do
    local line = CreateFrame("Button", nil, f)
    line:SetSize(WIDTH - 24, ROW_H)
    line:SetPoint("TOPLEFT", f, "TOPLEFT", 12, -72 - (i - 1) * ROW_H)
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
    line:SetScript("OnClick", function(self) if self.row then searchAH(self.row[2]) end end)
    line:SetScript("OnEnter", function(self)
      local id = self.row and tonumber(tostring(self.row[1]):match("^(%d+)"))
      if id then
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetHyperlink("item:" .. id)
        GameTooltip:Show()
      end
    end)
    line:SetScript("OnLeave", function() GameTooltip:Hide() end)
    f.lines[i] = line
  end

  f.footer = f:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
  f.footer:SetPoint("BOTTOMLEFT", f, "BOTTOMLEFT", 14, 10)
  f.footer:SetWidth(WIDTH - 28)
  f.footer:SetJustifyH("LEFT")

  f:EnableMouseWheel(true)
  f:SetScript("OnMouseWheel", function(_, delta)
    Panel.offset = math.max(0, (Panel.offset or 0) - delta * 3)
    Panel:Refresh()
  end)
  self.frame = f
end

function Panel:Show()
  if not self.frame then self:Create() end
  self.tab = WoWAHTooltipDB.panelTab or self.tab or 1
  if not TABS[self.tab] then self.tab = 1 end
  local ah = ahFrame()
  self.frame:ClearAllPoints()
  if ah then
    self.frame:SetPoint("TOPLEFT", ah, "TOPRIGHT", 4, 0)
  else
    self.frame:SetPoint("CENTER")
  end
  self.frame:Show()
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

local ahEvents = CreateFrame("Frame")
ahEvents:RegisterEvent("AUCTION_HOUSE_SHOW")
ahEvents:RegisterEvent("AUCTION_HOUSE_CLOSED")
ahEvents:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then
    if not WoWAHTooltipDB.panelHidden then
      -- The AH frame is shown right after the event; anchor once it is.
      if C_Timer and C_Timer.After then C_Timer.After(0, function() Panel:Show() end) else Panel:Show() end
    end
  else
    Panel:Hide()
  end
end)

SLASH_WOWAHTOOLTIP1 = "/ahtt"
SlashCmdList.WOWAHTOOLTIP = function(msg)
  msg = (msg or ""):lower():match("^%s*(.-)%s*$")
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
