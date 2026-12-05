-- WoW AH Tooltip: shows prices and buy/sell advice from WoW-AH-Analyzer in item tooltips.
-- The data lives in Data.lua (WoWAH_Data), which the sync script on the PC refreshes.
-- The game only reads it on login or /reload.

local ADDON = ...
WoWAHTooltipDB = WoWAHTooltipDB or {}

-- Field positions in WoWAH_Data.items[itemId] (see wowah/addon_export.py).
local MARKET, BUY_BELOW, SELL_ABOVE, SOLD_DAY, CUR_MIN, CUR_QTY, VENDOR_BUY, FLAG, REC, A, B, C =
  1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12
local FLAG_JUNK, FLAG_VENDOR = 1, 2
local REC_BUY, REC_BUY_VENDOR, REC_SELL = 1, 2, 3
local STALE_HOURS = 3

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
  if not h then return "", 1, 1, 1 end
  if h < 1 then
    return string.format("%d min. gammel", math.max(0, math.floor(h * 60))), 0.6, 0.6, 0.6
  end
  local text = string.format("%.0f t. gammel", h)
  if h >= STALE_HOURS then return text, 1, 0.3, 0.3 end
  return text, 0.6, 0.6, 0.6
end

local function decimal(x)
  if x >= 10 then return string.format("%.0f", x) end
  return (string.format("%.1f", x):gsub("%.", ","))
end

local function addLines(tooltip, itemID, count)
  if WoWAHTooltipDB.off or not itemID then return end
  local items = WoWAH_Data and WoWAH_Data.items
  local d = items and items[itemID]
  if not d then return end
  if tooltip.wowahShown == itemID then return end  -- some hooks fire twice
  tooltip.wowahShown = itemID

  local age, ar, ag, ab = ageText()
  tooltip:AddLine(" ")
  tooltip:AddDoubleLine("AH-analyse", age, 0.4, 0.8, 1, ar, ag, ab)
  if d[MARKET] then
    tooltip:AddDoubleLine("Normalpris", money(d[MARKET]), 1, 1, 1, 1, 1, 1)
  end
  if d[CUR_MIN] then
    tooltip:AddDoubleLine("Billigst nu", money(d[CUR_MIN]) .. string.format(" (%d stk)", d[CUR_QTY] or 0),
      1, 1, 1, 1, 1, 1)
  end
  if d[BUY_BELOW] and d[SELL_ABOVE] then
    tooltip:AddDoubleLine("Køb under / sælg over", money(d[BUY_BELOW]) .. " / " .. money(d[SELL_ABOVE]),
      1, 1, 1, 1, 1, 1)
  end
  if d[SOLD_DAY] then
    tooltip:AddDoubleLine("Salg pr. dag", decimal(d[SOLD_DAY]), 1, 1, 1, 1, 1, 1)
  end
  if count and count > 1 and d[MARKET] then
    tooltip:AddDoubleLine(string.format("Din stak (%d)", count), money(d[MARKET] * count), 1, 1, 1, 1, 1, 1)
  end

  local flag, rec = d[FLAG], d[REC]
  if flag == FLAG_JUNK then
    tooltip:AddLine("Gråt skrald: ingen anbefaling", 0.6, 0.6, 0.6)
  elseif flag == FLAG_VENDOR then
    tooltip:AddLine("En vendor sælger den for " .. money(d[VENDOR_BUY]) .. ": køb den ikke på AH", 1, 0.6, 0.2, true)
  elseif rec == REC_BUY or rec == REC_BUY_VENDOR then
    local text = string.format("KØB op til %d stk à højst %s", d[A] or 0, money(d[B]))
    if rec == REC_BUY_VENDOR then text = text .. " og sælg til vendor" end
    tooltip:AddLine(text, 0.2, 1, 0.2, true)
    if d[C] then
      tooltip:AddLine("Forventet profit ca. " .. money(d[C]), 0.2, 1, 0.2)
    end
  elseif rec == REC_SELL then
    tooltip:AddLine(string.format("SÆLG NU: %d%% over normalprisen", d[A] or 0), 1, 0.85, 0.1)
  end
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
  print(string.format("|cff66ccffAH Tooltip:|r %d varer, AH-data er %s. %s", countItems(), (ageText()),
    WoWAHTooltipDB.off and "Slået FRA (/ahtt on)." or "Slået til."))
end

SLASH_WOWAHTOOLTIP1 = "/ahtt"
SlashCmdList.WOWAHTOOLTIP = function(msg)
  msg = (msg or ""):lower():match("^%s*(.-)%s*$")
  if msg == "off" then
    WoWAHTooltipDB.off = true
  elseif msg == "on" then
    WoWAHTooltipDB.off = nil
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
