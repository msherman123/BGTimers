-- Minimal fake WoW API for BG Timers. Usage: luajit harness.lua <path to BGTimers.lua>
local NOW, fails = 1000, 0
local function check(ok, what) print((ok and "PASS " or "FAIL ") .. what); if not ok then fails = fails + 1 end end
local frames, texts, sounds = {}, {}, {}
local function widget()
    local w = { scripts = {}, events = {}, shown = true, w = 290, h = 260, text = "" }
    local special = {
        SetScript = function(s, k, f) s.scripts[k] = f end,
        RegisterEvent = function(s, e) s.events[e] = true end,
        UnregisterEvent = function(s, e) s.events[e] = nil end,
        Show = function(s) s.shown = true end, Hide = function(s) s.shown = false end,
        SetShown = function(s, v) s.shown = v and true or false end,
        IsShown = function(s) return s.shown end,
        SetSize = function(s, a, b) s.w, s.h = a, b end,
        SetWidth = function(s, a) s.w = a end, SetHeight = function(s, a) s.h = a end,
        GetWidth = function(s) return s.w end, GetHeight = function(s) return s.h end,
        GetLeft = function() return 100 end, GetTop = function() return 500 end,
        GetPoint = function() return "CENTER", nil, "CENTER", 0, 0 end,
        SetText = function(s, t) s.text = t end, GetText = function(s) return s.text end,
        CreateTexture = function() return widget() end,
        CreateFontString = function() local f = widget(); texts[#texts + 1] = f; return f end,
        GetFrameLevel = function() return 1 end, GetStringWidth = function() return 10 end,
        GetCenter = function() return 0, 0 end, GetEffectiveScale = function() return 1 end,
        GetValue = function() return 0 end,
    }
    return setmetatable(w, { __index = function(_, k)
        if special[k] then return special[k] end
        if type(k) == "string" and k:match("^[A-Z]") then return function() end end
    end })
end
function CreateFrame(_, name) local f = widget(); frames[#frames + 1] = f; if name then _G[name] = f end; return f end
UIParent, Minimap, GameTooltip = widget(), widget(), widget()
SlashCmdList = {}
function GameTooltip_Hide() end
function GetTime() return NOW end
function PlaySound(id) sounds[#sounds + 1] = id; return true end
local zone = "Alterac Valley"
function IsInInstance() return true, "pvp" end
function GetInstanceInfo() return zone, "pvp" end
function GetRealZoneText() return zone end
function GetZoneText() return zone end
function IsShiftKeyDown() return false end
wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
date = os.date; time = os.time
local units = {}
function UnitName(u) return units[u] and units[u].name end
function UnitAffectingCombat(u) return units[u] and units[u].combat or false end
function UnitHealth(u) return units[u] and units[u].hp end
function UnitHealthMax(u) return units[u] and 1000 end
function UnitIsDead(u) return units[u] and units[u].dead or false end
local SECRET = {}
function issecretvalue(v) return v == SECRET end

local src = assert(io.open(arg[1])):read("*a")
src = src .. "\nBGT = { timers = timers, Tick = Tick, list = BuildList, mini = MiniList, db = function() return db end }\n"
assert(loadstring(src, "BGTimers"))("BGTimers")

local ev, driver
for _, f in ipairs(frames) do
    if f.events.ADDON_LOADED then ev = f end
    if f.scripts.OnUpdate and not driver then driver = f end
end
local function fire(...) ev.scripts.OnEvent(ev, ...) end
local errors
local function ADV(s)
    for _ = 1, math.floor(s * 5 + 0.5) do
        NOW = NOW + 0.2
        for _, f in ipairs(frames) do if f.scripts.OnUpdate then f.scripts.OnUpdate(f, 0.2) end end
    end
end
fire("ADDON_LOADED", "BGTimers")
fire("PLAYER_ENTERING_WORLD")
ADV(1)
local T, db = BGT.timers, BGT.db()
local D, V = "boss:Drek'Thar", "boss:Vanndar Stormpike"
local function yell(who) fire("CHAT_MSG_MONSTER_YELL", "Something loud!", who) end
local function reset() wipe(T); wipe(units); ADV(40); wipe(sounds) end

check(T["o:Iceblood Tower"] ~= nil, "entered AV")
reset(); yell("Drek'Thar")
check(T[D] and T[D].dim and not T[D].engaged and #sounds == 0, "single yell is a quiet 'yelled?' row")
for _ = 1, 10 do ADV(20); yell("Drek'Thar") end
check(T[D] ~= nil, "repeated yells keep the row alive")
ADV(65); check(T[D] == nil, "row expires after silence")

reset(); units.raid7target = { name = "Drek'Thar", combat = true, hp = 640 }; ADV(1)
check(T[D] and T[D].engaged and T[D].hp == 64, "raid member's target in combat = engaged with health")
check(#sounds == 1 and sounds[1] == 8959, "general plays the general sound once")
ADV(120); check(T[D] ~= nil and #sounds == 1, "long fight: stays, no repeat sound")
yell("Drek'Thar"); check(T[D].engaged, "yell does not downgrade engaged")
wipe(units); ADV(5)
local shownHp = "none"
for _, e in ipairs(BGT.list()) do if e.key == D then shownHp = e.hp end end
check(shownHp == nil, "stale health is hidden")
ADV(65); check(T[D] == nil, "engaged row expires once out of sight")

reset(); yell("Vanndar Stormpike"); units.target = { name = "Vanndar Stormpike", combat = true, hp = 1000 }; ADV(1)
check(T[V] and T[V].engaged and #sounds == 1, "yelled row upgrades to engaged")
units.target.dead = true; ADV(1); check(T[V] == nil, "dead boss clears the row")

reset(); units.target = { name = "Captain Galvangar", combat = true, hp = 500 }; ADV(1)
check(T["boss:Captain Galvangar"] and sounds[1] == 8960, "captain plays the quieter sound")
reset(); units.target = { name = "Drek'Thar", combat = false, hp = 1000 }; ADV(1)
check(T[D] == nil, "idle boss is not engaged")
units.target = { name = SECRET, combat = true }; ADV(1)
check(T[D] == nil, "hidden name is ignored without error")
units.target = { name = "Drek'Thar", combat = SECRET }; ADV(1)
check(T[D] == nil, "hidden combat state is ignored")
units.target = { name = "Drek'Thar", combat = true, hp = SECRET }; ADV(1)
check(T[D] and T[D].engaged and T[D].hp == nil, "hidden health: engaged without percent")

local slash = SlashCmdList.BGTIMERS
reset(); slash("test"); ADV(1)
local fw, fh = BGTimersFrame.w, BGTimersFrame.h
slash("mini"); ADV(1)
check(db.mini and BGTimersFrame.w == 230, "mini view uses its own width")
-- header 22 + totals (2 x 17 + 6) + boss rows (25 + 19) + 4 countdowns (19 each) - gap 1 + padding 5
check(BGTimersFrame.h == 22 + 40 + 25 + 19 + 4 * 19 - 1 + 5, "mini height fits its rows (" .. BGTimersFrame.h .. ")")
db.miniFrame.h = 120; ADV(1)
check(BGTimersFrame.h == 120, "mini height stops at the allowed maximum")
db.miniFrame.h = 300; ADV(1)
BGTimersFrame.IsMouseOver = function() return true end; ADV(1)
BGTimersFrame.IsMouseOver = function() return false end; ADV(1)
local m, totals = BGT.mini(BGT.list())
check(totals[1].label == "Towers" and totals[1].Alliance == 1 and totals[1].Horde == 1 and totals[1].lost == 1, "tower totals")
check(totals[2].label == "Graveyards" and totals[2].Alliance == 1 and totals[2].Horde == 1, "graveyard totals")
local shownTotals = false
for _, f in ipairs(texts) do if f.text == "Graveyards" then shownTotals = true end end
check(shownTotals, "totals panel drawn")
local hdr, owned = false, false
for _, e in ipairs(m) do
    if e.header then hdr = true end
    if e.static and not e.summary and not e.flash and e.section ~= "score" then owned = true end
    print("   mini | " .. e.label .. " | " .. tostring(e.text or e.hp or math.floor(e.rem)))
end
check(not hdr and not owned, "mini has no headers or steady owned rows")
check(m[1].label == "!! DREK'THAR ENGAGED" and m[2].label == "VANNDAR yelled?", "bosses lead the mini list")
local last, sorted = 0, true
for _, e in ipairs(m) do if e.rank == 3 then if e.rem < last then sorted = false end last = e.rem end end
check(sorted, "countdowns sorted soonest first")
BGTimersFrame:SetSize(200, 120); slash("mini"); ADV(1)
check(not db.mini and BGTimersFrame.w == fw and BGTimersFrame.h == fh, "full size restored")
slash("mini"); check(BGTimersFrame.w == 200 and db.miniFrame.h == 300, "mini width and maximum height remembered")
reset(); ADV(1)
check(BGTimersFrame.h < 90, "mini window shrinks when there is little to show (" .. BGTimersFrame.h .. ")")
slash("mini"); ADV(1); check(BGTimersFrame.h == fh, "shrinking does not change the full window height"); slash("mini")
fire("ADDON_LOADED", "BGTimers"); check(BGTimersFrame.w == 200, "mini size applied on load")
units.target = { name = "Drek'Thar", combat = true, hp = 300 }; slash("boss")
for _, z in ipairs({ "Warsong Gulch", "Arathi Basin" }) do zone = z; fire("ZONE_CHANGED_NEW_AREA"); slash("test"); ADV(3) end
check(true, "mini draws in WSG and AB without errors")
print("FAILS: " .. fails)
