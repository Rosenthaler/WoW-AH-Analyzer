"""Runs the addon's Professions.lua in a mocked WoW API (needs `pip install lupa`).

Checks that the file loads, the window builds and refreshes, and that the
leveling route and profit list pick what they should.
"""
import os
import unittest

try:
    import lupa
except ImportError:  # pragma: no cover
    lupa = None

ADDON = os.path.join(os.path.dirname(__file__), "..", "addon", "WoWAHTooltip")

MOCK = r"""
local function stub()
  local o = {}
  return setmetatable(o, { __index = function(t, k)
    if k == "GetChecked" then return function() return rawget(t, '_checked') end end
    if k == "SetChecked" then return function(_, v) t._checked = v end end
    if k == "GetStringHeight" or k == "GetWidth" then return function() return 100 end end
    if k == "GetCenter" then return function() return 0, 0 end end
    if k == "GetEffectiveScale" then return function() return 1 end end
    if k == "IsShown" then return function() return rawget(t, '_shown') end end
    if k == "Show" then return function() t._shown = true end end
    if k == "Hide" then return function() t._shown = false end end
    if k == "SetText" then return function(_, v) t._text = v end end
    if k == "SetScript" then return function(_, ev, fn) local sc = rawget(t, '_scripts') or {}; rawset(t, '_scripts', sc); sc[ev] = fn end end
    if k == "CreateFontString" or k == "CreateTexture" then return function() return stub() end end
    if k == "RegisterEvent" then return function(_, e) if UNKNOWN_EVENTS[e] then error("Attempt to register unknown event " .. e) end end end
    return function() end
  end })
end
FRAMES = {}
-- Like WoW Forever's modern client: no Classic-only events, no global GetItemInfo.
UNKNOWN_EVENTS = { TRADE_SKILL_UPDATE = true, CRAFT_SHOW = true, CRAFT_UPDATE = true }
function CreateFrame(kind, name) local f = stub(); FRAMES[#FRAMES + 1] = f; if name then _G[name] = f end; return f end
Minimap = stub(); UIParent = stub(); GameTooltip = stub()
UISpecialFrames = {}
tinsert = table.insert
math.atan2 = math.atan2 or math.atan
function UnitName() return "Tester" end
function GetRealmName() return "Realm" end
function GetItemInfo() error("attempt to call a nil value") end  -- throws on Forever
C_Item = { GetItemInfo = function(id) if id == 777 then return "Game Item" end end }
function time() return os.time() end
function GetCursorPosition() return 0, 0 end
SKILLS = { { "Alchemy", false, nil, 1, nil, nil, 300 } }
function GetNumSkillLines() return #SKILLS end
function GetSkillLineInfo(i) local s = SKILLS[i]; return s[1], s[2], s[3], s[4], s[5], s[6], s[7] end
SlashCmdList = {}
PRINTED = {}
print = function(...) PRINTED[#PRINTED + 1] = table.concat({ ... }, " ") end
"""

# Three alchemy recipes. 1001 is cheap until 60, 1002 is trainer and costs
# more, 1003 is a vendor recipe that is the cheapest.
DATA = r"""
WoWAH_Data = { ts = os.time(), cut = 0.05, items = {
  [10] = { 100 },           -- herb, AH 1s
  [11] = { 5000 },          -- rare herb
  [12] = { 1000, nil, nil, 30, 900, nil, nil, nil, nil, nil, nil, nil, 10 },  -- potion A sells 10s, 30/day
  [13] = { 20000, nil, nil, 5, 15000 },
  [500] = { 9000, nil, nil, nil, 8000 },  -- recipe item on the AH
} }
WoWAH_Recipes = {
  profs = { [171] = "Alchemy" },
  spells = {
    [1001] = { 171, "Potion A", 1, 40, 55, 70, 12, 1, "T", 10, 0, 1, { 10, 2, 20, 1 } },
    [1002] = { 171, "Potion B", 1, 60, 90, 120, 13, 1, "T", 100, 0, 1, { 11, 1, 20, 1 } },
    [1003] = { 171, "Potion C", 50, 80, 100, 120, 0, 1, "V", 0, 500, 1, { 10, 1, 20, 1 } },
  },
  items = { [10] = { "Herb", 1 }, [11] = { "Rare Herb", 2 }, [12] = { "Potion A", 1 }, [13] = { "Potion B", 1 },
            [20] = { "Vial", 1, 4, 1 }, [500] = { "Recipe: Potion C", 2 } },
  zones = { [1] = "Stormwind" },
  learn = { [500] = { v = { { "Vendor Bob", 1, 1, 5000, 1 } }, d = { { "Ogre", 1, 40, 0.5 } }, dn = 3 } },
}
"""


