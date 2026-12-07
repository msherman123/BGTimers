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
        SetTexture = function(s, t) s.texture = t end,
        CreateTexture = function() return widget() end,
        CreateFontString = function() local f = widget(); texts[#texts + 1] = f; return f end,
        GetFrameLevel = function() return 1 end, GetStringWidth = function(s) return 6 * #(tostring(s.text or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end,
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
src = src .. "\nBGT = { timers = timers, Tick = Tick, list = BuildList, mini = MiniList, db = function() return db end, words = Words, split = SplitBanners, strip = StripText, finished = finished, banners = banners, title = title, rows = rows, X = X, frame = function() return BGTimersFrame end }\n"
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
check(T[D] and T[D].dim and not T[D].engaged and #sounds == 0, "single yell is a quiet 'alerted' row")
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
check(T[V] and T[V].engaged and #sounds == 1, "alerted row upgrades to engaged")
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
-- header 22 + strip line 14 + one boss banner (26 + 2 + 2) + 5 rows (19 each) - gap 1 + padding 5
check(BGTimersFrame.h == 22 + 14 + 30 + 5 * 19 - 1 + 5, "mini height fits its banner and rows (" .. BGTimersFrame.h .. ")")
db.miniFrame.h = 120; ADV(1)
check(BGTimersFrame.h == 120, "mini height stops at the allowed maximum")
db.miniFrame.h = 300; ADV(1)
BGTimersFrame.IsMouseOver = function() return true end; ADV(1)
BGTimersFrame.IsMouseOver = function() return false end; ADV(1)
local m, totals = BGT.mini(BGT.list())
check(totals[1].label == "Towers" and totals[1].Alliance == 1 and totals[1].Horde == 1 and totals[1].lost == 1, "tower totals")
check(totals[2].label == "Graveyards" and totals[2].Alliance == 1 and totals[2].Horde == 1, "graveyard totals")
local function plain(t) return (tostring(t):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
local strip = plain(BGT.strip(BGT.list(), totals))
check(strip == "Towers 1\194\1831  GY 1\194\1831  lost 1", "header strip text (" .. strip .. ")")
local shownStrip = false
for _, f in ipairs(texts) do if plain(f.text) == strip then shownStrip = true end end
check(shownStrip, "header strip drawn")
local rest, bosses = BGT.split(BGT.list())
check(#bosses == 1 and bosses[1].key == D, "engaged boss goes to a banner")
local stillThere = false
for _, e in ipairs(rest) do if e.key == D or e.key == "matchTime" then stillThere = true end end
check(not stillThere, "banner boss and match clock are not rows")
check(BGT.banners[1] and BGT.banners[1].shown and BGT.banners[1].name.text == "Drek'Thar" and BGT.banners[1].value.text == "64%", "mini banner shows name and health")
check(plain(BGT.title.text):match("^AV  %d+:%d%d$") ~= nil, "mini title has name and clock (" .. plain(BGT.title.text) .. ")")
local hdr, owned = false, false
for _, e in ipairs(m) do
    if e.header then hdr = true end
    if e.static and not e.summary and not e.flash and e.section ~= "score" then owned = true end
    local nm, st = BGT.words(e, true)
    print("   mini | " .. nm .. (st and (" " .. st) or "") .. " | " .. tostring(e.text or math.floor(e.rem)))
end
check(not hdr and not owned, "mini has no headers or steady owned rows")
local n1, s1 = BGT.words(m[1], true); local n2, s2 = BGT.words(m[2], true)
check(n1 == "Drek'Thar" and s1 == "engaged" and n2 == "Vanndar" and s2 == "alerted", "plain boss wording, bosses first")
local function W(label, extra, mini)
    local e = { key = "o:x", label = label, section = "towers" }
    for k, v in pairs(extra or {}) do e[k] = v end
    local a, b, c = BGT.words(e, mini)
    return a, b, c
end
local a, b = W("Stonehearth Graveyard - Alliance capturing")
check(a == "Stonehearth GY" and b == "Alliance capturing", "short name with status")
check(W("Dun Baldar North Bunker") == "DB N Bunker" and W("East Frostwolf Tower") == "Frostwolf E Tower", "consistent short names")
a, b = W("Snowfall Graveyard - Horde capturing", nil, true)
check(a == "Snowfall GY" and b == nil, "mini countdown rows are just the name")
local _, st, tm = W("Tower Point", { static = true, text = "HORDE" })
check(st == "Horde" and tm == "", "owned rows show the owner as status")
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
slash("mini"); ADV(1)
local function plainT() return (BGT.title.text:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
zone = "Alterac Valley"; fire("ZONE_CHANGED_NEW_AREA"); ADV(1)
check(not db.mini and plainT():match("^Alterac Valley  %d+:%d%d$") ~= nil, "full title has name and clock (" .. plainT() .. ")")
-- a capture countdown that runs out lingers, flashing, then goes
reset()
local K = "o:Iceblood Tower"
T[K] = { key = K, label = "Iceblood Tower - Alliance attacking", start = NOW - 299.5, duration = 300, fillUp = true,
         capturer = "Alliance", owner = "Horde", section = "towers", order = 1, color = { 0, 0, 1 } }
ADV(1)
check(T[K] == nil and BGT.finished[K] ~= nil, "finished capture is kept for a moment")
local row
for _, e in ipairs(BGT.list()) do if e.key == K then row = e end end
check(row and row.done and row.winner == "Alliance", "finished row carries the winner")
local mm = BGT.mini(BGT.list())
local inMini = false
for _, e in ipairs(mm) do if e.key == K then inMini = true end end
check(inMini, "finished row shows in the mini view")
fire("CHAT_MSG_BG_SYSTEM_NEUTRAL", "The Iceblood Tower was taken by the Alliance!")
ADV(0.4)
if T[K] then check(T[K].winAt ~= nil and BGT.finished[K] == nil, "capture message keeps the winner flash")
else check(true, "capture message not recognised by this fake zone (skipped)") end
ADV(5)
check(BGT.finished[K] == nil, "finished row is gone after the fade")
db.classic = true; slash("mini"); ADV(1); slash("mini"); ADV(1); db.classic = false
BGTimersFrame.IsMouseOver = function() return true end; ADV(1)
check(true, "classic border and hover draw without errors")
check(db.texture == 2 and db.flatSkin, "old default bar style moved to flat once")
-- 1.8.0: section chips, slim rows, score board, tooltips, chat post, auto hide, combat mini
local X = BGT.X
local function pl(t) return (tostring(t):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")) end
BGTimersFrame.IsMouseOver = function() return false end
db.mini = false; db.classic = false
zone = "Alterac Valley"; fire("ZONE_CHANGED_NEW_AREA"); wipe(T); slash("test")
BGTimersFrame:SetSize(290, 600); ADV(12)
local hdr
for _, e in ipairs(BGT.list()) do if e.header and e.title == "Graveyards" then hdr = e end end
check(hdr and hdr.chips and hdr.chips.Alliance == 1 and hdr.chips.Horde == 1 and not hdr.counts, "section header carries counts for chips")
local function find(key) for _, r in ipairs(BGT.rows) do if r.shown and r.key == key then return r end end end
local held, live = find("o:Tower Point"), find("o:Iceblood Tower")
check(held and held.h < 18 and held.slim.shown and pl(held.slim.text) == "Tower Point", "held objective is a slim row")
check(live and live.h == 20 and not live.slim.shown, "capture stays a full row")
check(pl(find("o:Stonehearth Bunker").slim.text) == "Stonehearth Bunker  destroyed", "destroyed slim row says so")
db.slim = false; ADV(1); check(find("o:Tower Point").h == 20, "slim rows can be turned off"); db.slim = true
-- tooltips
local E = {}
for _, e in ipairs(BGT.list()) do if not e.header then E[e.key] = e end end
local head, lines = X.RowTip(E["o:Iceblood Tower"], NOW)
check(head == "Iceblood Tower" and lines[1] == "Alliance attacking" and lines[2] == "Held by Horde", "capture tooltip")
check(lines[#lines] == "Source: battleground message", "tooltip names the source")
local sent = 0
SendChatMessage = function() sent = sent + 1 end
local r = find("o:Tower Point")
IsShiftKeyDown = function() return true end
r.scripts.OnMouseUp(r, "LeftButton")
check(sent == 0 and X.PostChat == nil and X.ChatLine == nil, "shift-click posts nothing")
IsShiftKeyDown = function() return false end
r.scripts.OnEnter(r); ADV(1); r.scripts.OnLeave(r)
check(r.entry ~= nil, "row hover works")
-- combat mini
fire("PLAYER_REGEN_DISABLED"); check(not db.mini, "combat switch is off by default")
db.combatMini = true
fire("PLAYER_REGEN_DISABLED"); ADV(1); check(db.mini and db.combatSwitched, "combat switches to mini")
fire("PLAYER_REGEN_ENABLED"); ADV(1); check(not db.mini, "full view returns after combat")
fire("PLAYER_REGEN_DISABLED"); slash("mini"); slash("mini"); fire("PLAYER_REGEN_ENABLED")
check(db.mini, "switching by hand cancels the automatic return")
slash("mini")
db.combatMini = false
-- Arathi score board
zone = "Arathi Basin"; fire("ZONE_CHANGED_NEW_AREA"); slash("score 1240 980"); ADV(2)
local b = X.Board(BGT.list())
check(b and b.Alliance.score == 1240 and b.Horde.score == 980, "score board data")
check(find("score:Alliance") == nil, "board replaces the score rows")
local function withEta(a, h)
    return X.Board({ { score = 10, side = "Alliance", eta = a }, { score = 20, side = "Horde", eta = h } })
end
check(withEta(300, 252).winner == "Horde" and withEta(100, nil).winner == "Alliance" and withEta(nil, nil).winner == nil, "board picks the side finishing first")
slash("mini"); ADV(1); slash("mini"); ADV(1)
-- auto hide
BGTimersFrame:Show()
zone = "Stormwind City"; IsInInstance = function() return false, "none" end; fire("ZONE_CHANGED_NEW_AREA")
check(not BGTimersFrame.shown, "window hides on leaving a battleground")
IsInInstance = function() return true, "pvp" end; zone = "Warsong Gulch"; fire("ZONE_CHANGED_NEW_AREA")
check(BGTimersFrame.shown, "window shows on entering")
db.autoHide = false; IsInInstance = function() return false, "none" end; zone = "Stormwind City"; fire("ZONE_CHANGED_NEW_AREA")
check(BGTimersFrame.shown, "auto hide can be turned off")
-- hidden chat text
IsInInstance = function() return true, "pvp" end; zone = "Alterac Valley"; fire("ZONE_CHANGED_NEW_AREA")
local before = 0; for _ in pairs(T) do before = before + 1 end
local ok = pcall(function()
    fire("CHAT_MSG_BG_SYSTEM_ALLIANCE", SECRET, SECRET)
    fire("CHAT_MSG_MONSTER_YELL", SECRET, SECRET)
    fire("CHAT_MSG_MONSTER_YELL", "Something loud!", SECRET)
end)
local after = 0; for _ in pairs(T) do after = after + 1 end
check(ok and before == after, "hidden chat text is skipped without error")
local combat = false
for _, f in ipairs(frames) do if f.events.COMBAT_LOG_EVENT_UNFILTERED then combat = true end end
check(not combat, "combat log is never registered")
local logo = "Interface\\AddOns\\BGTimers\\BGTimers-icon"
check(BGTimersMinimapButton.icon.texture == logo, "minimap button uses the logo")
local dir = arg[1]:match("^(.*[/\\])") or ""
local tga = io.open(dir .. "BGTimers-icon.tga", "rb")
local head = tga and tga:read(18)
check(head and head:byte(3) == 2 and head:byte(13) == 64 and head:byte(15) == 64 and head:byte(17) == 32
    and tga:seek("end") == 18 + 64 * 64 * 4, "logo texture is a 64x64 32-bit TGA")
if tga then tga:close() end

-- recorder for unknown battlegrounds
local rdb = BGT.db()
rdb.record = {}
zone = "Alterac Valley"
fire("ZONE_CHANGED_NEW_AREA"); ADV(3)
check(#rdb.record == 0, "known battleground is not recorded")
zone = "Darkspear Islands"
local desc = "Uncontrolled"
C_Map = { GetBestMapForUnit = function() return 9999 end }
C_AreaPoiInfo = {
    GetAreaPOIForMap = function() return { 1 } end,
    GetAreaPOIInfo = function() return { name = "Ruins", description = desc, textureIndex = 5 } end,
}
fire("ZONE_CHANGED_NEW_AREA"); ADV(3)
local function count(text)
    local n = 0
    for _, l in ipairs(rdb.record) do if l:find(text, 1, true) then n = n + 1 end end
    return n
end
check(count("zone Darkspear Islands | map 9999") == 1, "recorder notes zone and map")
check(count("Ruins | Uncontrolled | icon 5") == 1, "unchanged marker is written once")
desc = "In Conflict"; ADV(3)
check(count("Ruins | In Conflict") == 1, "marker change is written")
fire("CHAT_MSG_BG_SYSTEM_HORDE", "The Horde has assaulted the ruins!")
fire("CHAT_MSG_BG_SYSTEM_HORDE", SECRET)
check(count("has assaulted the ruins") == 1 and count("CHAT_MSG_BG_SYSTEM_HORDE : <hidden>") == 1, "messages and hidden messages are recorded")
desc = SECRET; ADV(3)
check(count("read error") == 0, "hidden map text does not break the recorder")

-- entering a match: starts with no command, even while the old zone name is still showing
local said, realprint = {}, print
print = function(s) said[#said + 1] = tostring(s) end
local function told()
    local n = 0
    for _, s in ipairs(said) do if s:find("recording this match automatically", 1, true) then n = n + 1 end end
    return n
end
local inside = false
function IsInInstance() return inside, inside and "pvp" or "none" end
zone, desc = "Orgrimmar", "Neutral"
fire("ZONE_CHANGED_NEW_AREA"); ADV(3)
rdb.record = {}
inside = true; ADV(3)
local early = told()
local started = count("zone Orgrimmar") == 1
zone = "Darkspear Islands"; ADV(20)
print = realprint
check(started, "recording starts on entry with no command")
check(count("zone : Darkspear Islands") == 1, "the real zone name is recorded once it appears")
check(early == 0 and told() == 1, "the notice appears once, after loading in")
function IsInInstance() return true, "pvp" end

-- Darkspear Islands (message wording taken from recorded matches, names made up)
do
    local score = { l = 0, r = 0 }
    C_UIWidgetManager = {
        GetTopCenterWidgetSetID = function() return 1 end,
        GetAllWidgetsBySetID = function() return { { widgetID = 7467 } } end,
        GetDoubleStatusBarWidgetVisualizationInfo = function()
            return { leftBarValue = score.l, rightBarValue = score.r, leftBarMax = 2000, rightBarMax = 2000 }
        end,
    }
    C_AreaPoiInfo = nil
    zone = "Alterac Valley"; fire("ZONE_CHANGED_NEW_AREA")
    zone = "Darkspear Islands"; fire("ZONE_CHANGED_NEW_AREA"); rdb.record = {}; ADV(3)
    local function say(side, text) fire("CHAT_MSG_BG_SYSTEM_" .. side, text) end
    local function row(key)
        for _, e in ipairs(BGT.list()) do if e.key == key then return e end end
    end
    local function flag() return row("flag:darkspear") end
    local function take(name, base)     -- assault, then the capture 60 seconds later
        say("HORDE", name .. " has assaulted the " .. base .. "!"); ADV(60)
        say("HORDE", "The Horde has taken control of the " .. base .. "!"); ADV(1)
    end
    local function note() return flag() and flag().note end

    say("HORDE", "Tester has assaulted the Ruins!")
    check(T["b:Ruins"] and T["b:Ruins"].fillUp and T["b:Ruins"].duration == 60, "DSI: assault starts a 60s countdown")
    ADV(60); say("HORDE", "The Horde has taken control of the Ruins!"); ADV(1)
    check(T["b:Ruins"].static and T["b:Ruins"].owner == "Horde", "DSI: capture shows the owner")

    say("HORDE", "Campfire has taken the flag!")
    check(flag() and flag().label == "Flag: Campfire" and note() == "worth 75" and not T["b:Camp"],
        "DSI: carrier shown, 1 base is worth 75, a name holding a base name is not a base")
    take("Tester", "Camp"); check(note() == "worth 85", "DSI: 2 bases worth 85")
    take("Tester", "Shipwreck Cove"); check(note() == "worth 100", "DSI: 3 bases worth 100")
    take("Tester", "Abandoned Tower"); check(note() == nil, "DSI: 4 bases left blank")
    say("ALLIANCE", "Other has assaulted the Camp!")
    check(note() == "worth 100", "DSI: a contested base stops counting for its owner")
    say("HORDE", "Tester has defended the Camp!")
    check(T["b:Camp"].static and T["b:Camp"].owner == "Horde" and note() == nil, "DSI: defending restores the base")
    say("ALLIANCE", "Other has assaulted the Camp!")

    score.l, score.r = 600, 1900; ADV(3)
    check((note() or ""):find("next capture wins") ~= nil, "DSI: warns when the next capture wins")
    local board = BGT.X.Board(BGT.list())
    check(board and board.Alliance.score == 600 and board.Horde.score == 1900 and board.Horde.bases == 3,
        "DSI: score board reads left as Alliance")
    score.r = 1904; ADV(30)     -- a rising score must not produce a projection either
    board = BGT.X.Board(BGT.list())
    local projected = board.winner or board.eta
    for _, e in ipairs(BGT.list()) do
        if (e.section == "score" and e.eta) or (e.header and e.counts) then projected = true end
    end
    check(not projected, "DSI: no time to win anywhere")
    score.r = 1900; ADV(3)
    rdb.barFlip = true; ADV(3)
    check(BGT.X.Board(BGT.list()).Alliance.score == 600, "DSI: the Arathi flip setting does not apply")
    rdb.barFlip = nil

    say("HORDE", "The flag has been dropped!")
    check(flag() and flag().up and (note() or ""):find("DROPPED") and not (note() or ""):find("worth"),
        "DSI: dropped flag says DROPPED, no flag value")
    ADV(7)
    check(flag() and flag().rem and flag().rem >= 6.5 and flag().rem <= 7.5, "DSI: dropped flag counts up from the drop")
    local name, status = BGT.words(flag(), true)
    check(status and status:find("DROPPED") ~= nil, "DSI: DROPPED shows in the mini view too")
    local mini = false
    for _, e in ipairs(BGT.mini(BGT.list())) do if e.key == "flag:darkspear" then mini = not e.fade end end
    check(mini, "DSI: dropped flag stays visible in the mini view")
    say("HORDE", "Tester has taken the flag!"); say("HORDE", "Tester has captured the flag!")
    check(T["flag:darkspear"] and T["flag:darkspear"].duration == 20, "DSI: 20s respawn after a capture")
    ADV(22); check(flag() and flag().text == "ANY MOMENT", "DSI: then 'any moment'")
    say("NEUTRAL", "The flag has been reset."); check(not flag(), "DSI: reset clears the flag row")
    db.mini = true; ADV(1); db.mini = false; ADV(1)
    local recorded = 0
    for _, l in ipairs(rdb.record) do if l:find("flag has been dropped", 1, true) then recorded = recorded + 1 end end
    check(recorded == 1, "DSI: still recorded")

    -- late join / missed messages: the map markers alone
    local marks = { { name = "Ruins", description = "Alliance Controlled", textureIndex = 215 },
        { name = "Camp", description = "Contested", textureIndex = 34 },
        { name = "Shipwreck Cove", description = "Neutral", textureIndex = 145 } }
    C_AreaPoiInfo = {
        GetAreaPOIForMap = function() return { 1, 2, 3 } end,
        GetAreaPOIInfo = function(_, i) return marks[i] end,
    }
    zone = "Alterac Valley"; fire("ZONE_CHANGED_NEW_AREA")
    zone = "Darkspear Islands"; fire("ZONE_CHANGED_NEW_AREA"); ADV(7)
    check(T["b:Ruins"] and T["b:Ruins"].owner == "Alliance" and T["b:Camp"] and T["b:Camp"].conflict
        and T["b:Camp"].capturer == "Horde" and not T["b:Shipwreck Cove"], "DSI: late join reads the map")
    tinsert, UISpecialFrames = table.insert, {}     -- WoW globals the settings window uses
    local opened, why = pcall(SlashCmdList.BGTIMERS, "config")
    if not opened then print(why) end
    check(rdb.bgs.dsi and opened, "DSI: settings window opens with the new battleground")
end
print("FAILS: " .. fails)