@unittest.skipIf(lupa is None, "lupa not installed")
class ProfessionsTest(unittest.TestCase):
    def setUp(self):
        self.lua = lupa.LuaRuntime(unpack_returned_tuples=True)
        self.lua.execute(MOCK)
        self.lua.execute(DATA)
        with open(os.path.join(ADDON, "Professions.lua"), encoding="utf-8") as f:
            code = f.read()
        self.lua.execute(code)
        # PLAYER_LOGIN on the event frame (the last frame the file created).
        self.lua.execute('for _, f in ipairs(FRAMES) do if rawget(f, [[_scripts]]) and f._scripts.OnEvent then f._scripts.OnEvent(f, "PLAYER_LOGIN") end end')

    def test_route_uses_cheapest_and_skips_unbuyable(self):
        steps = self.lua.eval("(function() local s, total, target = WoWAHProf:Route(171, 1, false); "
                              "local o = {}; for _, st in ipairs(s) do o[#o+1] = (st.sid or 0) .. ':' .. st.from .. '-' .. st.to end; "
                              "return table.concat(o, ' ') .. ' total=' .. total .. ' target=' .. target end)()")
        # Without vendor recipes: A until it turns too expensive per point, then B.
        self.assertTrue(steps.startswith("1001:1-"), steps)
        self.assertIn("1002:", steps)
        self.assertNotIn("1003:", steps)
        self.assertIn("target=120", steps)

    def test_route_with_buyable_recipes(self):
        steps = self.lua.eval("(function() local s = WoWAHProf:Route(171, 50, true); "
                              "local o = {}; for _, st in ipairs(s) do o[#o+1] = (st.sid or 0) end; return table.concat(o, ' ') end)()")
        self.assertIn("1003", steps)

    def test_profit_rows_and_known_filter(self):
        n_all = self.lua.eval("#WoWAHProf:ProfitRows(171, false)")
        n_known = self.lua.eval("#WoWAHProf:ProfitRows(171, true)")
        self.assertEqual(n_all, 2)  # Potion C has no product item
        self.assertEqual(n_known, 0)
        top = self.lua.eval("WoWAHProf:ProfitRows(171, false)[1].sid")
        self.assertEqual(top, 1002)  # 14k profit x 5/day beats 746 x 20/day

    def test_learn_text(self):
        text = self.lua.eval("WoWAHProf:LearnText(1003)")
        self.assertIn("Vendor Bob", text)
        self.assertIn("Stormwind", text)
        self.assertIn("Ogre", text)
        self.assertIn("På AH", text)

    def test_item_name_from_game_never_throws(self):
        self.assertIn("Game Item", self.lua.eval("(WoWAHProf:MatsText({0,0,0,0,0,0,0,1,'',0,0,1,{777,1,778,1}}))"))

    def test_window_builds_and_refreshes(self):
        self.lua.execute("WoWAHProf:Toggle()")
        self.assertTrue(self.lua.eval("rawget(WoWAHProfFrame, [[_shown]])"))
        self.lua.execute("WoWAHProf.mode = 'profit'; WoWAHProf:Refresh()")
        self.lua.execute("WoWAHProf.sel = WoWAHProf.rows[1]; WoWAHProf:Refresh()")
        self.lua.execute("WoWAHProf.mode = 'level'; WoWAHProf.sel = nil; WoWAHProf:Refresh()")
        self.lua.execute("WoWAHProf.sel = WoWAHProf.rows[1]; WoWAHProf:Refresh()")
        self.lua.execute("SlashCmdList.WOWAHPROF('')")  # registered even on a modern client
        self.assertFalse(self.lua.eval("rawget(WoWAHProfFrame, [[_shown]])"))


if __name__ == "__main__":
    unittest.main()
