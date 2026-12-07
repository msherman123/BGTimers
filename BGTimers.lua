------------------------------------------------------------
-- BG Timers  (WoW Classic Era / "Forever" client)
-- Small resizable window with battleground timers.
-- Slash: /bgt  /bgtimers
------------------------------------------------------------
local ADDON = "BGTimers"
local floor, ceil, max, min = math.floor, math.ceil, math.max, math.min

local db            -- saved variables
local curBG         -- "wsg" | "ab" | "av" | nil
local forcedBG      -- set by /bgt bg <id> for testing
local timers = {}   -- event-driven timers, keyed by unique key
local dismissed = {} -- virtual timers (match time / limit) the user cleared
local abOwner = {}   -- Arathi Basin: base -> "Alliance"/"Horde"
local avOwner = {}   -- Alterac Valley: graveyard -> last known owner
local nextSync = 0     -- next time to read the map markers
local learnQ = {}      -- chat-confirmed states waiting to teach us what a map icon means
local seenState = {}   -- last map state seen for each objective (to notice changes while we are here)
local enteredAt = 0   -- GetTime() when we entered the battleground
local matchStart       -- GetTime() when we saw the match actually start (nil if we did not)
local prepSeen = false -- we saw the player's "Preparation" buff (the start countdown)
local lastScan = 0     -- last time the buffs were scanned for it
local reported, reportedN = {}, 0   -- unreadable messages already shown to the user
local wsgScore = { Alliance = 0, Horde = 0 }
local bossYellAt, bossLive = {}, {}  -- Alterac Valley boss tracking (see BossYelled / BossActivity)
local ev            -- event frame, created near the bottom of the file
local DetectBG      -- forward declaration, defined below
local UpdateGlow, ApplyAppearance   -- defined further down
local startSrc = "none"              -- how we learned the match start (for /bgt status)
local stats = { ours = 0, theirs = 0 }   -- objectives/flags taken by each side this match
local matchOver = false              -- result already recorded
local attackUntil, attackText = 0, nil   -- one of OUR objectives is under attack (minimap pulse)

local nextScore = 0
local abEst = { Alliance = 0, Horde = 0 }   -- Arathi Basin: score estimated from the bases each side holds
local tallyOn, lastTally = false, 0          -- true once we saw the match start and have tracked it since
local scoreInfo = { Alliance = { hist = {} }, Horde = { hist = {} } }

------------------------------------------------------------
-- Icons / colors
------------------------------------------------------------
local ICON = {
    clock     = "Interface\\AddOns\\BGTimers\\BGTimers-icon",
    clock2    = "Interface\\AddOns\\BGTimers\\BGTimers-icon",
    limit     = "Interface\\Icons\\Spell_Holy_BorrowedTime",
    flagH     = "Interface\\Icons\\INV_BannerPVP_01",
    flagA     = "Interface\\Icons\\INV_BannerPVP_02",
    base      = "Interface\\Icons\\INV_BannerPVP_02",
    graveyard = "Interface\\Icons\\INV_Misc_Bone_HumanSkull_01",
    tower     = "Interface\\Icons\\INV_Torch_Lit",
    bunker    = "Interface\\Icons\\INV_Misc_Bomb_04",
    boss      = "Interface\\Icons\\Ability_Warrior_Charge",
    mine      = "Interface\\Icons\\INV_Pick_02",
}

-- A color always means exactly one thing:
--   Alliance = blue, Horde = red. These two are used for NOTHING else.
--   gray = nobody owns it / unknown, dark gray = destroyed,
--   teal = match clock / start countdown, gold = match time limit.
-- Who owns something and who is capturing it are never told apart by shade:
-- an owned object is a solid bar in the owner's color; an object being captured
-- shows the capturer's color filling up over a dimmed background in the CURRENT
-- owner's color (gray if nobody owns it yet). The side's name is also written out.
local COLOR = {
    Alliance  = { 0.10, 0.45, 1.00 },
    Horde     = { 0.90, 0.10, 0.10 },
    neutral   = { 0.55, 0.55, 0.55 },
    destroyed = { 0.20, 0.20, 0.20 },
    panel     = { 0.18, 0.18, 0.18 },
    clock     = { 0.15, 0.65, 0.55 },
    limit     = { 0.85, 0.70, 0.15 },
}

local function FC(who) return COLOR[who] or COLOR.neutral end

-- Optional alternate faction colors (the default stays Alliance blue / Horde red)
local THEMES = {
    { "Classic: blue / red",              { 0.10, 0.45, 1.00 }, { 0.90, 0.10, 0.10 } },
    { "Colorblind-safe: blue / orange",   { 0.00, 0.45, 0.70 }, { 0.95, 0.60, 0.00 } },
    { "Bright: sky blue / hot red",       { 0.25, 0.70, 1.00 }, { 1.00, 0.25, 0.30 } },
}
local function ApplyTheme(i)
    local t = THEMES[i] or THEMES[1]
    for k = 1, 3 do COLOR.Alliance[k] = t[2][k]; COLOR.Horde[k] = t[3][k] end
end

local function Hex(c)
    return string.format("%02x%02x%02x", floor(c[1] * 255 + 0.5), floor(c[2] * 255 + 0.5), floor(c[3] * 255 + 0.5))
end

-- Window sections (a header is only drawn when its section has something in it)
local SECTION_TITLE = {
    bosses = "Bosses", graveyards = "Graveyards", bunkers = "Bunkers", towers = "Towers",
    flags = "Flags", bases = "Bases", match = "Match", score = "Score", mines = "Mines",
}
local SECTION_ORDER = {
    wsg = { "flags", "match" },
    ab  = { "score", "bases", "match" },
    av  = { "bosses", "graveyards", "bunkers", "towers", "mines", "match" },
    dsi = { "score", "flags", "bases", "match" },
    any ={ "score", "bosses", "flags", "bases", "graveyards", "bunkers", "towers", "mines", "match" },
}
local KIND_SECTION = { graveyard = "graveyards", bunker = "bunkers", tower = "towers", mine = "mines" }

------------------------------------------------------------
-- Battleground / timer definitions
-- duration is in seconds and editable in settings where editable = true
------------------------------------------------------------
local function CommonTimers()
    return {
        { id = "battleStart", name = "Battle start countdown", icon = ICON.clock },
        { id = "matchTime",   name = "Match elapsed time",     icon = ICON.clock2 },
        { id = "timeLimit",   name = "Time left until match limit (0 = off)", icon = ICON.limit,
          duration = 0, editable = true },
    }
end

local function Join(a, b)
    for _, v in ipairs(b) do a[#a + 1] = v end
    return a
end

local DEFS = {
    wsg = {
        name = "Warsong Gulch",
        timers = Join({
            { id = "flagCarrier", name = "Flag carrier (who has the flag)", icon = ICON.flagA },
            { id = "flagReturn",  name = "Dropped flag auto-return",        icon = ICON.flagA, duration = 60, editable = true },
            { id = "flagRespawn", name = "Flag respawn after capture",      icon = ICON.flagH, duration = 23, editable = true },
            { id = "score",       name = "Capture score",                   icon = ICON.flagA },
        }, CommonTimers()),
    },
    ab = {
        name = "Arathi Basin",
        timers = Join({
            { id = "baseCapture", name = "Contested base capture countdown", icon = ICON.base, duration = 60, editable = true },
            { id = "baseTaken",   name = "Base captured highlight (seconds)",   icon = ICON.base, duration = 10, editable = true },
            { id = "baseStatus",  name = "Owned-base rows",           icon = ICON.base },
            { id = "baseSummary", name = "Bases-held counts (in header)",               icon = ICON.base },
            { id = "scoreBoard",  name = "Team resources + win projection",     icon = ICON.flagA },
        }, CommonTimers()),
    },
    av = {
        name = "Alterac Valley",
        timers = Join({
            { id = "graveyard", name = "Graveyard capture countdown", icon = ICON.graveyard, duration = 300, editable = true },
            { id = "tower",     name = "Tower burn countdown",        icon = ICON.tower,     duration = 300, editable = true },
            { id = "bunker",    name = "Bunker burn countdown",       icon = ICON.bunker,    duration = 300, editable = true },
            { id = "avTaken",   name = "Captured/destroyed highlight (seconds)", icon = ICON.graveyard, duration = 10, editable = true },
            { id = "avStatus",  name = "Captured/destroyed rows", icon = ICON.graveyard },
            { id = "avBoss",    name = "Boss row stays after last combat (sec)",  icon = ICON.boss, duration = 60, editable = true },
            { id = "mine",      name = "Mine ownership rows",         icon = ICON.mine },
        }, CommonTimers()),
    },
    -- Everything below was measured in recorded Forever matches
    dsi = {
        name = "Darkspear Islands",
        bases = { "Shipwreck Cove", "Abandoned Tower", "Camp", "Ruins" },
        flagValue = { 75, 85, 100 },        -- by bases held; with 4 it has not been seen yet
        attacker = {                        -- icon of a "Contested" marker -> who is attacking
            [147] = "Alliance", [149] = "Horde", [152] = "Alliance", [154] = "Horde",
            [32] = "Alliance", [34] = "Horde", [218] = "Alliance", [219] = "Horde",
        },
        timers = Join({
            { id = "baseCapture", name = "Contested base capture countdown", icon = ICON.base, duration = 60, editable = true },
            { id = "baseTaken",   name = "Base captured highlight (seconds)", icon = ICON.base, duration = 10, editable = true },
            { id = "baseStatus",  name = "Owned-base rows",                  icon = ICON.base },
            { id = "baseSummary", name = "Bases-held counts (in header)",    icon = ICON.base },
            { id = "scoreBoard",  name = "Team score board",      icon = ICON.flagA },
            { id = "flagCarrier", name = "Flag carrier and flag value",      icon = ICON.flagA },
            { id = "flagRespawn", name = "Flag respawn after capture",       icon = ICON.flagH, duration = 20, editable = true },
        }, CommonTimers()),
    },
}
local ORDER = { "wsg", "ab", "av", "dsi" }

local NAME2ID = {}
for id, d in pairs(DEFS) do
    d.byId = {}
    for _, t in ipairs(d.timers) do d.byId[t.id] = t end
    NAME2ID[d.name] = id
end

------------------------------------------------------------
-- Saved variables
------------------------------------------------------------
local function InitDB()
    BGTimersDB = BGTimersDB or {}
    db = BGTimersDB
    if db.showMinimap == nil then db.showMinimap = true end
    if db.autoShow == nil then db.autoShow = true end
    if db.locked == nil then db.locked = false end
    if db.shown == nil then db.shown = true end
    if not db.soundV2 then db.sound = true; db.soundV2 = true end  -- sounds on by default
    if db.warn == nil then db.warn = true end
    db.alpha = db.alpha or 0.85
    db.log = db.log or {}
    db.history = db.history or {}
    db.sounds = db.sounds or {}
    db.layout = db.layout or "compact"
    db.scale = db.scale or 1
    db.fontSize = db.fontSize or 11
    db.texture = db.texture or 2
    -- 1.7.0 flat look: move the old default bar style to Flat, once
    if not db.flatSkin then db.flatSkin = true; if db.texture == 1 then db.texture = 2 end end
    if db.classic == nil then db.classic = false end
    if db.slim == nil then db.slim = true end
    if db.autoHide == nil then db.autoHide = true end
    if db.combatMini == nil then db.combatMini = false end
    db.theme = db.theme or 1
    if db.banner == nil then db.banner = true end
    if db.clickThrough == nil then db.clickThrough = false end
    db.minimapAngle = db.minimapAngle or 215
    db.frame = db.frame or { point = "CENTER", relPoint = "CENTER", x = 0, y = 0, w = 290, h = 260 }
    if db.mini == nil then db.mini = false end
    db.miniFrame = db.miniFrame or { w = 230, h = 300 }
    -- the mini window now shrinks to fit, so its saved height is only the maximum
    if not db.miniFit then db.miniFit = true; db.miniFrame.h = max(db.miniFrame.h, 300) end
    db.bgs = db.bgs or {}
    for _, id in ipairs(ORDER) do
        db.bgs[id] = db.bgs[id] or {}
        if db.bgs[id].enabled == nil then db.bgs[id].enabled = true end
        db.bgs[id].timers = db.bgs[id].timers or {}
    end
    -- Alterac Valley captures take 300 seconds: drop an old saved 240 so the new default applies
    if not db.avCap300 then
        db.avCap300 = true
        local av = db.bgs.av and db.bgs.av.timers
        for _, tid in ipairs({ "graveyard", "tower", "bunker" }) do
            if av and av[tid] and av[tid].duration == 240 then av[tid].duration = nil end
        end
    end
end

local function GetCfg(bg, tid)
    local c = db.bgs[bg].timers[tid]
    if not c then
        c = {}
        db.bgs[bg].timers[tid] = c
    end
    if c.enabled == nil then c.enabled = true end
    return c
end

local function GetDuration(bg, tid)
    local c = GetCfg(bg, tid)
    return c.duration or DEFS[bg].byId[tid].duration or 0
end

------------------------------------------------------------
-- Timer management
------------------------------------------------------------
local function AddTimer(tid, key, label, icon, duration, color, opts)
    if not curBG or not db.bgs[curBG].enabled then return end
    if not DEFS[curBG].byId[tid] then return end
    if not GetCfg(curBG, tid).enabled then return end
    local t = {
        key = key, label = label, icon = icon,
        start = GetTime(), duration = duration or GetDuration(curBG, tid),
        color = color or COLOR.neutral,
    }
    if opts then for k, v in pairs(opts) do t[k] = v end end
    timers[key] = t
end

local function ClearTimer(key)
    timers[key] = nil
end

-- Clears countdowns, notices and flag-carrier rows. It deliberately leaves the
-- match clock, score/summary rows and the owned/enemy-held status rows alone:
-- those only come back when something changes, so wiping them would lose them
-- for the rest of the match. Use a row's own x to remove one of those.
local function ClearAll()
    for key, t in pairs(timers) do
        if not t.static then timers[key] = nil end
    end
end

------------------------------------------------------------
-- Chat message parsing
------------------------------------------------------------
local function Capitalize(s)
    return s:sub(1, 1):upper() .. s:sub(2)
end

local AB_BASES = { "Farm", "Blacksmith", "Lumber Mill", "Gold Mine", "Stables" }

local AV_OBJ = {
    { "Stormpike Aid Station", "graveyard" }, { "Stormpike Graveyard", "graveyard" },
    { "Stonehearth Graveyard", "graveyard" }, { "Snowfall Graveyard", "graveyard" },
    { "Iceblood Graveyard", "graveyard" },    { "Frostwolf Graveyard", "graveyard" },
    { "Frostwolf Relief Hut", "graveyard" },
    { "Dun Baldar North Bunker", "bunker" },  { "Dun Baldar South Bunker", "bunker" },
    { "Icewing Bunker", "bunker" },           { "Stonehearth Bunker", "bunker" },
    { "Iceblood Tower", "tower" },            { "Tower Point", "tower" },
    { "East Frostwolf Tower", "tower" },      { "West Frostwolf Tower", "tower" },
    { "Irondeep Mine", "mine" },              { "Coldtooth Mine", "mine" },
}

local AV_BOSS = {
    ["Vanndar Stormpike"] = "Alliance",
    ["Captain Balinda Stonehearth"] = "Alliance",
    ["Drek'Thar"] = "Horde",
    ["Captain Galvangar"] = "Horde",
}

-- Fixed positions so rows never jump around inside their section
local BASE_ORDER, AV_ORDER = {}, {}
for i, b in ipairs(AB_BASES) do BASE_ORDER[b] = i end
for i, b in ipairs(DEFS.dsi.bases) do BASE_ORDER[b] = i end
for i, o in ipairs(AV_OBJ) do AV_ORDER[o[1]] = i end
local BOSS_ORDER = {
    ["Vanndar Stormpike"] = 1, ["Captain Balinda Stonehearth"] = 2,
    ["Drek'Thar"] = 3, ["Captain Galvangar"] = 4,
}

local function WhoActed(m, eventFaction)
    if eventFaction then return eventFaction end
    local a, h = m:find("alliance"), m:find("horde")
    if a and (not h or a < h) then return "Alliance" end
    if h then return "Horde" end
    return nil
end

-- Fallback sound ids tried (in order) if the chosen sound does not play
local SOUNDS = {
    capture = { 878, 8959 }, flag = { 3175, 8959 }, boss = { 8959 },
    warn = { 12867, 8960 }, attack = { 8959 }, captain = { 8960 },
}
-- Choosable alert sounds (Settings cycles through these)
local SOUND_PRESETS = {
    { "Quest list complete", 878 }, { "Level up", 888 }, { "Map ping", 3175 },
    { "Raid warning", 8959 }, { "Ready check", 8960 }, { "Alarm clock", 12867 },
}
local SOUND_DEFAULT = { capture = 1, flag = 3, boss = 4, captain = 5, warn = 6, attack = 4 }
local SOUND_KINDS = { "capture", "flag", "boss", "captain", "warn", "attack" }
local SOUND_LABEL = {
    capture = "Captured / destroyed", flag = "Flag picked up", boss = "General engaged", captain = "Captain engaged",
    warn = "10-second warning", attack = "Your objective attacked",
}

local function Alert(kind)
    if not db.sound then return end
    kind = kind or "capture"
    local pick = db.sounds and db.sounds[kind]
    if pick == nil then pick = SOUND_DEFAULT[kind] end
    if pick == 0 then return end
    local ids = {}
    if pick and SOUND_PRESETS[pick] then ids[1] = SOUND_PRESETS[pick][2] end
    for _, id in ipairs(SOUNDS[kind] or SOUNDS.capture) do ids[#ids + 1] = id end
    for _, id in ipairs(ids) do
        local ok, willPlay = pcall(PlaySound, id)
        if ok and willPlay then return end
    end
end

-- Briefly highlight a row after something happened to it
local function Flash(key, tid)
    local t = timers[key]
    if t and GetCfg(curBG, tid).enabled then
        t.flashUntil = GetTime() + GetDuration(curBG, tid)
    end
end

-- Captures that just ran out stay on screen for a moment, flashing the winner's color
local finished = {}       -- key -> { at, winner, label, icon, section, order }
local WIN_SHOW = 3

-- Flash a row in the winner's color
local function Won(key, who)
    local t = timers[key]
    if t and who then t.winAt, t.winner = GetTime(), who end
end

-- The single row for an object it is owned by `who`: a solid bar in that side's color
local function OwnedRow(tid, key, label, icon, who, section, order)
    local old = timers[key]
    local fought = finished[key] or (old and (old.fillUp or old.conflict))
    finished[key] = nil
    ClearTimer(key)
    AddTimer(tid, key, label, icon, 0, FC(who),
        { static = true, owner = who, text = who and who:upper() or "HELD", section = section, order = order })
    if fought then Won(key, who) end
end

-- Tell the user (once per message, max 6 per battleground) about a battleground message that
-- mentions something we track but that we could not interpret, so a missing timer can be fixed.
local function Unhandled(msg)
    if reported[msg] or reportedN >= 6 then return end
    reported[msg] = true
    reportedN = reportedN + 1
    print("|cff55ccffBG Timers:|r couldn't read this message (send it to Claude if a timer is missing): " .. msg)
end

-- Whichever faction the text names first ("The Alliance has assaulted ...")
local function FirstFaction(m)
    local a, h = m:find("alliance"), m:find("horde")
    if a and (not h or a < h) then return "Alliance" end
    if h then return "Horde" end
    return nil
end


------------------------------------------------------------
-- Alerts, match history, message log, scores
------------------------------------------------------------
local function Fmt(s)
    s = ceil(s)
    return string.format("%d:%02d", floor(s / 60), s % 60)
end

local function MySide()
    local f = UnitFactionGroup and UnitFactionGroup("player")
    if f == "Alliance" or f == "Horde" then return f end
    return nil
end

local function Col(who)
    if not who then return "?" end
    return string.format("|cff%s%s|r", Hex(FC(who)), who)
end

-- Record how/when we learned the match started (first source wins)
local function SetStart(src)
    if matchStart then return end
    matchStart = GetTime()
    startSrc = src
    if curBG == "ab" then abEst.Alliance, abEst.Horde, tallyOn, lastTally = 0, 0, true, matchStart end
end

-- Raw battleground messages, saved so /bgt log can show what the client really sends
local function LogLine(text)
    if not db then return end
    local L = db.log
    L[#L + 1] = text
    while #L > 400 do table.remove(L, 1) end
end
local function LogMsg(event, text, sender)
    local el = GetTime() - enteredAt
    LogLine(string.format("[%d:%02d] %s | %s | %s", floor(el / 60), floor(el % 60),
        (event:gsub("^CHAT_MSG_", "")), tostring(sender or ""), tostring(text)))
end

local X = {}      -- helpers for chat, tooltips, slim rows and the score board
X.msgAt = {}      -- Darkspear: base -> when a message last changed it (the map lags a moment behind)

-- The client can hide ("secret") text from addons; touching it raises an error
function X.Hidden(v)
    return (issecretvalue and issecretvalue(v)) and true or false
end

-- On-screen banner (+ sound and minimap pulse for attacks on us)
local function Notify(text, who, soundKind)
    if not db then return end
    local c = FC(who)
    if db.banner and UIErrorsFrame and UIErrorsFrame.AddMessage then
        UIErrorsFrame:AddMessage(text, c[1], c[2], c[3], 1, 4)
    end
    if soundKind then
        Alert(soundKind)
        attackUntil, attackText = GetTime() + 25, text
    end
end

local function CountCapture(who)
    if not who then return end
    if who == MySide() then stats.ours = stats.ours + 1 else stats.theirs = stats.theirs + 1 end
end

-- Save the finished match to the history
local function MatchEnded(winner, how)
    if matchOver or not curBG or not db then return end
    matchOver = true
    local now = GetTime()
    local dur = floor(matchStart and (now - matchStart) or (now - enteredAt))
    local me = MySide()
    local res = "unknown"
    if winner and me then res = (winner == me) and "win" or "loss" end
    db.history = db.history or {}
    db.history[#db.history + 1] = {
        bg = curBG, result = res, winner = winner, duration = dur, how = how,
        ours = stats.ours, theirs = stats.theirs, date = (time and time()) or 0,
    }
    while #db.history > 100 do table.remove(db.history, 1) end
    print(string.format("|cff55ccffBG Timers:|r %s - %s, %s (/bgt history)", DEFS[curBG].name,
        res == "win" and "Victory" or (res == "loss" and "Defeat" or "match ended"), Fmt(dur)))
end

-- Team scores come from the game's score display: classic "world states" and/or UI widgets.
local WIDGET_GETTERS = {
    "GetIconAndTextWidgetVisualizationInfo", "GetDoubleStatusBarWidgetVisualizationInfo",
    "GetTextWithStateWidgetVisualizationInfo", "GetStatusBarWidgetVisualizationInfo",
    "GetCaptureBarWidgetVisualizationInfo", "GetTextureAndTextRowVisualizationInfo",
}
local function CollectStrings()
    local S = {}
    if GetNumWorldStateUI and GetWorldStateUIInfo then
        for i = 1, (GetNumWorldStateUI() or 0) do
            local r = { pcall(GetWorldStateUIInfo, i) }
            if r[1] then
                local parts = {}
                for k = 2, #r do
                    if type(r[k]) == "string" and r[k] ~= "" then parts[#parts + 1] = r[k] end
                end
                if #parts > 0 then S[#S + 1] = table.concat(parts, " ") end
            end
        end
    end
    local W = C_UIWidgetManager
    if W and W.GetAllWidgetsBySetID then
        for _, setGetter in ipairs({ "GetTopCenterWidgetSetID", "GetBelowMinimapWidgetSetID" }) do
            local getSet = W[setGetter]
            local ok, setID = false, nil
            if getSet then ok, setID = pcall(getSet) end
            local ok2, widgets = false, nil
            if ok and setID then ok2, widgets = pcall(W.GetAllWidgetsBySetID, setID) end
            if ok2 and type(widgets) == "table" then
                for _, w in ipairs(widgets) do
                    local id = (type(w) == "table") and w.widgetID or w
                    for _, getter in ipairs(WIDGET_GETTERS) do
                        local fn = W[getter]
                        if fn then
                            local ok3, info = pcall(fn, id)
                            if ok3 and type(info) == "table" then
                                local keys = {}
                                for k, v in pairs(info) do
                                    if type(v) == "string" and v ~= "" then keys[#keys + 1] = k end
                                end
                                table.sort(keys)
                                local parts = {}
                                for _, k in ipairs(keys) do parts[#parts + 1] = info[k] end
                                if #parts > 0 then S[#S + 1] = table.concat(parts, " ") end
                            end
                        end
                    end
                end
            end
        end
    end
    return S
end

-- Arathi Basin keeps the team scores in a two-sided status bar at the top of the screen.
-- Returns left value, right value, maximum (or nil when the bar is not there).
local function ReadScoreBar()
    local W = C_UIWidgetManager
    if not (W and W.GetTopCenterWidgetSetID and W.GetAllWidgetsBySetID and W.GetDoubleStatusBarWidgetVisualizationInfo) then return end
    local ok, setID = pcall(W.GetTopCenterWidgetSetID)
    if not ok or not setID then return end
    local ok2, widgets = pcall(W.GetAllWidgetsBySetID, setID)
    if not ok2 or type(widgets) ~= "table" then return end
    for _, w in ipairs(widgets) do
        local id = (type(w) == "table") and w.widgetID or w
        local ok3, info = pcall(W.GetDoubleStatusBarWidgetVisualizationInfo, id)
        if ok3 and type(info) == "table" and type(info.leftBarValue) == "number" and type(info.rightBarValue) == "number"
            and (info.leftBarMax or 0) > 0 then
            return info.leftBarValue, info.rightBarValue, info.leftBarMax
        end
    end
end

local function ParseScores(S)
    local res = { Alliance = {}, Horde = {} }
    local sides = { "Alliance", "Horde" }
    local nb, nr, nf = 0, 0, 0
    for _, str in ipairs(S) do
        local l = str:lower()
        local a, h = l:find("alliance"), l:find("horde")
        local function who(i)
            if a and not h then return "Alliance" elseif h and not a then return "Horde" end
            return sides[i]
        end
        for b, r, mx in str:gmatch("[Bb]ases:%s*(%d+)%s+[Rr]esources:%s*(%d+)%s*/%s*(%d+)") do
            nb = nb + 1
            local w = who(nb)
            if w then res[w].bases, res[w].res, res[w].max = tonumber(b), tonumber(r), tonumber(mx) end
        end
        for r in str:gmatch("[Rr]einforcements:%s*(%d+)") do
            nr = nr + 1
            local w = who(nr)
            if w then res[w].reinf = tonumber(r) end
        end
        if l:find("flag") then
            local c, m2 = str:match("(%d+)%s*/%s*(%d+)")
            if c then
                nf = nf + 1
                local w = who(nf)
                if w then res[w].flags, res[w].flagMax = tonumber(c), tonumber(m2) end
            end
        end
    end
    return res
end

-- Arathi Basin scoring (10 points every 12 / 9 / 6 / 3 seconds for 1-4 bases, 30 per second for 5)
local AB_WIN = 2000
local AB_RATE = { [0] = 0, 10 / 12, 10 / 9, 10 / 6, 10 / 3, 30 }

-- Bases each side is earning from. A base being captured still pays its previous owner.
local function CountBases()
    local c = { Alliance = 0, Horde = 0 }
    if curBG == "dsi" then      -- a contested base pays nobody here, and hidden rows still count
        for _, who in pairs(abOwner) do if c[who] then c[who] = c[who] + 1 end end
        return c
    end
    for key, t in pairs(timers) do
        if key:sub(1, 2) == "b:" and t.owner and c[t.owner] and not t.destroyed and (t.static or t.capturer) then
            c[t.owner] = c[t.owner] + 1
        end
    end
    return c
end

-- Add up points as time passes, from the start of the match (only when we saw it start)
local function TallyScores(now)
    local dt = now - lastTally
    lastTally = now
    if curBG ~= "ab" or not tallyOn or matchOver or dt <= 0 or dt > 5 then return end
    local c = CountBases()
    for _, side in ipairs({ "Alliance", "Horde" }) do
        abEst[side] = min(AB_WIN, abEst[side] + (AB_RATE[min(c[side], 5)] or 0) * dt)
    end
end

local function UpdateScores(now)
    local p = ParseScores(CollectStrings())
    if curBG == "ab" or curBG == "dsi" then
        local l, r, mx = ReadScoreBar()
        if l then
            -- left side is the Alliance (confirmed in Darkspear; in Arathi /bgt score flip swaps it)
            local a, h = l, r
            if db.barFlip and curBG == "ab" then a, h = r, l end
            p.Alliance.res, p.Alliance.max, p.Horde.res, p.Horde.max = a, mx, h, mx
            local c = CountBases()
            p.Alliance.bases, p.Horde.bases = c.Alliance, c.Horde
        end
    end
    for _, side in ipairs({ "Alliance", "Horde" }) do
        local si, ps = scoreInfo[side], p[side]
        if ps.res then
            si.bases, si.max = ps.bases, ps.max
            local h = si.hist
            if si.res ~= ps.res or #h == 0 or now - h[#h][1] >= 10 then
                h[#h + 1] = { now, ps.res }
            end
            si.res = ps.res
            while #h > 1 and now - h[1][1] > 90 do table.remove(h, 1) end
            si.eta = nil
            if #h > 1 and now - h[1][1] >= 15 and si.max then
                local rate = (si.res - h[1][2]) / (now - h[1][1])
                if rate > 0.0001 then si.eta = max(0, (si.max - si.res) / rate) end
            end
            if curBG == "ab" and ps.bases then
                -- real points, projected at the rate the bases held right now earn
                local rate = AB_RATE[min(ps.bases, 5)] or 0
                if rate > 0 then si.eta = max(0, (si.max - si.res) / rate) end
            end
            -- no time to win in Darkspear: flag captures make any projection unreliable
            if curBG == "dsi" then si.eta = nil end
        end
        if ps.reinf then
            si.reinf = ps.reinf
            si.reinfMax = max(si.reinfMax or 0, ps.reinf)
        end
        if ps.flags then
            si.flags = ps.flags
            if curBG == "wsg" then wsgScore[side] = ps.flags end
        end
    end
end

-- Second line of a detailed row
local function SubText(t)
    if t.capturer then
        return (t.owner and (Col(t.owner) .. " holds it") or "Unclaimed") .. "  >  " .. Col(t.capturer) .. " capturing"
            .. (t.approx and "  (timed from when noticed)" or "")
    elseif t.conflict then
        return "In conflict - attacker unknown"
    elseif t.destroyed then
        return "Destroyed"
    elseif t.static and t.owner then
        return "Held by " .. Col(t.owner)
    end
    return nil
end

------------------------------------------------------------
-- Reading the battleground map markers (late joins, missed messages)
------------------------------------------------------------
-- Newer clients list the battleground map's objectives as "area points of interest"
local function ReadAreaPOIs()
    local out = {}
    if not (C_Map and C_Map.GetBestMapForUnit and C_AreaPoiInfo and C_AreaPoiInfo.GetAreaPOIForMap) then return out end
    local ok, mapID = pcall(C_Map.GetBestMapForUnit, "player")
    if not ok or not mapID then return out end
    local ok2, ids = pcall(C_AreaPoiInfo.GetAreaPOIForMap, mapID)
    if not ok2 or type(ids) ~= "table" then return out end
    for _, id in ipairs(ids) do
        local ok3, info = pcall(C_AreaPoiInfo.GetAreaPOIInfo, mapID, id)
        if ok3 and type(info) == "table" and type(info.name) == "string" then
            out[#out + 1] = {
                i = id, name = info.name,
                desc = (type(info.description) == "string") and info.description or "",
                tex = info.textureIndex or info.atlasName,
            }
        end
    end
    return out
end

local function ReadLandmarks()
    local out = {}
    if GetNumMapLandmarks and GetMapLandmarkInfo then
        if SetMapToCurrentZone and not (WorldMapFrame and WorldMapFrame:IsShown()) then pcall(SetMapToCurrentZone) end
        local n = GetNumMapLandmarks() or 0
        for i = 1, n do
            local ok, name, desc, tex = pcall(GetMapLandmarkInfo, i)
            if ok and type(name) == "string" then
                out[#out + 1] = { i = i, name = name, desc = (type(desc) == "string") and desc or "", tex = tex }
            end
        end
    end
    if #out == 0 then out = ReadAreaPOIs() end
    return out
end

local function MatchObj(names, text)
    local l = text:lower()
    for _, o in ipairs(names) do
        if l:find(o:lower(), 1, true) then return o end
    end
end

-- state: "owned" / "contested" / "destroyed" (+ the faction it belongs to), or nil if unknown.
-- Uses words in the marker's name/description first, then what we learned an icon number means.
-- What the map icon numbers mean on the Forever client (seen in /bgt probe output).
-- For "In Conflict" objectives the icon names the side that is attacking.
local ICON_MEANING = {
    ["graveyard:4"]  = { "contested", "Alliance" }, ["graveyard:14"] = { "contested", "Horde" },
    ["graveyard:15"] = { "owned", "Alliance" },     ["graveyard:13"] = { "owned", "Horde" },
    ["bunker:12"]    = { "contested", "Horde" },
    ["tower:9"]      = { "contested", "Alliance" },
    ["mine:3"]       = { "owned", "Alliance" },     ["mine:2"]       = { "owned", "Horde" },
}

local function Classify(bgid, kind, lm)
    if bgid == "dsi" then
        local d = lm.desc:lower()
        if d == "neutral" then return "neutral" end
        if d == "contested" then return "contested", DEFS.dsi.attacker[lm.tex] end
    end
    local t =(lm.name .. " " .. lm.desc):lower()
    if t:find("destroyed") or t:find("burned") then return "destroyed", nil end
    local conflict = t:find("conflict") or t:find("contest") or t:find("attack")
        or t:find("assault") or t:find("captur")
    if t:find("alliance") or t:find("horde") then
        local who = FirstFaction(t)
        if conflict then return "contested", who end
        return "owned", who
    end
    local key = lm.tex and (kind .. ":" .. tostring(lm.tex))
    local L = db and db.learned and db.learned[bgid]
    local e = L and key and L[key]          -- confirmed by chat messages this client has seen
    if e then return e.state, e.owner end
    local d = bgid == "av" and key and ICON_MEANING[key]
    if d and (d[1] == "contested") == (conflict and true or false) then return d[1], d[2] end
    if conflict then return "contested", nil end
    return nil
end

-- A chat message just told us the true state of an objective; remember what its icon looks like.
local function Learn(obj, kind, state, owner)
    if not curBG then return end
    learnQ[#learnQ + 1] = { at = GetTime() + 2, bg = curBG, obj = obj, kind = kind, state = state, owner = owner }
end

local AV_NAMES, AV_TARGET, AB_TARGET = {}, {}, {}
for _, o in ipairs(AV_OBJ) do
    AV_NAMES[#AV_NAMES + 1] = o[1]
    AV_TARGET[o[1]] = { kind = o[2], key = "o:" .. o[1], section = KIND_SECTION[o[2]], order = AV_ORDER[o[1]], icon = ICON[o[2]] }
end
for _, b in ipairs(AB_BASES) do
    AB_TARGET[b] = { kind = "base", key = "b:" .. b, section = "bases", order = BASE_ORDER[b], icon = ICON.base }
end
DEFS.dsi.target = {}
for i, b in ipairs(DEFS.dsi.bases) do
    DEFS.dsi.target[b] = { kind = "base", key = "b:" .. b, section = "bases", order = i, icon = ICON.base }
end

local function SyncLandmarks()
    if curBG ~= "av" and curBG ~= "ab" and curBG ~= "dsi" then return end
    local names, targets = {}, (curBG == "av" and AV_TARGET) or (curBG == "dsi" and DEFS.dsi.target) or AB_TARGET
    for o in pairs(targets) do names[#names + 1] = o end
    local hits, nh = {}, 0
    for _, lm in ipairs(ReadLandmarks()) do
        local o = MatchObj(names, lm.name)
        if o and not hits[o] then hits[o] = lm; nh = nh + 1 end
    end
    if nh < 2 then return end      -- wrong map or nothing loaded yet

    -- teach: icon numbers confirmed by chat messages
    local now = GetTime()
    for i = #learnQ, 1, -1 do
        local q = learnQ[i]
        if q.bg ~= curBG then
            table.remove(learnQ, i)
        elseif now >= q.at then
            table.remove(learnQ, i)
            local lm = hits[q.obj]
            if lm and lm.tex and q.state then
                db.learned = db.learned or {}
                db.learned[q.bg] = db.learned[q.bg] or {}
                db.learned[q.bg][q.kind .. ":" .. tostring(lm.tex)] = { state = q.state, owner = q.owner }
            end
        end
    end

    -- apply: fix anything the chat messages did not tell us
    for obj, at in pairs(X.msgAt) do
        if now - at < 2 then hits[obj] = nil end    -- the marker may not have caught up yet
    end
    for obj, lm in pairs(hits) do
        local tg = targets[obj]
        local state, who = Classify(curBG, tg.kind, lm)
        local row = timers[tg.key]
        local prevState = seenState[obj]
        if state then seenState[obj] = state end
        if state == "destroyed" then
            if curBG == "av" and not (row and row.destroyed) then
                AddTimer("avStatus", tg.key, obj, tg.icon, 0, COLOR.destroyed,
                    { static = true, destroyed = true, text = "DESTROYED", section = tg.section, order = tg.order })
            end
        elseif state == "owned" and who then
            local replace = (not row)
                or (row.static and not row.destroyed and row.owner ~= who)
                or row.conflict
                or (row.fillUp and row.capturer == who)
            if replace then
                if curBG == "av" then
                    avOwner[obj] = who
                    OwnedRow("avStatus", tg.key, obj, tg.icon, who, tg.section, tg.order)
                else
                    abOwner[obj] = who
                    OwnedRow("baseStatus", tg.key, obj, tg.icon, who, tg.section, tg.order)
                end
            end
        elseif state == "contested" then
            -- a real countdown from a chat message is better than anything we can guess
            local keep = row and (row.destroyed or (row.fillUp and not row.conflict))
            if not keep then
                local owner
                if row and (row.static or row.conflict) then
                    owner = row.owner
                elseif not row and curBG == "av" then
                    if tg.kind == "bunker" then owner = "Alliance" elseif tg.kind == "tower" then owner = "Horde" end
                end
                local attacker = who or (owner and ((owner == "Alliance") and "Horde" or "Alliance")) or nil
                if attacker == owner then owner = nil end
                local tid = (curBG == "av") and tg.kind or "baseCapture"
                local verb = (curBG == "av" and (tg.kind == "bunker" or tg.kind == "tower")) and " attacking" or " capturing"
                local label = obj .. (attacker and (" - " .. attacker .. verb) or " - in conflict")
                if curBG ~= "av" then abOwner[obj] = nil end
                -- it was not in conflict a moment ago and we were here to see it begin
                local began = prevState ~= nil and prevState ~= "contested" and prevState ~= "destroyed"
                if began then
                    AddTimer(tid, tg.key, label, tg.icon, nil, FC(attacker),
                        { section = tg.section, order = tg.order, owner = owner, capturer = attacker,
                          fillUp = true, approx = true })
                elseif not (row and row.conflict and row.capturer == attacker and row.owner == owner) then
                    AddTimer(tid, tg.key, label, tg.icon, 0, FC(attacker),
                        { up = true, conflict = true, text = "IN CONFLICT", owner = owner, capturer = attacker,
                          section = tg.section, order = tg.order })
                end
            end
        end
    end
end

-- "2 minutes", "30 seconds", "1 minute and 30 seconds" -> total seconds (nil if none found)
local NUMWORD = { a = 1, one = 1, two = 2, three = 3, four = 4, five = 5 }
local function ParseSeconds(m)
    local function words(w, u) if NUMWORD[w] then return NUMWORD[w] .. " " .. u end end
    m = m:gsub("%f[%a](%a+)%s+(minutes?)", words):gsub("%f[%a](%a+)%s+(seconds?)", words)
    local total, found = 0, false
    for n, unit in m:gmatch("(%d+)%s*(%a+)") do
        local u = unit:sub(1, 3)
        if u == "min" then
            total, found = total + tonumber(n) * 60, true
        elseif u == "sec" then
            total, found = total + tonumber(n), true
        end
    end
    return found and total or nil
end

-- Alterac Valley bosses. Two levels:
--   "alerted"  a yell only (could be a reset or other chatter): dim row, no sound
--   "engaged"  fighting was seen (a unit we can look at): flash and sound
-- Boss rows are colored by the boss's own side.
local AV_GENERAL = { ["Vanndar Stormpike"] = true, ["Drek'Thar"] = true }

local function BossActivity(name, hp)
    local now = GetTime()
    local last = bossLive[name]
    bossLive[name] = now
    local key = "boss:" .. name
    local stay = GetDuration("av", "avBoss")
    local t = timers[key]
    if t and t.engaged then                   -- same fight, already announced
        t.expireAt = now + stay
        if hp then t.hp, t.hpAt = hp, now end
        return
    end
    if last and now - last < 30 then return end   -- row was cleared by hand during this fight
    ClearTimer(key)
    local general = AV_GENERAL[name]
    AddTimer("avBoss", key, name .. " engaged", ICON.boss, 0, FC(AV_BOSS[name]), {
        up = true, engaged = true, owner = AV_BOSS[name], section = "bosses", order = BOSS_ORDER[name],
        expireAt = now + stay, flashUntil = now + (general and 15 or 4), hp = hp, hpAt = hp and now,
    })
    if timers[key] then
        LogLine("--- boss engaged: " .. name)
        Alert(general and "boss" or "captain")
    end
end

local function BossYelled(name)
    local now = GetTime()
    bossYellAt[name] = now
    local key = "boss:" .. name
    local stay = GetDuration("av", "avBoss")
    local t = timers[key]
    if t then                                  -- every yell keeps an existing row alive
        t.expireAt = now + stay
        return
    end
    AddTimer("avBoss", key, name .. " alerted", ICON.boss, 0, FC(AV_BOSS[name]), {
        up = true, dim = true, owner = AV_BOSS[name], section = "bosses", order = BOSS_ORDER[name],
        expireAt = now + stay,
    })
end

-- Looking at the boss: our own target, nameplates, and what raid members are targeting.
-- UNVERIFIED on the real client: it may hide these values ("secret"), in which case
-- nothing is detected this way. Every read is protected for that reason.
local SIGHT_UNITS = { "target", "focus", "mouseover" }
for i = 1, 40 do SIGHT_UNITS[#SIGHT_UNITS + 1] = "raid" .. i .. "target" end
for i = 1, 40 do SIGHT_UNITS[#SIGHT_UNITS + 1] = "nameplate" .. i end

local function Readable(fn, unit)
    if not fn then return nil end
    local ok, v = pcall(fn, unit)
    if not ok or (issecretvalue and issecretvalue(v)) then return nil end
    return v
end

local function BossName(unit)
    local n = Readable(UnitName, unit)
    return (type(n) == "string" and AV_BOSS[n]) and n or nil
end

local function ScanBosses()
    local done = {}
    for _, unit in ipairs(SIGHT_UNITS) do
        local name = BossName(unit)
        if name and not done[name] then
            if Readable(UnitIsDead, unit) == true then
                done[name] = true
                ClearTimer("boss:" .. name)
            elseif Readable(UnitAffectingCombat, unit) == true then
                done[name] = true
                local cur, top = Readable(UnitHealth, unit), Readable(UnitHealthMax, unit)
                local hp
                if type(cur) == "number" and type(top) == "number" and top > 0 then
                    hp = ceil(cur / top * 100)
                end
                BossActivity(name, hp)
            end
        end
    end
end

-- /bgt boss: what the client lets us read about the current target
local function BossProbe()
    local function show(label, fn)
        if not fn then return label .. "=missing" end
        local ok, v = pcall(fn, "target")
        if not ok then return label .. "=error" end
        if issecretvalue and issecretvalue(v) then return label .. "=hidden" end
        return label .. "=" .. tostring(v)
    end
    return table.concat({ show("name", UnitName), show("combat", UnitAffectingCombat),
        show("health", UnitHealth), show("max", UnitHealthMax), show("dead", UnitIsDead) }, "  ")
end

local function OnBGMessage(msg, eventFaction, sender)
    if not msg then return end
    -- The start countdown arrives right as you zone in, sometimes before the zone
    -- change event has told us which battleground this is, so look it up now.
    if not curBG and db then DetectBG() end
    if not curBG then return end
    if sender and curBG ~= "av" then return end   -- NPC yells only matter in Alterac Valley
    msg = msg:gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", "")
    local m = msg:lower()

    -- "The Alliance wins!" etc: record the result
    if not matchOver and (m:find(" wins") or m:find("victorious")) then
        local wf = FirstFaction(m)
        if wf then MatchEnded(wf, "announcement") end
    end

    -- Battle start countdown (all BGs)
    if m:find("begins? in") or m:find("starts? in") then
        local n = ParseSeconds(m)
        if n then
            dismissed.matchTime = nil
            matchStart, startSrc = nil, "none"
            AddTimer("battleStart", "battleStart", "Battle starts", ICON.clock, n, COLOR.clock,
                { section = "match", order = 1 })
        else
            Unhandled(msg)
        end
        return
    end
    if m:find("has begun") or m:find("has started") or m:find("let the battle") then
        ClearTimer("battleStart")
        prepSeen = false
        SetStart("battle-begun message")
        return
    end

    ----------------------------------------------------------
    if curBG == "wsg" then
        local flag
        if m:find("alliance flag") then flag = "Alliance"
        elseif m:find("horde flag") then flag = "Horde" end
        if not flag then return end
        local icon = (flag == "Alliance") and ICON.flagA or ICON.flagH
        local carrierSide = (flag == "Alliance") and "Horde" or "Alliance"
        local who = msg:match(" by ([^!%.]+)")
        -- one row per flag, replaced as it goes carried -> dropped -> respawning
        local key = "flag:" .. flag
        local opts = { section = "flags", order = (flag == "Alliance") and 1 or 2 }

        if m:find("dropped") then
            ClearTimer(key)
            AddTimer("flagReturn", key,
                flag .. " flag dropped" .. (who and (" (" .. who .. ")") or ""), icon, nil,
                FC(carrierSide), opts)
        elseif m:find("picked up") then
            ClearTimer(key)
            opts.up = true
            AddTimer("flagCarrier", key,
                (who or "Someone") .. " (" .. carrierSide .. ") has " .. flag .. " flag", icon, 0,
                FC(carrierSide), opts)
            Alert("flag")
        elseif m:find("returned") then
            ClearTimer(key)
        elseif m:find("captured") then
            ClearTimer(key)
            wsgScore[carrierSide] = wsgScore[carrierSide] + 1
            dismissed.score = nil
            AddTimer("flagRespawn", key, flag .. " flag respawns", icon, nil, FC(flag), opts)
            Alert("capture")
            CountCapture(carrierSide)
            Notify(carrierSide .. " captured the " .. flag .. " flag!", carrierSide)
        end

    ----------------------------------------------------------
    elseif curBG == "ab" or curBG == "dsi" then
        local dsi = curBG == "dsi"
        -- Darkspear flag messages first: they carry a player's name, which could contain a base name
        if dsi and (m:find("the flag") or m:find("flag has")) then
            local key = "flag:darkspear"
            local icon = (eventFaction == "Horde") and ICON.flagH or ICON.flagA
            local carrier = msg:match("^(.-) has taken the flag")
            if carrier then
                ClearTimer(key)
                AddTimer("flagCarrier", key, "Flag: " .. carrier, icon, 0, FC(eventFaction),
                    { up = true, flagSide = eventFaction, section = "flags", order = 1 })
                Alert("flag")
            elseif m:find("dropped") then
                ClearTimer(key)
                -- counts up from the drop; one unclaimed drop reset after ~11s, too few to show a countdown
                AddTimer("flagCarrier", key, "Darkspear Flag", icon, 0, FC(eventFaction),
                    { up = true, dropped = true, text = "DROPPED", section = "flags", order = 1 })
            elseif m:find("has captured the flag") then
                ClearTimer(key)
                AddTimer("flagRespawn", key, "Flag respawns", icon, nil, COLOR.neutral,
                    { soon = true, section = "flags", order = 1 })
                Alert("capture")
                CountCapture(eventFaction)
                Notify((eventFaction or "Someone") .. " captured the Darkspear Flag!", eventFaction)
            elseif m:find("reset") then
                ClearTimer(key)
            else
                Unhandled(msg)
            end
            return
        end

        local base
        for _, b in ipairs(dsi and DEFS.dsi.bases or AB_BASES) do
            local find = b:lower()
            if dsi then find = "the " .. find .. "!" end
            if m:find(find, 1, true) then base = b; break end
        end
        if not base then return end
        if dsi then X.msgAt[base] = GetTime() end
        local who = WhoActed(m, eventFaction)
        local key = "b:" .. base
        local order = BASE_ORDER[base]

        if m:find("has taken") or m:find("captured the") or m:find("was taken") then
            -- fully captured: solid bar in the new owner's color
            abOwner[base] = who
            OwnedRow("baseStatus", key, base, ICON.base, who, "bases", order)
            Learn(base, "base", "owned", who)
            Flash(key, "baseTaken")
            Alert("capture")
            CountCapture(who)
            Notify(base .. " captured by " .. tostring(who), who)
        elseif m:find("defended") then
            abOwner[base] = who
            OwnedRow("baseStatus", key, base, ICON.base, who, "bases", order)
            Learn(base, "base", "owned", who)
            Flash(key, "baseTaken")
        elseif m:find("assault") or m:find("claim") or m:find("control it") then
            -- contested: capturer's color fills up over the current owner's color
            local dur
            local n, unit = m:match("in (%d+) (%a+)")
            n = tonumber(n)
            if n then dur = unit:find("^min") and n * 60 or n end
            local prev = abOwner[base]
            if prev == who then prev = nil end
            if prev and prev == MySide() and who then
                Notify(base .. " is under attack by the " .. who .. "!", who, "attack")
            end
            abOwner[base] = nil
            ClearTimer(key)
            Learn(base, "base", "contested", who)
            AddTimer("baseCapture", key,
                base .. (who and (" - " .. who .. " capturing") or " - contested"),
                ICON.base, dur, FC(who),
                { section = "bases", order = order, owner = prev, capturer = who, fillUp = true })
        else
            Unhandled(msg)
        end

    ----------------------------------------------------------
    elseif curBG == "av" then
        -- Boss yells (unconfirmed until the boss is seen fighting)
        if sender then
            local trusted = sender:lower():find("herald", 1, true) ~= nil   -- the AV announcer
            for name in pairs(AV_BOSS) do
                if sender:find(name, 1, true) then
                    BossYelled(name)
                    trusted = true      -- bosses' own lines are still read below, just in case
                    break
                end
            end
            if not trusted then return end   -- some other NPC; nothing to track
        end

        local obj, kind
        for _, o in ipairs(AV_OBJ) do
            if m:find(o[1]:lower(), 1, true) then obj, kind = o[1], o[2]; break end
        end
        if not obj then
            local n = msg:match("^(.-) is under attack")
            if n then
                obj = (n:gsub("^[Tt]he ", ""))
                if m:find("will capture") then kind = "graveyard"
                elseif n:lower():find("bunker") then kind = "bunker"
                else kind = "tower" end
            end
        end
        if not obj then return end

        local icon = ICON[kind]
        local underAttack = m:find("under attack") and true or false
        local assaulted = (not underAttack) and m:find("assault") and true or false
        local w
        if underAttack then w = m:match("the (%a+) will") else w = m:match("by the (%a+)") end
        local who = w and Capitalize(w) or ((assaulted and FirstFaction(m)) or WhoActed(m, eventFaction))
        if who ~= "Alliance" and who ~= "Horde" then who = WhoActed(m, eventFaction) end

        -- one row per object, in its own section, replaced as its state changes
        local key = "o:" .. obj
        local section, order = KIND_SECTION[kind], AV_ORDER[obj] or 99

        if underAttack or assaulted then
            -- the defender is the current owner: tracked for graveyards, the other side for towers/bunkers
            local prev
            if kind == "graveyard" then
                prev = avOwner[obj]
                if prev == who then prev = nil end
            elseif who then
                prev = (who == "Alliance") and "Horde" or "Alliance"
            end
            if prev and prev == MySide() and who and who ~= prev then
                Notify(obj .. " is under attack by the " .. who .. "!", who, "attack")
            end
            local verb = (kind == "graveyard") and " capturing" or " attacking"
            ClearTimer(key)
            Learn(obj, kind, "contested", who)
            AddTimer(kind, key, obj .. (who and (" - " .. who .. verb) or ""), icon, nil, FC(who),
                { section = section, order = order, owner = prev, capturer = who, fillUp = true })
        elseif m:find("destroyed") or m:find("burned") then
            ClearTimer(key)
            Learn(obj, kind, "destroyed", nil)
            AddTimer("avStatus", key, obj, icon, 0, COLOR.destroyed,
                { static = true, destroyed = true, text = "DESTROYED", section = section, order = order })
            finished[key] = nil
            Won(key, who)
            Flash(key, "avTaken")
            Alert("capture")
            CountCapture(who)
            Notify(obj .. " destroyed" .. (who and (" by the " .. who) or ""), who)
        elseif m:find("was taken") or m:find("has taken") or m:find("captured") then
            avOwner[obj] = who
            OwnedRow("avStatus", key, obj, icon, who, section, order)
            Learn(obj, kind, "owned", who)
            Flash(key, "avTaken")
            Alert("capture")
            CountCapture(who)
            Notify(obj .. " captured by " .. tostring(who), who)
        elseif m:find("defended") then
            avOwner[obj] = who
            OwnedRow("avStatus", key, obj, icon, who, section, order)
            Learn(obj, kind, "owned", who)
            Flash(key, "avTaken")
        else
            Unhandled(msg)
        end
    end
end

------------------------------------------------------------
-- Display list
------------------------------------------------------------
-- Runs every 0.1s whether or not the window is shown: expires finished timers and
-- plays the 10-second warning. (Drawing is separate, see the driver frame below.)
-- Seconds left on the player's "Preparation" buff (the battleground start countdown), or nil
local function PreparationLeft()
    if not UnitAura then return nil end
    for i = 1, 40 do
        local name, _, _, _, _, expires = UnitAura("player", i, "HELPFUL")
        if not name then return nil end
        if name == "Preparation" and expires and expires > 0 then return expires - GetTime() end
    end
    return nil
end

local nextBossScan = 0
local function Tick()
    local now = GetTime()

    if curBG == "av" and now >= nextBossScan and db.bgs.av.enabled then
        nextBossScan = now + 0.5
        ScanBosses()
    end

    -- Second source for the start time: the game's own Preparation buff. Works even if you
    -- zoned in after the countdown messages were announced.
    if curBG and not matchStart and now - lastScan >= 1 and db.bgs[curBG].enabled then
        lastScan = now
        local left = PreparationLeft()
        if left and left > 0 then
            prepSeen = true
            local t = timers.battleStart
            local cur = t and (t.start + t.duration - now)
            if not cur or math.abs(cur - left) > 2 then
                dismissed.matchTime = nil
                AddTimer("battleStart", "battleStart", "Battle starts", ICON.clock, left, COLOR.clock,
                    { section = "match", order = 1 })
            end
        elseif prepSeen then            -- buff gone: the gates are open
            prepSeen = false
            SetStart("Preparation buff ended")
            timers.battleStart = nil
        end
    end

    if curBG and curBG ~= "wsg" and now >= nextSync and db.bgs[curBG].enabled then
        nextSync = now + 3
        SyncLandmarks()
    end

    TallyScores(now)
    if curBG and now >= nextScore then
        nextScore = now + 2
        UpdateScores(now)
        if not matchOver and GetBattlefieldWinner then
            local ok, w = pcall(GetBattlefieldWinner)
            if ok and (w == 0 or w == 1) then MatchEnded(w == 1 and "Alliance" or "Horde", "game result") end
        end
    end

    for key, f in pairs(finished) do
        if timers[key] or now - f.at >= WIN_SHOW then finished[key] = nil end
    end

    for key, t in pairs(timers) do
        if t.expireAt and now > t.expireAt then
            timers[key] = nil
        elseif not t.static and not t.up then
            local rem = t.start + t.duration - now
            if rem <= 0 then
                if key == "battleStart" then SetStart("countdown ended"); prepSeen = false end
                if t.fillUp and t.capturer then
                    finished[key] = { at = now, winner = t.capturer, label = t.label, icon = t.icon,
                        section = t.section, order = t.order }
                end
                if t.soon then      -- the Darkspear Flag takes 20-25s: wait for the reset message
                    t.static, t.text, t.expireAt = true, "ANY MOMENT", now + 15
                else
                    timers[key] = nil
                end
            elseif db.warn and rem <= 10 and not t.warned and not t.dim and t.duration > 15 then
                t.warned = true
                Alert("warn")
            end
        end
    end
end

-- Builds the flat, ordered list the window draws: section headers followed by their rows.
local function BuildList()
    local entries, now = {}, GetTime()
    local scoreNote

    for key, t in pairs(timers) do
        local e = {
            key = key, label = t.label, icon = t.icon, color = t.color,
            section = t.section or "match", order = t.order or 50,
            owner = t.owner, capturer = t.capturer, destroyed = t.destroyed, dim = t.dim,
            flash = (t.flashUntil and t.flashUntil > now) and true or false,
            sub = SubText(t),
            flashUntil = t.flashUntil, winAt = t.winAt, winner = t.winner,
            started = t.start, approx = t.approx,
        }
        if t.flagSide then      -- what a capture is worth right now; blank when not yet measured
            local value = DEFS.dsi.flagValue[CountBases()[t.flagSide]]
            local si = scoreInfo[t.flagSide]
            if value then
                e.note = (si.res and si.max and si.res + value >= si.max)
                    and "|cffffe033next capture wins|r" or ("worth " .. value)
            end
        end
        if t.dropped then e.note = "|cffffffffDROPPED|r" end     -- status word in both views
        if t.static then
            e.static, e.text, e.rem, e.dur = true, t.text, 0, 1
            entries[#entries + 1] = e
        elseif t.up then
            e.up, e.rem, e.dur = true, now - t.start, 1
            e.conflict, e.text = t.conflict, t.text
            e.engaged = t.engaged
            -- health only while someone can still see the boss (test rows have no hpAt)
            if not t.hpAt or now - t.hpAt < 3 then e.hp = t.hp end
            entries[#entries + 1] = e
        else
            local rem = t.start + t.duration - now
            if rem > 0 then   -- expiry and warning sounds are handled by Tick()
                e.rem, e.dur, e.fillUp = rem, t.duration, t.fillUp and true or false
                entries[#entries + 1] = e
            end
        end
    end

    for key, f in pairs(finished) do
        local age = now - f.at
        if not timers[key] and age < WIN_SHOW then
            entries[#entries + 1] = {
                key = key, label = f.label, icon = f.icon, color = FC(f.winner), section = f.section or "match",
                order = f.order or 50, done = true, winAt = f.at, winner = f.winner, rem = 0, dur = 1,
                fade = min(1, (WIN_SHOW - age) / 1.5),
            }
        end
    end

    if curBG and db.bgs[curBG].enabled then
        if curBG == "wsg" and not dismissed.score and GetCfg("wsg", "score").enabled then
            local a, h = wsgScore.Alliance, wsgScore.Horde
            if a + h > 0 then
                entries[#entries + 1] = {
                    key = "score", virtual = true, static = true, label = "Flag captures",
                    icon = ICON.flagA, color = COLOR.panel, rem = 0, dur = 1, section = "match", order = 0,
                    caps = { a, h },
                    text = string.format("|cff%sAlliance %d|r   |cff%sHorde %d|r",
                        Hex(COLOR.Alliance), a, Hex(COLOR.Horde), h),
                }
            end
        end

        if (curBG == "ab" or curBG == "dsi") and GetCfg(curBG, "scoreBoard").enabled then
            local real = scoreInfo.Alliance.res ~= nil and scoreInfo.Horde.res ~= nil   -- the game gave us real scores
            local counts = CountBases()
            local bestSide, bestEta
            if real or (curBG == "ab" and (tallyOn or (counts.Alliance + counts.Horde) > 0)) then
                for _, side in ipairs({ "Alliance", "Horde" }) do
                    local key = "score:" .. side
                    if not dismissed[key] then
                        local si, n = scoreInfo[side], counts[side]
                        local rate = AB_RATE[min(n, 5)] or 0
                        local label, text, frac, sub, eta
                        if real and si.res and si.max and si.max > 0 then
                            eta = si.eta
                            label = side .. (si.bases and (" - " .. si.bases .. " bases") or "")
                            text = string.format("%d/%d%s", si.res, si.max, eta and ("  " .. Fmt(eta)) or "")
                            frac = min(1, si.res / si.max)
                        elseif tallyOn then
                            local res = abEst[side]
                            eta = (rate > 0) and max(0, (AB_WIN - res) / rate) or nil
                            label = string.format("%s - %d bases", side, n)
                            text = string.format("~%d/%d%s", floor(res), AB_WIN, eta and ("  " .. Fmt(eta)) or "")
                            frac = min(1, res / AB_WIN)
                            sub = "Estimated from the bases held since the match began"
                        else
                            label = string.format("%s - %d bases", side, n)
                            text = string.format("%.1f/s", rate)
                            frac = n / 5
                            sub = "Score unknown (joined late) - /bgt score <alliance> <horde> sets it"
                        end
                        entries[#entries + 1] = {
                            key = key, virtual = true, progress = true, frac = frac, label = label,
                            icon = (side == "Alliance") and ICON.flagA or ICON.flagH, color = FC(side),
                            rem = 0, dur = 1, section = "score", order = (side == "Alliance") and 1 or 2,
                            text = text, sub = sub, side = side, approx = not real,
                            score = (real and si.res) or (tallyOn and floor(abEst[side])) or nil,
                            max = (real and si.max) or AB_WIN, bases = (real and si.bases) or n, eta = eta,
                        }
                        if eta and (not bestEta or eta < bestEta) then bestSide, bestEta = side, eta end
                    end
                end
            end
            if bestSide then
                scoreNote = Col(bestSide) .. " wins in " .. (real and "" or "~") .. Fmt(bestEta)
            end
        end

        local rt = (GetBattlefieldInstanceRunTime and GetBattlefieldInstanceRunTime() or 0) / 1000
        -- prefer the start we saw ourselves; otherwise the game's own run-time counter
        local elapsed = matchStart and (now - matchStart) or (rt > 0 and rt or (now - enteredAt))
        if elapsed and elapsed > 0 then
            if not dismissed.matchTime and GetCfg(curBG, "matchTime").enabled then
                entries[#entries + 1] = {
                    key = "matchTime", virtual = true, up = true, dim = true, label = "Match time",
                    icon = ICON.clock2, color = COLOR.clock, rem = elapsed, dur = 1, section = "match", order = 2,
                }
            end
            local lc = GetCfg(curBG, "timeLimit")
            local lim = GetDuration(curBG, "timeLimit")
            if lc.enabled and lim > 0 and not dismissed.timeLimit then
                local rem = lim - elapsed
                if rem > 0 then
                    entries[#entries + 1] = {
                        key = "timeLimit", virtual = true, label = "Time left (match limit)",
                        icon = ICON.limit, color = COLOR.limit, rem = rem, dur = lim, section = "match", order = 3,
                    }
                end
            end
        end
    end

    -- group by section, in a fixed order, with a header above each non-empty section
    local by = {}
    for _, e in ipairs(entries) do
        local g = by[e.section]
        if not g then g = {}; by[e.section] = g end
        g[#g + 1] = e
    end

    local result, seen = {}, {}
    local function add(sid)
        local g = by[sid]
        if not g or seen[sid] then return end
        seen[sid] = true
        table.sort(g, function(a, b)
            if a.order ~= b.order then return a.order < b.order end
            return tostring(a.label) < tostring(b.label)
        end)
        local counts, chips
        if sid == "score" then counts = scoreNote end
        if sid == "graveyards" or sid == "bunkers" or sid == "towers" or sid == "mines"
           or (sid == "bases" and GetCfg((curBG == "dsi") and "dsi" or "ab", "baseSummary").enabled) then
            local c = { Alliance = 0, Horde = 0, lost = 0 }
            for _, e in ipairs(g) do
                if e.static and e.destroyed then c.lost = c.lost + 1
                elseif e.static and c[e.owner] then c[e.owner] = c[e.owner] + 1 end
            end
            if c.Alliance + c.Horde + c.lost > 0 then chips = c end
        end
        result[#result + 1] = { header = true, key = "hdr:" .. sid, title = SECTION_TITLE[sid] or sid,
            counts = counts, chips = chips }
        for _, e in ipairs(g) do result[#result + 1] = e end
    end
    for _, sid in ipairs(SECTION_ORDER[curBG or "any"]) do add(sid) end
    for sid in pairs(by) do add(sid) end   -- any section not listed above
    return result
end

------------------------------------------------------------
-- Mini view: the same entries, one line each, no section headers
------------------------------------------------------------
local BOSS_SHORT = {
    ["Vanndar Stormpike"] = "Vanndar", ["Drek'Thar"] = "Drek'Thar",
    ["Captain Balinda Stonehearth"] = "Balinda", ["Captain Galvangar"] = "Galvangar",
}
local OWNER_WORD = { ALLIANCE = "Alliance", HORDE = "Horde", DESTROYED = "destroyed", HELD = "held" }

local function ShortName(s)
    s = s:gsub("^East Frostwolf Tower", "Frostwolf E Tower"):gsub("^West Frostwolf Tower", "Frostwolf W Tower")
    s = s:gsub("Dun Baldar North", "DB N"):gsub("Dun Baldar South", "DB S")
    s = s:gsub("Graveyard", "GY"):gsub("Aid Station", "Aid"):gsub("Relief Hut", "Hut")
    return s
end

-- What a row says: its name, a quieter status word (or nil), and a timer text override
local function Words(e, mini)
    local boss = e.key:match("^boss:(.+)$")
    if boss then return BOSS_SHORT[boss] or boss, e.engaged and "engaged" or "alerted" end
    if e.section == "score" or e.key == "score" then return e.label end
    local name, status, timeText = e.label, nil, nil
    local base, side, verb = name:match("^(.-) %- (%a+) (%a+ing)$")
    if base then
        name, status = base, side .. " " .. verb
    else
        base = name:match("^(.-) %- in conflict$") or name:match("^(.-) %- contested$")
        if base then name, status = base, "in conflict" end
    end
    if e.static and OWNER_WORD[e.text] then status, timeText = OWNER_WORD[e.text], "" end
    if e.conflict then status, timeText = "in conflict", "" end
    if e.done then status = "done" end
    -- the mini view keeps countdown rows to the name alone
    if mini and not (e.static or e.conflict or e.done) then status = nil end
    if e.note then status = e.note end    -- flag value matters in both views
    return ShortName(name), status, timeText
end

-- Order: engaged bosses, other bosses, countdowns (soonest first), other live rows, scores.
-- Owned and destroyed objectives are reduced to summary counts at the bottom.
local function MiniList(list)
    local live, held = {}, {}
    for _, e in ipairs(list) do
        if not e.header then
            local rank
            if e.done then
                rank = 4                         -- a countdown that just ran out
            elseif e.section == "bosses" then
                rank = e.engaged and 1 or 2
            elseif e.key == "matchTime" or e.key == "timeLimit" then
                rank = nil                       -- match time is shown in the title instead
            elseif e.key == "score" then
                rank = nil                       -- flag captures are in the header strip
            elseif e.section == "score" then
                rank = 5
            elseif e.static and e.section == "flags" then
                rank = 4                         -- flag dropped or about to respawn
            elseif e.static then
                local won = e.winAt and GetTime() - e.winAt < WIN_SHOW
                if e.flash or won then rank = 4 end     -- just captured or destroyed: show it briefly
                local g = (e.section == "bunkers" or e.section == "towers") and "Towers"
                    or (e.section == "graveyards" and "GYs") or (e.section == "bases" and "Bases")
                if g then
                    local h = held[g] or { Alliance = 0, Horde = 0, lost = 0 }
                    held[g] = h
                    if e.destroyed then h.lost = h.lost + 1
                    elseif h[e.owner] then h[e.owner] = h[e.owner] + 1 end
                end
            elseif e.up then
                rank = 4
            else
                rank = 3
            end
            if rank then
                local c = {}
                for k, v in pairs(e) do c[k] = v end
                c.rank, c.sub = rank, nil
                if e.static and rank == 4 and e.section ~= "flags" then   -- fade out over the last second
                    local last = max(e.flashUntil or 0, e.winAt and (e.winAt + WIN_SHOW) or 0)
                    c.fade = max(0.15, min(1, last - GetTime()))
                end
                live[#live + 1] = c
            end
        end
    end
    table.sort(live, function(a, b)
        if a.rank ~= b.rank then return a.rank < b.rank end
        if a.rank == 3 and a.rem ~= b.rem then return a.rem < b.rem end
        if a.order ~= b.order then return a.order < b.order end
        return a.key < b.key
    end)
    local totals = {}     -- drawn in a fixed panel above the rows
    for _, g in ipairs({ "Towers", "GYs", "Bases" }) do
        local h = held[g]
        if h then
            totals[#totals + 1] = { label = (g == "GYs") and "Graveyards" or g,
                Alliance = h.Alliance, Horde = h.Horde, lost = h.lost }
        end
    end
    return live, totals
end

local function HeaderTitle(list, mini)
    if not curBG then return "BG Timers" end
    local name = mini and curBG:upper() or DEFS[curBG].name
    for _, e in ipairs(list) do
        if e.key == "matchTime" then return name .. "  |cffbbbbbb" .. Fmt(e.rem) .. "|r" end
    end
    return name
end

-- Faction-colored text, lightened so it reads on the dark header
local function Tint(who, text)
    local c = COLOR[who]
    return "|cff" .. Hex({ 0.4 + c[1] * 0.6, 0.4 + c[2] * 0.6, 0.4 + c[3] * 0.6 }) .. text .. "|r"
end
local function Pair(a, b) return Tint("Alliance", a) .. "\194\183" .. Tint("Horde", b) end

-- Short summary for the header: flag captures, base scores, or what each side holds
local function StripText(list, totals)
    local score, approx = {}, false
    for _, e in ipairs(list) do
        if e.caps then return "Caps " .. Pair(e.caps[1], e.caps[2]) end
        if e.score then score[e.side] = e.score; approx = approx or e.approx end
    end
    if score.Alliance and score.Horde then
        return "Score " .. (approx and "~" or "") .. Pair(score.Alliance, score.Horde)
    end
    local parts, lost = {}, 0
    for _, t in ipairs(totals or {}) do
        parts[#parts + 1] = (t.label == "Graveyards" and "GY" or t.label) .. " " .. Pair(t.Alliance, t.Horde)
        lost = lost + t.lost
    end
    if lost > 0 then parts[#parts + 1] = "|cff999999lost " .. lost .. "|r" end
    return table.concat(parts, "  ")
end

-- Engaged bosses are drawn as banners above the rows; the match clock lives in the header.
-- Returns the remaining rows (without headers that lost all their rows) and the banners.
local function SplitBanners(list)
    local bosses, rest = {}, {}
    for _, e in ipairs(list) do
        if e.engaged then bosses[#bosses + 1] = e
        elseif e.key ~= "matchTime" then rest[#rest + 1] = e end
    end
    local out = {}
    for i, e in ipairs(rest) do
        if not e.header or (rest[i + 1] and not rest[i + 1].header) then out[#out + 1] = e end
    end
    table.sort(bosses, function(a, b)
        if a.order ~= b.order then return a.order < b.order end
        return a.key < b.key
    end)
    return out, bosses
end

do
-- Arathi score board: needs both sides' scores
function X.Board(list)
    local s = {}
    for _, e in ipairs(list) do if e.score then s[e.side] = e end end
    local a, h = s.Alliance, s.Horde
    if not (a and h) then return nil end
    local winner, eta
    if a.eta and (not h.eta or a.eta <= h.eta) then winner, eta = "Alliance", a.eta
    elseif h.eta then winner, eta = "Horde", h.eta end
    return { Alliance = a, Horde = h, winner = winner, eta = eta, approx = a.approx or h.approx }
end

local function Plain(s)
    return (tostring(s):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", ""))
end

local function FullName(e)
    return e.key:match("^boss:(.+)$") or e.label:match("^(.-) %- %a+ %a+ing$")
        or e.label:match("^(.-) %- in conflict$") or e.label:match("^(.-) %- contested$") or e.label
end

-- Tooltip for a row or banner: a title and a list of lines
function X.RowTip(e, now)
    local lines = {}
    local function add(t) lines[#lines + 1] = t end
    local since = e.started and Fmt(max(0, now - e.started))
    if e.key:match("^boss:") then
        add(e.engaged and "Seen fighting" or "Heard a yell only (could be a reset)")
        if e.hp then add("Health " .. e.hp .. "%") end
        if since then add("First noticed " .. since .. " ago") end
    elseif e.done then
        add("Timer finished")
    elseif e.conflict then
        if e.owner then add("Held by " .. e.owner) end
        if e.capturer then add("Being taken by " .. e.capturer) end
        add("The start was missed, so there is no timer")
        add("Source: map")
    elseif e.section == "score" or e.key == "score" then
        add(Plain(e.text or ""))
        if e.sub then add(e.sub) end
    elseif e.static then
        local word = OWNER_WORD[e.text]
        if word == "destroyed" then add("Destroyed")
        elseif word then add("Held by " .. (e.owner or "unknown"))
        elseif e.text then add(Plain(e.text)) end
        if since then add("Marked " .. since .. " ago") end
    elseif e.capturer then
        local verb = e.label:match(" %- %a+ (%a+ing)$") or "capturing"
        add(e.capturer .. " " .. verb)
        if e.owner then add("Held by " .. e.owner) end
        add("Time left " .. Fmt(e.rem))
        if since then add("Started " .. since .. " ago") end
        add(e.approx and "Source: seen on the map (approximate)" or "Source: battleground message")
    elseif e.up and e.text == "DROPPED" then
        add("Dropped " .. Fmt(e.rem) .. " ago, nobody has picked it up")
    else
        add((e.up and "Running for " or "Time left ") .. Fmt(e.rem))
    end
    return FullName(e), lines
end

end

------------------------------------------------------------
-- Main window
------------------------------------------------------------
local ROW_H, GAP, HEADER_H = 20, 2, 24
local frame = CreateFrame("Frame", "BGTimersFrame", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
frame:SetFrameStrata("MEDIUM")
frame:SetMovable(true)
frame:SetResizable(true)
frame:SetClampedToScreen(true)
frame:EnableMouse(true)
frame:RegisterForDrag("LeftButton")
if frame.SetResizeBounds then
    frame:SetResizeBounds(170, 70, 600, 500)
else
    frame:SetMinResize(170, 70)
    frame:SetMaxResize(600, 500)
end
frame:SetBackdrop({
    bgFile = "Interface\\Tooltips\\UI-Tooltip-Background",
    edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
    tile = true, tileSize = 16, edgeSize = 12,
    insets = { left = 3, right = 3, top = 3, bottom = 3 },
})
frame:Hide()

-- The full and mini views share a position but remember their own size
local function SizeStore() return db.mini and db.miniFrame or db.frame end

local function SaveFrame()
    local point, _, relPoint, x, y = frame:GetPoint()
    db.frame.point, db.frame.relPoint, db.frame.x, db.frame.y = point, relPoint, x, y
    local s = SizeStore()
    s.w = frame:GetWidth()
    if not db.mini then s.h = frame:GetHeight() end   -- mini: height follows the rows
end

local dragging = false    -- the mini window is not auto-sized while being moved or resized

frame:SetScript("OnDragStart", function(self)
    if not db.locked then dragging = true; self:StartMoving() end
end)
frame:SetScript("OnDragStop", function(self)
    dragging = false
    self:StopMovingOrSizing()
    SaveFrame()
end)
frame:SetScript("OnShow", function() if db then db.shown = true end end)
frame:SetScript("OnHide", function() if db then db.shown = false end end)

-- Header: battleground and clock on the left, a score / totals strip on the right.
-- The buttons only appear while the mouse is over the window.
local function Fill(tex, r, g, b, a)
    if tex.SetColorTexture then tex:SetColorTexture(r, g, b, a) else tex:SetTexture(r, g, b, a) end
end

local headBG = frame:CreateTexture(nil, "BORDER")
headBG:SetPoint("TOPLEFT", 1, -1)
headBG:SetPoint("TOPRIGHT", -1, -1)
Fill(headBG, 1, 1, 1, 0.05)
local headLine = frame:CreateTexture(nil, "ARTWORK")
headLine:SetHeight(1)
headLine:SetPoint("TOPLEFT", headBG, "BOTTOMLEFT", 0, 0)
headLine:SetPoint("TOPRIGHT", headBG, "BOTTOMRIGHT", 0, 0)
Fill(headLine, 1, 1, 1, 0.10)

local title = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
title:SetPoint("TOPLEFT", 8, -6)
title:SetJustifyH("LEFT")
title:SetWordWrap(false)
local strip = frame:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
strip:SetJustifyH("RIGHT")
strip:SetWordWrap(false)

local SetMini, ToggleConfig   -- defined further down
local headButtons = {}

local function FlatButton(text, width, tip, onClick, tip2)
    local b = CreateFrame("Button", nil, frame)
    b:SetSize(width, 16)
    b.tip = tip
    b.label = b:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    b.label:SetPoint("CENTER", 0, 0)
    b.label:SetText(text)
    b.label:SetTextColor(0.65, 0.65, 0.65)
    b:SetScript("OnClick", onClick)
    b:SetScript("OnEnter", function(self)
        self.label:SetTextColor(1, 0.82, 0)
        if self.icon then self.icon:SetVertexColor(1, 0.82, 0) end
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText(self.tip)
        if tip2 then GameTooltip:AddLine(tip2, 0.8, 0.8, 0.8) end
        GameTooltip:Show()
    end)
    b:SetScript("OnLeave", function(self)
        self.label:SetTextColor(0.65, 0.65, 0.65)
        if self.icon then self.icon:SetVertexColor(0.7, 0.7, 0.7) end
        GameTooltip:Hide()
    end)
    b:Hide()
    headButtons[#headButtons + 1] = b
    return b
end

local closeBtn = FlatButton("x", 16, "Close", function() frame:Hide() end)
closeBtn:SetPoint("TOPRIGHT", -4, -3)
local modeBtn = FlatButton("-", 16, "Mini view", function() SetMini(not db.mini) end)
modeBtn:SetPoint("RIGHT", closeBtn, "LEFT", -2, 0)
local gearBtn = FlatButton("", 16, "Settings", function() ToggleConfig() end)
gearBtn:SetPoint("RIGHT", modeBtn, "LEFT", -2, 0)
gearBtn.icon = gearBtn:CreateTexture(nil, "ARTWORK")
gearBtn.icon:SetSize(13, 13)
gearBtn.icon:SetPoint("CENTER", 0, 0)
gearBtn.icon:SetTexture("Interface\\Buttons\\UI-OptionsButton")
gearBtn.icon:SetVertexColor(0.7, 0.7, 0.7)
local clearBtn = FlatButton("clear", 34, "Clear timers", function()
    if IsShiftKeyDown and IsShiftKeyDown() then wipe(timers) else ClearAll() end
end, "Shift-click: also clear owned/destroyed rows")
clearBtn:SetPoint("RIGHT", gearBtn, "LEFT", -2, 0)

local function LayoutHeader()
    local mini = db and db.mini
    local font, fs = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", (db and db.fontSize) or 11
    title:SetFont(font, fs, "OUTLINE")
    strip:SetFont(font, fs, "OUTLINE")
    modeBtn.label:SetText(mini and "+" or "-")
    modeBtn.tip = mini and "Full view" or "Mini view"
    if frame.SetResizeBounds then frame:SetResizeBounds(170, mini and 40 or 70, 600, 500) end
end

local function UpdateTitle()
    title:SetText(HeaderTitle({}, db and db.mini))
end

-- Empty-state text
local emptyText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
emptyText:SetPoint("CENTER", frame, "CENTER", 0, -6)

local moreText = frame:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
moreText:SetPoint("BOTTOMLEFT", 8, 6)

-- Resize grip
local grip = CreateFrame("Button", nil, frame)
grip:SetSize(16, 16)
grip:SetPoint("BOTTOMRIGHT", -2, 2)
grip:SetNormalTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Up")
grip:SetHighlightTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Highlight")
grip:SetPushedTexture("Interface\\ChatFrame\\UI-ChatIM-SizeGrabber-Down")
local sizeFrom = 0
grip:SetScript("OnMouseDown", function()
    dragging, sizeFrom = true, frame:GetHeight()
    frame:StartSizing("BOTTOMRIGHT")
end)
grip:SetScript("OnMouseUp", function()
    dragging = false
    frame:StopMovingOrSizing()
    SaveFrame()
    -- in the mini view, dragging the height sets how tall it may grow
    if db.mini and math.abs(frame:GetHeight() - sizeFrom) > 2 then db.miniFrame.h = frame:GetHeight() end
end)

local function Hover()
    local over = not db.clickThrough and frame:IsMouseOver() and true or false
    for _, b in ipairs(headButtons) do b:SetShown(over) end
    grip:SetShown(over or dragging)
    if over then
        title:SetPoint("RIGHT", clearBtn, "LEFT", -4, 0)
    else
        title:SetPoint("RIGHT", frame, "TOPRIGHT", -6, -12)
    end
    return over
end

-- The strip sits on the right of the header when there is room, otherwise on its own line.
-- Returns the extra height used.
local function LayoutStrip(text, over, header)
    local extra = 0
    if text == "" then
        strip:Hide()
    else
        strip:SetText(text)
        strip:ClearAllPoints()
        if title:GetStringWidth() + strip:GetStringWidth() + 26 <= frame:GetWidth() then
            strip:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -7, -6)
            strip:SetShown(not over)       -- the buttons take its place on mouseover
        else
            strip:SetPoint("TOPLEFT", frame, "TOPLEFT", 8, -header)
            strip:Show()
            extra = 14
        end
    end
    headBG:SetHeight(header - 3 + extra)
    return extra
end

-- Rows
local rows = {}
local scroll = 1          -- index of the first entry shown (mouse wheel scrolls)
local HDR_H = 16          -- section header height

local function ClearRowKey(row)
    if not row.key then return end
    finished[row.key] = nil
    if row.virtual then dismissed[row.key] = true else ClearTimer(row.key) end
end

local function OnWheel(_, delta)
    scroll = max(1, scroll - delta)   -- clamped again in Refresh
end
frame:EnableMouseWheel(true)
frame:SetScript("OnMouseWheel", OnWheel)

local TEXTURES = {
    { "Blizzard", "Interface\\TargetingFrame\\UI-StatusBar" },
    { "Flat",     "Interface\\Buttons\\WHITE8X8" },
    { "Raid",     "Interface\\RaidFrame\\Raid-Bar-Hp-Fill" },
}
local function TexPath()
    return (TEXTURES[(db and db.texture) or 1] or TEXTURES[1])[2]
end

-- Position everything inside one row for the current layout (compact / detailed) and font size
local function LayoutRow(r)
    local detailed = db and db.layout == "detailed" and not db.mini
    local isz = detailed and 24 or (ROW_H - 2)
    local fs = (db and db.fontSize) or 11
    local font = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF"
    r:SetHeight(ROW_H)
    r.icon:SetSize(isz, isz)
    r.icon:ClearAllPoints()
    r.icon:SetPoint("TOPLEFT", 5, detailed and -3 or -1)    -- room for the faction stripe
    r.clear:ClearAllPoints()
    r.clear:SetPoint("TOPRIGHT", -2, detailed and -2 or -3)
    r.clear:SetWidth((db and db.mini) and 1 or 14)   -- mini rows have no x (right-click still clears)
    r.time:SetWidth(0)
    r.bar:ClearAllPoints()
    r.bar:SetPoint("TOPLEFT", r.icon, "TOPRIGHT", 2, detailed and 2 or -1)
    r.bar:SetPoint("TOPRIGHT", r.clear, "TOPLEFT", -2, 1)
    r.bar:SetHeight(detailed and 17 or (ROW_H - 4))
    r.sub:ClearAllPoints()
    r.sub:SetPoint("TOPLEFT", r.bar, "BOTTOMLEFT", 2, -1)
    for _, f in ipairs({ r.name, r.time, r.sub, r.hdr, r.hdrCount, r.slim }) do
        f:SetShadowOffset(1, -1)
        f:SetShadowColor(0, 0, 0, 1)
    end
    r.name:SetFont(font, fs)
    r.time:SetFont(font, fs + (detailed and 1 or 0))
    r.sub:SetFont(font, max(8, fs - 2))
    r.hdr:SetFont(font, max(8, fs - 1))
    r.hdrCount:SetFont(font, max(8, fs - 1))
    r.slim:SetFont(font, max(8, fs - 1))
    for _, b in ipairs(r.chips) do b.text:SetFont(font, max(8, fs - 1)) end
    local tex = (db and db.mini) and "Interface\\Buttons\\WHITE8X8" or TexPath()   -- mini is always flat
    r.bar:SetStatusBarTexture(tex)
    r.barBG:SetTexture(tex)
end

do
function X.ShowTip(self)
    local e = self.entry
    if not e then return end
    local head, lines = X.RowTip(e, GetTime())
    GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
    GameTooltip:SetText(head)
    for _, l in ipairs(lines) do GameTooltip:AddLine(l, 0.9, 0.9, 0.9) end
    GameTooltip:AddLine("Right-click: clear", 0.6, 0.6, 0.6)
    GameTooltip:Show()
end

local function ClickRow(self, button)
    if button == "RightButton" then
        ClearRowKey(self)
    end
end

local function EnterRow(self) self.hover = true; X.ShowTip(self) end
local function LeaveRow(self) self.hover = false; GameTooltip:Hide() end

function X.Hoverable(f)
    f:SetScript("OnMouseUp", ClickRow)
    f:SetScript("OnEnter", EnterRow)
    f:SetScript("OnLeave", LeaveRow)
end

function X.Unhover(f)
    f.entry = nil
    if f.hover then f.hover = false; GameTooltip:Hide() end
end

-- Held objectives shrink to a dot and a name in the full view
function X.Slim(e)
    return not db.mini and db.slim and e.static and OWNER_WORD[e.text] and not e.flash
        and not (e.winAt and GetTime() - e.winAt < WIN_SHOW) and true or false
end

function X.SlimHeight() return max(13, (db.fontSize or 11) + 3) end

end

local function MakeRow(i)
    local r = CreateFrame("Frame", nil, frame)
    r:SetHeight(ROW_H)
    r:EnableMouse(not (db and db.clickThrough))
    r:EnableMouseWheel(true)
    r:SetScript("OnMouseWheel", OnWheel)
    X.Hoverable(r)

    r.icon = r:CreateTexture(nil, "ARTWORK")
    r.icon:SetTexCoord(0.07, 0.93, 0.07, 0.93)

    -- thin faction-colored bar down the left edge
    r.stripe = r:CreateTexture(nil, "ARTWORK")
    r.stripe:SetWidth(3)
    r.stripe:SetPoint("TOPLEFT", 0, -1)
    r.stripe:SetPoint("BOTTOMLEFT", 0, 1)

    r.clear = CreateFrame("Button", nil, r)
    r.clear:SetSize(14, 14)
    r.x = r.clear:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.x:SetAllPoints()
    r.x:SetText("|cffff4040x|r")
    r.clear:SetScript("OnClick", function() ClearRowKey(r) end)
    r.clear:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_RIGHT")
        GameTooltip:SetText("Clear row (or right-click the bar)")
        GameTooltip:Show()
    end)
    r.clear:SetScript("OnLeave", GameTooltip_Hide)

    r.bar = CreateFrame("StatusBar", nil, r)
    r.bar:SetStatusBarTexture("Interface\\TargetingFrame\\UI-StatusBar")
    r.bar:SetMinMaxValues(0, 1)

    r.barBG = r.bar:CreateTexture(nil, "BACKGROUND")
    r.barBG:SetAllPoints()
    r.barBG:SetTexture("Interface\\TargetingFrame\\UI-StatusBar")

    -- white pulse shown briefly after a capture / destroy / boss engage
    r.flash = r.bar:CreateTexture(nil, "ARTWORK", nil, 1)
    r.flash:SetAllPoints()
    if r.flash.SetColorTexture then r.flash:SetColorTexture(1, 1, 1, 1) else r.flash:SetTexture(1, 1, 1, 1) end
    r.flash:Hide()

    -- yellow pulse for the last 10 seconds of a countdown
    r.glow = r.bar:CreateTexture(nil, "ARTWORK", nil, 2)
    r.glow:SetAllPoints()
    if r.glow.SetColorTexture then r.glow:SetColorTexture(1, 0.9, 0.2, 1) else r.glow:SetTexture(1, 0.9, 0.2, 1) end
    r.glow:Hide()

    r.time = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.time:SetPoint("RIGHT", -3, 0)
    r.time:SetJustifyH("RIGHT")
    r.name = r.bar:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.name:SetPoint("LEFT", 3, 0)
    r.name:SetPoint("RIGHT", r.time, "LEFT", -3, 0)
    r.name:SetJustifyH("LEFT")
    r.name:SetWordWrap(false)

    -- second line (detailed layout only)
    r.sub = r:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    r.sub:SetJustifyH("LEFT")
    r.sub:Hide()

    -- section header pieces
    r.hdr = r:CreateFontString(nil, "OVERLAY", "GameFontNormalSmall")
    r.hdr:SetPoint("LEFT", 3, 0)
    r.hdrCount = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.hdrCount:SetPoint("RIGHT", -3, 0)
    r.hdrLine = r:CreateTexture(nil, "ARTWORK")
    r.hdrLine:SetHeight(1)
    r.hdrLine:SetPoint("LEFT", r.hdr, "RIGHT", 5, 0)
    r.hdrLine:SetPoint("RIGHT", r.hdrCount, "LEFT", -5, 0)
    if r.hdrLine.SetColorTexture then r.hdrLine:SetColorTexture(0.7, 0.7, 0.7, 0.35) else r.hdrLine:SetTexture(0.7, 0.7, 0.7, 0.35) end

    -- slim row pieces
    r.dot = r:CreateTexture(nil, "ARTWORK")
    r.dot:SetSize(6, 6)
    r.dot:SetPoint("LEFT", 7, 0)
    r.slim = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    r.slim:SetPoint("LEFT", r.dot, "RIGHT", 6, 0)
    r.slim:SetPoint("RIGHT", -18, 0)
    r.slim:SetJustifyH("LEFT")
    r.slim:SetWordWrap(false)

    -- section header count chips: lost, Horde, Alliance from the right
    r.chips = {}
    for k, p in ipairs({ { "lost", 2, 42 }, { "Horde", 46, 28 }, { "Alliance", 76, 28 } }) do
        local b = { side = p[1] }
        b.bg = r:CreateTexture(nil, "ARTWORK")
        b.bg:SetSize(p[3], 13)
        b.bg:SetPoint("RIGHT", -p[2], 0)
        b.text = r:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        b.text:SetPoint("CENTER", b.bg, "CENTER", 0, 0)
        r.chips[k] = b
    end

    LayoutRow(r)
    rows[i] = r
    return r
end

local function DrawRow(r, e, now)
    r.key, r.virtual = e.key, e.virtual
    r:SetAlpha(e.fade or 1)

    r.dot:Hide(); r.slim:Hide()
    for _, b in ipairs(r.chips) do b.bg:Hide(); b.text:Hide() end

    if e.header then
        X.Unhover(r)
        r:SetHeight(HDR_H)
        r.key = nil
        r.icon:Hide(); r.clear:Hide(); r.bar:Hide(); r.sub:Hide(); r.stripe:Hide()
        r.hdr:SetText(e.title:upper()); r.hdr:Show()
        r.hdr:SetTextColor(0.55, 0.55, 0.58)
        r.hdrCount:SetText(e.counts or ""); r.hdrCount:Show()
        r.hdrLine:Hide()
        if e.chips then
            for _, b in ipairs(r.chips) do
                local n = e.chips[b.side]
                if b.side ~= "lost" or n > 0 then
                    local c = COLOR[b.side] or COLOR.destroyed
                    Fill(b.bg, c[1], c[2], c[3], 0.28)
                    if b.side == "lost" then
                        b.text:SetText("|cffaaaaaalost " .. n .. "|r")
                    else
                        b.text:SetText(Tint(b.side, (b.side == "Alliance" and "A " or "H ") .. n))
                    end
                    b.bg:Show(); b.text:Show()
                end
            end
        end
        return
    end

    r.entry = e
    if r.hover then X.ShowTip(r) end      -- keep an open tooltip current

    if X.Slim(e) then
        r:SetHeight(X.SlimHeight())
        r.hdr:Hide(); r.hdrCount:Hide(); r.hdrLine:Hide()
        r.icon:Hide(); r.bar:Hide(); r.sub:Hide(); r.stripe:Hide()
        local name, status = Words(e)
        local word = OWNER_WORD[e.text]
        local c = e.color or COLOR.neutral
        Fill(r.dot, c[1], c[2], c[3], 1)
        r.dot:Show()
        if word == "destroyed" or word == "held" then name = name .. "  |cff808080" .. status .. "|r" end
        r.slim:SetTextColor(0.75, 0.75, 0.77)
        r.slim:SetText(name)
        r.slim:Show()
        r.clear:Show()
        r.x:SetAlpha(r:IsMouseOver() and 1 or 0)
        return
    end

    r:SetHeight(ROW_H)
    r.hdr:Hide(); r.hdrCount:Hide(); r.hdrLine:Hide()
    r.icon:Show(); r.bar:Show(); r.stripe:Show()
    if db.mini then
        r.clear:Hide()
    else
        r.clear:Show()
        r.x:SetAlpha(r:IsMouseOver() and 1 or 0)    -- the x only shows on the row under the mouse
    end

    local name, status, timeText = Words(e, db.mini)
    r.icon:SetTexture(e.icon)
    r.name:SetText(status and (name .. "  |cff9d9d9d" .. status .. "|r") or name)
    if db.layout == "detailed" and not db.mini and e.sub then
        r.sub:SetText(e.sub); r.sub:Show()
    else
        r.sub:Hide()
    end
    -- one fixed, right-aligned timer column so rows line up; score text sizes itself
    local wide = e.progress or (e.static and e.text and not OWNER_WORD[e.text])
    r.time:SetWidth(wide and 0 or floor((db.fontSize or 11) * 4))

    local c = e.color or COLOR.neutral
    local a = e.dim and 0.45 or 1
    local glow = 0

    r.time:SetTextColor(1, 1, 1)
    if e.done then
        r.bar:SetValue(1)
        r.time:SetText("0:00")
    elseif e.conflict then
        -- seen on the map but we missed the start: a still, split bar - the current owner's
        -- color on the left half, the attacker's color on the right half
        r.bar:SetValue(0.5)
        r.time:SetText("")
    elseif e.progress then
        r.bar:SetValue(max(0, min(1, e.frac or 0)))
        r.time:SetText(e.text or "")
    elseif e.static then
        r.bar:SetValue(1)
        r.time:SetText(timeText or e.text or "")
    elseif e.up then
        r.bar:SetValue(1)
        r.time:SetText(Fmt(e.rem))
    else
        local v = max(0, min(1, e.rem / e.dur))
        r.bar:SetValue(e.fillUp and (1 - v) or v)     -- captures fill up, other timers drain
        r.time:SetText(Fmt(e.rem))
        if e.rem <= 10 then
            r.time:SetTextColor(1, 0.95, 0.2)         -- yellow, never red/blue
            if not e.dim then glow = 0.06 + 0.16 * (0.5 + 0.5 * math.sin(now * 5)) end
        elseif e.rem <= 30 and e.dur > 30 and not e.dim then
            r.time:SetTextColor(1, 0.84, 0.55)        -- soft early warning: no pulse, no sound
            glow = 0.05
        end
    end

    -- dark row, faction stripe, muted fill. While captured, the background tints to the owner.
    Fill(r.stripe, c[1], c[2], c[3], a)
    local o = e.owner and COLOR[e.owner] or COLOR.neutral
    if e.conflict then
        r.bar:SetStatusBarColor(o[1], o[2], o[3], 0.40 * a)
        r.barBG:SetVertexColor(c[1] * 0.40, c[2] * 0.40, c[3] * 0.40, 1)
    else
        r.bar:SetStatusBarColor(c[1], c[2], c[3], (e.done and 0.70 or 0.42) * a)
        if e.capturer then
            r.barBG:SetVertexColor(0.07 + o[1] * 0.16, 0.07 + o[2] * 0.16, 0.07 + o[3] * 0.16, 1)
        else
            r.barBG:SetVertexColor(0.09, 0.09, 0.09, 0.95)
        end
    end

    local age = e.winAt and (now - e.winAt)
    if age and age < WIN_SHOW then          -- just won: flash in the winner's color
        local w = COLOR[e.winner] or COLOR.neutral
        Fill(r.flash, 0.25 + w[1] * 0.75, 0.25 + w[2] * 0.75, 0.25 + w[3] * 0.75, 1)
        r.flash:SetAlpha((1 - age / WIN_SHOW) * (0.35 + 0.30 * math.abs(math.sin(now * 6))))
        r.flash:Show()
    elseif e.flash then
        Fill(r.flash, 1, 1, 1, 1)
        r.flash:SetAlpha(0.10 + 0.22 * (0.5 + 0.5 * math.sin(now * 8)))
        r.flash:Show()
    else
        r.flash:Hide()
    end
    if glow > 0 then
        r.glow:SetAlpha(glow)
        r.glow:Show()
    else
        r.glow:Hide()
    end
end

-- Engaged boss banners: pinned above the rows, never scrolled away
local banners = {}

local function MakeBanner(i)
    local f = CreateFrame("Frame", nil, frame)
    X.Hoverable(f)
    f:EnableMouseWheel(true)
    f:SetScript("OnMouseWheel", OnWheel)
    f.bg = f:CreateTexture(nil, "BACKGROUND")
    f.bg:SetAllPoints()
    f.edges = {}
    for k, p in ipairs({ { "TOPLEFT", "TOPRIGHT" }, { "BOTTOMLEFT", "BOTTOMRIGHT" },
                         { "TOPLEFT", "BOTTOMLEFT" }, { "TOPRIGHT", "BOTTOMRIGHT" } }) do
        local t = f:CreateTexture(nil, "OVERLAY")
        t:SetPoint(p[1]); t:SetPoint(p[2])
        if k <= 2 then t:SetHeight(1) else t:SetWidth(1) end
        f.edges[k] = t
    end
    f.name = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.name:SetPoint("TOPLEFT", 7, -4)
    f.name:SetJustifyH("LEFT")
    f.name:SetWordWrap(false)
    f.value = f:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    f.value:SetPoint("TOPRIGHT", -7, -4)
    f.name:SetPoint("RIGHT", f.value, "LEFT", -4, 0)
    f.bar = CreateFrame("StatusBar", nil, f)
    f.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
    f.bar:SetMinMaxValues(0, 1)
    f.bar:SetPoint("BOTTOMLEFT", 6, 4)
    f.bar:SetPoint("BOTTOMRIGHT", -6, 4)
    f.track = f.bar:CreateTexture(nil, "BACKGROUND")
    f.track:SetAllPoints()
    banners[i] = f
    return f
end

-- Draws the banners starting at height y and returns the height they used
local function DrawBanners(list, y, now)
    local used = 0
    local h = db.mini and 26 or 32
    local font, fs = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", db.fontSize or 11
    for i, e in ipairs(list) do
        local f = banners[i] or MakeBanner(i)
        local c = e.color or COLOR.neutral
        local name, status = Words(e, db.mini)
        f.key, f.virtual, f.entry = e.key, e.virtual, e
        if f.hover then X.ShowTip(f) end
        f:SetHeight(h)
        f:ClearAllPoints()
        f:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -(y + used + 2))
        f:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -5, -(y + used + 2))
        f:EnableMouse(not db.clickThrough)
        f.name:SetFont(font, fs + 1, "OUTLINE")
        f.value:SetFont(font, fs + 1, "OUTLINE")
        f.name:SetText(db.mini and name or (name .. " " .. status))
        f.value:SetText(e.hp and (e.hp .. "%") or (db.mini and status or ""))
        local strong = e.flash and (0.10 + 0.12 * math.abs(math.sin(now * 6))) or 0
        Fill(f.bg, 0.06 + c[1] * (0.12 + strong), 0.03 + c[2] * (0.12 + strong), 0.03 + c[3] * (0.12 + strong), 0.97)
        local pulse = 0.55 + 0.45 * math.sin(now * 5)
        for _, t in ipairs(f.edges) do Fill(t, c[1], c[2], c[3], pulse) end
        f.bar:SetHeight(db.mini and 3 or 4)
        f.bar:SetValue(e.hp and max(0, min(1, e.hp / 100)) or 1)
        f.bar:SetStatusBarColor(c[1], c[2], c[3], e.hp and 1 or 0.30)   -- faint when health is unknown
        Fill(f.track, c[1] * 0.25, c[2] * 0.25, c[3] * 0.25, 1)
        f:Show()
        used = used + h + 2
    end
    for i = #list + 1, #banners do banners[i].key = nil; X.Unhover(banners[i]); banners[i]:Hide() end
    return used > 0 and (used + 2) or 0
end

do
-- Arathi score board: one two-color strip, Alliance filling from the left and Horde from the right
local board

local function MakeBoard()
    local f = CreateFrame("Frame", nil, frame)
    f:SetHeight(20)
    for _, side in ipairs({ "Alliance", "Horde" }) do
        local b = CreateFrame("StatusBar", nil, f)
        b:SetStatusBarTexture("Interface\\Buttons\\WHITE8X8")
        b:SetMinMaxValues(0, 1)
        b.track = b:CreateTexture(nil, "BACKGROUND")
        b.track:SetAllPoints()
        f[side] = b
    end
    f.Alliance:SetPoint("TOPLEFT"); f.Alliance:SetPoint("BOTTOMLEFT")
    f.Horde:SetPoint("TOPRIGHT"); f.Horde:SetPoint("BOTTOMRIGHT")
    if f.Horde.SetReverseFill then f.Horde:SetReverseFill(true) end
    local top = CreateFrame("Frame", nil, f)
    top:SetAllPoints()
    top:SetFrameLevel(f:GetFrameLevel() + 3)
    local function text(point, x)
        local t = top:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        t:SetPoint(point, x, 0)
        return t
    end
    f.left, f.mid, f.right = text("LEFT", 5), text("CENTER", 0), text("RIGHT", -5)
    f:SetScript("OnEnter", function(self)
        GameTooltip:SetOwner(self, "ANCHOR_BOTTOM")
        GameTooltip:SetText((curBG and DEFS[curBG].name or "Arathi Basin") .. " score")
        GameTooltip:AddLine("b = bases held", 0.9, 0.9, 0.9)

        if self.approx then GameTooltip:AddLine("~ estimated from the bases held since the match began", 0.9, 0.9, 0.9) end
        GameTooltip:Show()
    end)
    f:SetScript("OnLeave", GameTooltip_Hide)
    return f
end

-- Returns the height used
function X.DrawBoard(data, y)
    if not data then
        if board then board:Hide() end
        return 0
    end
    board = board or MakeBoard()
    local width = frame:GetWidth() - 10
    board.approx = data.approx
    board:ClearAllPoints()
    board:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -(y + 2))
    board:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -5, -(y + 2))
    board:EnableMouse(not db.clickThrough)
    local font, fs = STANDARD_TEXT_FONT or "Fonts\\FRIZQT__.TTF", db.fontSize or 11
    for _, side in ipairs({ "Alliance", "Horde" }) do
        local b, e, c = board[side], data[side], COLOR[side]
        b:SetWidth((width - 1) / 2)
        b:SetValue(max(0, min(1, e.score / e.max)))
        b:SetStatusBarColor(c[1], c[2], c[3], 0.65)
        Fill(b.track, c[1] * 0.22, c[2] * 0.22, c[3] * 0.22, 1)
    end
    for _, t in ipairs({ board.left, board.mid, board.right }) do t:SetFont(font, fs, "OUTLINE") end
    local mark = data.approx and "~" or ""
    board.left:SetText(mark .. data.Alliance.score .. "  " .. data.Alliance.bases .. "b")
    board.right:SetText(data.Horde.bases .. "b  " .. mark .. data.Horde.score)
    if data.winner then
        local who = (width >= 290) and (data.winner .. " wins in ") or (data.winner:sub(1, 1) .. " wins ")
        board.mid:SetText(who .. mark .. Fmt(data.eta))
    else
        board.mid:SetText("")
    end
    board:Show()
    return 24
end

end

-- Both views use a flat dark panel with a 1px border; "classic" restores the old full-window border
local function ApplyBackdrop()
    local flat = db.mini or not db.classic
    frame:SetBackdrop({
        bgFile = flat and "Interface\\Buttons\\WHITE8X8" or "Interface\\Tooltips\\UI-Tooltip-Background",
        edgeFile = flat and "Interface\\Buttons\\WHITE8X8" or "Interface\\Tooltips\\UI-Tooltip-Border",
        tile = true, tileSize = 16, edgeSize = flat and 1 or 12,
        insets = flat and { left = 1, right = 1, top = 1, bottom = 1 } or { left = 3, right = 3, top = 3, bottom = 3 },
    })
    if flat then
        frame:SetBackdropColor(0.04, 0.04, 0.05, db.alpha)
        frame:SetBackdropBorderColor(0, 0, 0, 1)
        headBG:Show(); headLine:Show()
    else
        frame:SetBackdropColor(0, 0, 0, db.alpha)
        frame:SetBackdropBorderColor(0.6, 0.6, 0.6, 1)
        headBG:Hide(); headLine:Hide()
    end
end

-- Apply look-and-feel settings: colors, layout, bar style, scale, click-through
ApplyAppearance = function()
    ApplyTheme(db.theme or 1)
    ROW_H = (db.mini and 18) or (db.layout == "detailed" and 32) or 20
    GAP, HEADER_H = 1, 22
    LayoutHeader()
    ApplyBackdrop()
    for _, r in ipairs(rows) do LayoutRow(r) end
    frame:SetScale(db.scale or 1)
    local mouse = not db.clickThrough
    frame:EnableMouse(mouse)
    frame:EnableMouseWheel(mouse)
    for _, r in ipairs(rows) do r:EnableMouse(mouse); r.clear:EnableMouse(mouse) end
    for _, b in ipairs(headButtons) do b:EnableMouse(mouse) end
    grip:EnableMouse(mouse)
end

SetMini = function(on)
    on = on and true or false
    if on == db.mini then return end
    db.combatSwitched = false      -- any switch by hand cancels the automatic switch back
    local left, top = frame:GetLeft(), frame:GetTop()
    local s = SizeStore()
    s.w = frame:GetWidth()
    if not db.mini then s.h = frame:GetHeight() end
    db.mini = on
    s = SizeStore()
    frame:SetSize(s.w, s.h)
    if left and top then            -- keep the top-left corner where it was
        frame:ClearAllPoints()
        frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, top)
        SaveFrame()
    end
    scroll = 1
    ApplyAppearance()
    UpdateTitle()
end

local function Refresh()
    local all = BuildList()
    local _, totals = MiniList(all)
    title:SetText(HeaderTitle(all, db.mini))
    local score = X.Board(all)
    local shownList = all
    if score then                      -- the board replaces the two score rows
        shownList = {}
        for _, e in ipairs(all) do if not e.score then shownList[#shownList + 1] = e end end
    end
    local list, bosses = SplitBanners(shownList)
    if db.mini then list = MiniList(list) end
    local n, now = #list, GetTime()
    local top = HEADER_H + LayoutStrip(score and "" or StripText(all, totals), Hover(), HEADER_H)
    top = top + X.DrawBoard(score, top)
    top = top + DrawBanners(bosses, top, now)
    local avail = frame:GetHeight() - top - 16

    local function eh(e)
        return (e.header and HDR_H or (X.Slim(e) and X.SlimHeight()) or ROW_H) + GAP
    end
    local function tail(i) local t = 0; for k = i, n do t = t + eh(list[k]) end; return t end

    if db.mini then
        if dragging then
            avail = frame:GetHeight() - top - 5
        else
            -- shrink to fit the rows, up to the height the user allowed
            local need = n > 0 and (tail(1) - GAP) or ((#bosses > 0 or score) and 0 or 16)
            local fits = need <= db.miniFrame.h - top - 5
            local want = fits and (top + need + 5) or db.miniFrame.h
            avail = fits and need or (want - top - 16)
            if math.abs(frame:GetHeight() - want) > 0.5 then
                local left, upper = frame:GetLeft(), frame:GetTop()
                if frame:GetPoint() ~= "TOPLEFT" and left and upper then   -- grow downward only
                    frame:ClearAllPoints()
                    frame:SetPoint("TOPLEFT", UIParent, "BOTTOMLEFT", left, upper)
                    SaveFrame()
                end
                frame:SetHeight(want)
            end
        end
    end
    if scroll > n then scroll = max(1, n) end
    if scroll < 1 then scroll = 1 end
    while scroll > 1 and tail(scroll - 1) <= avail + GAP do scroll = scroll - 1 end  -- don't leave blank space

    local shown, used, y = 0, 0, top
    for i = scroll, n do
        local e = list[i]
        local h = eh(e)
        if shown > 0 and used + h - GAP > avail then break end
        shown = shown + 1
        local r = rows[shown] or MakeRow(shown)
        r:ClearAllPoints()
        r:SetPoint("TOPLEFT", frame, "TOPLEFT", 5, -y)
        r:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -5, -y)
        DrawRow(r, e, now)
        r:Show()
        y, used = y + h, used + h
    end
    for i = shown + 1, #rows do
        rows[i].key = nil
        X.Unhover(rows[i])
        rows[i]:Hide()
    end

    if n == 0 and #bosses == 0 and not score then
        if curBG and not db.bgs[curBG].enabled then
            emptyText:SetText(DEFS[curBG].name .. " timers are disabled")
        elseif curBG then
            emptyText:SetText("No active timers")
        else
            emptyText:SetText("Waiting for a battleground...")
        end
        emptyText:Show()
    else
        emptyText:Hide()
    end

    local above, below = 0, 0
    for i = 1, scroll - 1 do if not list[i].header then above = above + 1 end end
    for i = scroll + shown, n do if not list[i].header then below = below + 1 end end
    if above + below > 0 then
        moreText:SetText((above > 0 and ("+" .. above .. " above  ") or "") ..
            (below > 0 and ("+" .. below .. " below") or "") .. (db.mini and "" or " (mouse wheel)"))
    else
        moreText:SetText("")
    end
end

-- A hidden frame gets no OnUpdate, so timers must not be driven from the window
-- itself. This separate always-shown frame keeps timers and warning sounds running
-- while the window is hidden, and only draws when the window is visible.
-- Temporary recorder for battlegrounds the addon does not know yet (Darkspear Islands):
-- notes every message and every marker / widget change into db.record (saved on reload or logout).
X.rec = { last = {}, next = 0 }

function X.Str(v)
    if X.Hidden(v) then return "<hidden>" end
    return tostring(v)
end

function X.Recording()
    if not db or forcedBG or select(2, IsInInstance()) ~= "pvp" then return false end
    if curBG then return curBG == "dsi" end     -- keep recording until its unknowns are settled
    local zone = GetRealZoneText()
    return zone ~= nil and zone ~= "" and (not NAME2ID[zone] or NAME2ID[zone] == "dsi")
end

function X.Record(text)
    db.record = db.record or {}
    local R, rec = db.record, X.rec
    if not rec.start then
        rec.start, rec.last, rec.told = GetTime(), {}, false
        local ok, mapID = false, nil
        if C_Map and C_Map.GetBestMapForUnit then ok, mapID = pcall(C_Map.GetBestMapForUnit, "player") end
        R[#R + 1] = string.format("=== %s | zone %s | map %s | side %s ===", date("%Y-%m-%d %H:%M:%S"),
            X.Str(GetRealZoneText()), X.Str(ok and mapID or "?"), tostring(MySide()))
    end
    R[#R + 1] = string.format("[%.1f] %s", GetTime() - rec.start, text)
    while #R > 12000 do table.remove(R, 1) end
end

-- Everything on screen that could carry objective or score information, keyed so changes show up
function X.ReadState()
    local S = {}
    local function fields(info)
        local keys = {}
        for k, v in pairs(info) do
            local tv = type(v)
            if tv == "string" or tv == "number" or tv == "boolean" then keys[#keys + 1] = k end
        end
        table.sort(keys)
        for i, k in ipairs(keys) do keys[i] = k .. "=" .. X.Str(info[k]) end
        return table.concat(keys, "; ")
    end
    for _, p in ipairs(ReadAreaPOIs()) do
        S["marker " .. X.Str(p.i)] = X.Str(p.name) .. " | " .. X.Str(p.desc) .. " | icon " .. X.Str(p.tex)
    end
    local W = C_UIWidgetManager
    if W and W.GetAllWidgetsBySetID then
        for _, setGetter in ipairs({ "GetTopCenterWidgetSetID", "GetBelowMinimapWidgetSetID", "GetObjectiveTrackerWidgetSetID" }) do
            local ok, setID = pcall(W[setGetter])
            local ok2, widgets = false, nil
            if ok and setID then ok2, widgets = pcall(W.GetAllWidgetsBySetID, setID) end
            for _, w in ipairs((ok2 and type(widgets) == "table") and widgets or {}) do
                local id = (type(w) == "table") and w.widgetID or w
                for _, getter in ipairs(WIDGET_GETTERS) do
                    local ok3, info = pcall(W[getter], id)
                    if ok3 and type(info) == "table" then S["widget " .. X.Str(id) .. " " .. getter] = fields(info) end
                end
            end
        end
    end
    local V = C_VignetteInfo
    if V and V.GetVignettes then
        local ok, list = pcall(V.GetVignettes)
        for _, guid in ipairs((ok and type(list) == "table") and list or {}) do
            local ok2, info = pcall(V.GetVignetteInfo, guid)
            if ok2 and type(info) == "table" then S["vignette " .. X.Str(guid)] = fields(info) end
        end
    end
    if GetBattlefieldWinner then
        local winner = GetBattlefieldWinner()
        if winner ~= nil then S.winner = X.Str(winner) end
    end
    S.zone = X.Str(GetRealZoneText())   -- still the old zone for a moment while loading in
    return S
end

function X.RecordTick()
    local now = GetTime()
    if now < X.rec.next then return end
    X.rec.next = now + 1
    if not X.Recording() then
        X.rec.start = nil
        return
    end
    if not X.rec.start then X.Record("start") end
    -- say so only after the loading screen, where the line is actually seen
    if not X.rec.told and now - X.rec.start >= 15 then
        X.rec.told = true
        print("|cff55ccffBG Timers:|r recording this match automatically, no command needed. Type /reload or log out afterward to save it.")
    end
    local ok, state = pcall(X.ReadState)
    if not ok then
        if X.rec.error ~= state then X.rec.error = state; X.Record("read error: " .. X.Str(state)) end
        return
    end
    local last = X.rec.last
    for k, v in pairs(state) do
        if last[k] ~= v then X.Record(k .. " : " .. v) end
    end
    for k in pairs(last) do
        if state[k] == nil then X.Record(k .. " : gone") end
    end
    X.rec.last = state
    if state.winner and not last.winner then
        print("|cff55ccffBG Timers:|r match recorded. Type /reload or log out to save it.")
    end
end

local driver = CreateFrame("Frame")
local acc = 0
driver:SetScript("OnUpdate", function(_, dt)
    if not db then return end
    acc = acc + dt
    if acc >= 0.1 then
        acc = 0
        Tick()
        X.RecordTick()
        if UpdateGlow then UpdateGlow(GetTime()) end
        if frame:IsShown() then Refresh() end
    end
end)

------------------------------------------------------------
-- Battleground detection
------------------------------------------------------------
local warnedZone = false
function DetectBG()
    local id
    if forcedBG then
        id = (forcedBG ~= "off") and forcedBG or nil
    else
        local _, t = IsInInstance()
        if t == "pvp" then
            local zone = GetRealZoneText()
            if not zone or zone == "" then   -- zone text can lag behind right after loading in
                zone = GetInstanceInfo and (GetInstanceInfo())
            end
            id = NAME2ID[zone or ""]
        end
    end
    if not id and not forcedBG and select(2, IsInInstance()) == "pvp" and not warnedZone then
        warnedZone = true
        print("|cff55ccffBG Timers:|r unrecognized battleground zone name: " .. tostring(GetRealZoneText()))
    end
    if id ~= curBG then
        if curBG and not matchOver and matchStart and GetTime() - matchStart > 120 then
            MatchEnded(nil, "left early")
        end
        local left = curBG and not id          -- we just left a battleground
        curBG = id
        wipe(timers)
        wipe(finished)
        wipe(dismissed)
        wipe(abOwner)
        wipe(avOwner)
        wipe(X.msgAt)
        matchStart, prepSeen, lastScan = nil, false, 0
        enteredAt = GetTime()
        nextSync = enteredAt + 3
        wipe(learnQ)
        wipe(seenState)
        abEst.Alliance, abEst.Horde, tallyOn, lastTally = 0, 0, false, GetTime()
        startSrc, matchOver, nextScore, attackUntil, attackText = "none", false, 0, 0, nil
        stats.ours, stats.theirs = 0, 0
        scoreInfo = { Alliance = { hist = {} }, Horde = { hist = {} } }
        if id then LogLine("--- entered " .. DEFS[id].name .. " ---") end
        wipe(reported); reportedN = 0
        wipe(bossYellAt)
        wipe(bossLive)
        wsgScore.Alliance, wsgScore.Horde = 0, 0
        if id == "av" then
            -- Everyone starts with their own side's bunkers/towers and two graveyards
            local start = {
                ["Stormpike Aid Station"] = "Alliance", ["Stormpike Graveyard"] = "Alliance",
                ["Dun Baldar North Bunker"] = "Alliance", ["Dun Baldar South Bunker"] = "Alliance",
                ["Icewing Bunker"] = "Alliance", ["Stonehearth Bunker"] = "Alliance",
                ["Frostwolf Graveyard"] = "Horde", ["Frostwolf Relief Hut"] = "Horde",
                ["Iceblood Tower"] = "Horde", ["Tower Point"] = "Horde",
                ["Irondeep Mine"] = "Alliance", ["Coldtooth Mine"] = "Horde",
                ["East Frostwolf Tower"] = "Horde", ["West Frostwolf Tower"] = "Horde",
            }
            for _, o in ipairs(AV_OBJ) do
                local who = start[o[1]]
                if who then
                    if o[2] == "graveyard" then avOwner[o[1]] = who end
                    OwnedRow("avStatus", "o:" .. o[1], o[1], ICON[o[2]], who, KIND_SECTION[o[2]], AV_ORDER[o[1]])
                end
            end
        end
        UpdateTitle()
        if id then
            print("|cff55ccffBG Timers:|r tracking " .. DEFS[id].name)
        end
        if id and db.autoShow then frame:Show() end
        if left and db.autoHide then frame:Hide() end
    end
end

------------------------------------------------------------
-- Minimap button
------------------------------------------------------------
local mm = CreateFrame("Button", "BGTimersMinimapButton", Minimap)
mm:SetSize(31, 31)
mm:SetFrameStrata("MEDIUM")
mm:SetFrameLevel(8)
mm:RegisterForClicks("LeftButtonUp", "RightButtonUp")
mm:RegisterForDrag("LeftButton")
mm:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")

local mmBG = mm:CreateTexture(nil, "BACKGROUND")
mmBG:SetSize(20, 20)
mmBG:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
mmBG:SetPoint("TOPLEFT", 7, -5)

local mmIcon = mm:CreateTexture(nil, "ARTWORK")
mmIcon:SetSize(20, 20)
mmIcon:SetTexture(ICON.clock)
mmIcon:SetPoint("TOPLEFT", 6, -5)
mm.icon = mmIcon

local mmBorder = mm:CreateTexture(nil, "OVERLAY")
mmBorder:SetSize(53, 53)
mmBorder:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
mmBorder:SetPoint("TOPLEFT")

local mmGlow = mm:CreateTexture(nil, "OVERLAY")
mmGlow:SetSize(44, 44)
mmGlow:SetPoint("CENTER", mmIcon, "CENTER")
mmGlow:SetTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
mmGlow:SetBlendMode("ADD")
mmGlow:SetVertexColor(1, 0.3, 0.2)
mmGlow:Hide()

-- Pulses while one of OUR objectives is under attack
UpdateGlow = function(now)
    if attackUntil > now then
        mmGlow:SetAlpha(0.45 + 0.45 * math.sin(now * 6))
        mmGlow:Show()
    else
        mmGlow:Hide()
    end
end

local function PlaceMinimap()
    local a = math.rad(db.minimapAngle or 215)
    mm:ClearAllPoints()
    mm:SetPoint("CENTER", Minimap, "CENTER", math.cos(a) * 80, math.sin(a) * 80)
end

mm:SetScript("OnDragStart", function(self)
    self:SetScript("OnUpdate", function()
        local mx, my = Minimap:GetCenter()
        local px, py = GetCursorPosition()
        local s = Minimap:GetEffectiveScale()
        px, py = px / s, py / s
        db.minimapAngle = math.deg(math.atan2(py - my, px - mx))
        PlaceMinimap()
    end)
end)
mm:SetScript("OnDragStop", function(self) self:SetScript("OnUpdate", nil) end)

mm:SetScript("OnClick", function(_, button)
    if button == "RightButton" then
        ToggleConfig()
    else
        frame:SetShown(not frame:IsShown())
    end
end)
mm:SetScript("OnEnter", function(self)
    GameTooltip:SetOwner(self, "ANCHOR_LEFT")
    GameTooltip:SetText("BG Timers")
    GameTooltip:AddLine("Left-click: show/hide window", 1, 1, 1)
    GameTooltip:AddLine("Right-click: settings", 1, 1, 1)
    GameTooltip:AddLine("Drag: move icon", 0.7, 0.7, 0.7)
    if attackText and attackUntil > GetTime() then GameTooltip:AddLine(attackText, 1, 0.4, 0.3) end
    GameTooltip:Show()
end)
mm:SetScript("OnLeave", GameTooltip_Hide)

------------------------------------------------------------
-- Settings window
------------------------------------------------------------
local cfg

local function NewCheck(parent, x, y, label, font, get, set)
    local cb = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
    cb:SetSize(22, 22)
    cb:SetPoint("TOPLEFT", x, y)
    cb:SetChecked(get())
    cb:SetScript("OnClick", function(self) set(self:GetChecked() and true or false) end)
    local fs = cb:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
    fs:SetPoint("LEFT", cb, "RIGHT", 2, 0)
    fs:SetText(label)
    return cb, fs
end

local sliderN = 0
local function NewSlider(parent, x, y, label, lo, hi, step, fmtv, get, set)
    sliderN = sliderN + 1
    local name = "BGTimersSlider" .. sliderN
    local sl = CreateFrame("Slider", name, parent, "OptionsSliderTemplate")
    sl:SetPoint("TOPLEFT", x, y)
    sl:SetWidth(200)
    sl:SetMinMaxValues(lo, hi)
    sl:SetValueStep(step)
    if sl.SetObeyStepOnDrag then sl:SetObeyStepOnDrag(true) end
    sl:SetValue(get())
    local low, high, txt = _G[name .. "Low"], _G[name .. "High"], _G[name .. "Text"]
    if low then low:SetText(fmtv(lo)) end
    if high then high:SetText(fmtv(hi)) end
    if txt then txt:SetText(label .. ": " .. fmtv(get())) end
    sl:SetScript("OnValueChanged", function(_, v)
        set(v)
        if txt then txt:SetText(label .. ": " .. fmtv(v)) end
    end)
    return sl
end

local function NewCycle(parent, x, y, w, text, onClick)
    local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
    b:SetSize(w, 20)
    b:SetPoint("TOPLEFT", x, y)
    b:RegisterForClicks("LeftButtonUp", "RightButtonUp")
    b:SetText(text())
    b:SetScript("OnClick", function(self, button)
        onClick(button == "RightButton" and -1 or 1)
        self:SetText(text())
    end)
    return b
end

local function BuildConfig()
    local c = CreateFrame("Frame", "BGTimersConfig", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
    c:SetSize(420, 640)
    c:SetPoint("CENTER")
    c:SetFrameStrata("DIALOG")
    c:SetMovable(true)
    c:SetClampedToScreen(true)
    c:EnableMouse(true)
    c:RegisterForDrag("LeftButton")
    c:SetScript("OnDragStart", c.StartMoving)
    c:SetScript("OnDragStop", c.StopMovingOrSizing)
    c:SetBackdrop({
        bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
        edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
        tile = true, tileSize = 32, edgeSize = 32,
        insets = { left = 11, right = 12, top = 12, bottom = 11 },
    })
    tinsert(UISpecialFrames, "BGTimersConfig")

    local t = c:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
    t:SetPoint("TOP", 0, -16)
    t:SetText("BG Timers - Settings")

    local x = CreateFrame("Button", nil, c, "UIPanelCloseButton")
    x:SetPoint("TOPRIGHT", -6, -6)

    local sf = CreateFrame("ScrollFrame", "BGTimersConfigScroll", c, "UIPanelScrollFrameTemplate")
    sf:SetPoint("TOPLEFT", 18, -44)
    sf:SetPoint("BOTTOMRIGHT", -34, 38)
    local content = CreateFrame("Frame", nil, sf)
    content:SetSize(350, 100)
    sf:SetScrollChild(content)

    local cy = -2
    local function Heading(text)
        local fs = content:CreateFontString(nil, "OVERLAY", "GameFontNormalLarge")
        fs:SetPoint("TOPLEFT", 0, cy)
        fs:SetText(text)
        cy = cy - 24
    end
    local function Check(label, get, set)
        NewCheck(content, 0, cy, label, nil, get, set)
        cy = cy - 22
    end

    Heading("General")
    Check("Show minimap icon", function() return db.showMinimap end,
        function(v) db.showMinimap = v; mm:SetShown(v) end)
    Check("Auto-show window when entering a battleground", function() return db.autoShow end,
        function(v) db.autoShow = v end)
    Check("Hide window when leaving a battleground", function() return db.autoHide end,
        function(v) db.autoHide = v end)
    Check("Switch to mini view while in combat (battlegrounds)", function() return db.combatMini end,
        function(v) db.combatMini = v end)
    Check("Lock window position (resizing still works)", function() return db.locked end,
        function(v) db.locked = v end)
    Check("Click-through (mouse ignores the window; /bgt lock)", function() return db.clickThrough end,
        function(v) db.clickThrough = v; ApplyAppearance() end)

    cy = cy - 6
    Heading("Alerts")
    Check("Play sounds", function() return db.sound end, function(v) db.sound = v end)
    Check("Warning sound when a timer has 10 seconds left", function() return db.warn end,
        function(v) db.warn = v end)
    Check("On-screen banners for captures and attacks", function() return db.banner end,
        function(v) db.banner = v end)
    for _, kind in ipairs(SOUND_KINDS) do
        local fs = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
        fs:SetPoint("TOPLEFT", 4, cy - 4)
        fs:SetText(SOUND_LABEL[kind])
        local function cur()
            local v = db.sounds[kind]
            if v == nil then v = SOUND_DEFAULT[kind] end
            return v
        end
        NewCycle(content, 170, cy, 160,
            function() local v = cur(); return v == 0 and "Off" or SOUND_PRESETS[v][1] end,
            function(dir)
                local v = (cur() + dir) % (#SOUND_PRESETS + 1)
                db.sounds[kind] = v
                if v > 0 then pcall(PlaySound, SOUND_PRESETS[v][2]) end
            end)
        cy = cy - 24
    end

    cy = cy - 6
    Heading("Look")
    Check("Mini view (small, live timers and summary counts)",
        function() return db.mini end,
        function(v) SetMini(v) end)
    Check("Detailed rows (taller, with a status line under each bar)",
        function() return db.layout == "detailed" end,
        function(v) db.layout = v and "detailed" or "compact"; ApplyAppearance() end)
    Check("Slim rows for held objectives (full view)",
        function() return db.slim end,
        function(v) db.slim = v end)
    Check("Classic border on the full window",
        function() return db.classic end,
        function(v) db.classic = v; ApplyAppearance() end)
    cy = cy - 4
    NewSlider(content, 6, cy, "Window opacity", 0.2, 1, 0.05,
        function(v) return string.format("%d%%", floor(v * 100 + 0.5)) end,
        function() return db.alpha end,
        function(v) db.alpha = v; ApplyAppearance() end)
    cy = cy - 40
    NewSlider(content, 6, cy, "Window size", 0.6, 1.6, 0.05,
        function(v) return string.format("%d%%", floor(v * 100 + 0.5)) end,
        function() return db.scale end,
        function(v) db.scale = v; ApplyAppearance() end)
    cy = cy - 40
    NewSlider(content, 6, cy, "Text size", 8, 16, 1,
        function(v) return tostring(floor(v + 0.5)) end,
        function() return db.fontSize end,
        function(v) db.fontSize = floor(v + 0.5); ApplyAppearance() end)
    cy = cy - 40
    local ctl = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ctl:SetPoint("TOPLEFT", 4, cy - 4)
    ctl:SetText("Faction colors")
    NewCycle(content, 110, cy, 230, function() return THEMES[db.theme][1] end,
        function(dir)
            db.theme = (db.theme - 1 + dir) % #THEMES + 1
            ApplyAppearance()
        end)
    cy = cy - 24
    local ctx = content:CreateFontString(nil, "OVERLAY", "GameFontHighlightSmall")
    ctx:SetPoint("TOPLEFT", 4, cy - 4)
    ctx:SetText("Bar style")
    NewCycle(content, 110, cy, 230, function() return TEXTURES[db.texture][1] end,
        function(dir)
            db.texture = (db.texture - 1 + dir) % #TEXTURES + 1
            ApplyAppearance()
        end)
    cy = cy - 34

    Heading("Battlegrounds and timers")
    for _, id in ipairs(ORDER) do
        local d = DEFS[id]
        NewCheck(content, 0, cy, "Enable " .. d.name .. " timers", "GameFontNormal",
            function() return db.bgs[id].enabled end,
            function(v) db.bgs[id].enabled = v end)
        cy = cy - 24
        for _, td in ipairs(d.timers) do
            local tid = td.id
            NewCheck(content, 20, cy, td.name, nil,
                function() return GetCfg(id, tid).enabled end,
                function(v) GetCfg(id, tid).enabled = v end)
            if td.editable then
                local eb = CreateFrame("EditBox", nil, content, "InputBoxTemplate")
                eb:SetSize(40, 18)
                eb:SetPoint("TOPLEFT", 284, cy - 2)
                eb:SetAutoFocus(false)
                eb:SetNumeric(true)
                eb:SetMaxLetters(5)
                eb:SetText(tostring(GetDuration(id, tid)))
                local function commit(self)
                    local v = tonumber(self:GetText())
                    if v and v >= 0 then
                        GetCfg(id, tid).duration = v
                    else
                        GetCfg(id, tid).duration = nil
                    end
                    self:SetText(tostring(GetDuration(id, tid)))
                end
                eb:SetScript("OnEnterPressed", function(self) commit(self); self:ClearFocus() end)
                eb:SetScript("OnEditFocusLost", commit)
                eb:SetScript("OnEscapePressed", function(self)
                    self:SetText(tostring(GetDuration(id, tid)))
                    self:ClearFocus()
                end)
                local sfs = content:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
                sfs:SetPoint("LEFT", eb, "RIGHT", 3, 0)
                sfs:SetText("sec")
            end
            cy = cy - 20
        end
        cy = cy - 10
    end
    content:SetHeight(-cy + 10)

    local hint = c:CreateFontString(nil, "OVERLAY", "GameFontDisableSmall")
    hint:SetPoint("BOTTOM", 0, 18)
    hint:SetText("Click a button for next / right-click for previous. /bgt help for commands.")

    c:Hide()
    return c
end

ToggleConfig = function()
    if not cfg then cfg = BuildConfig() end
    cfg:SetShown(not cfg:IsShown())
end

-- Reports which map / score functions exist on this client and what they return
local function ProbeLines()
    local L = {}
    local function add(x) L[#L + 1] = x end
    local function has(name) return _G[name] ~= nil and "yes" or "NO" end
    add("functions: GetNumMapLandmarks " .. has("GetNumMapLandmarks") .. ", GetMapLandmarkInfo " .. has("GetMapLandmarkInfo")
        .. ", GetNumWorldStateUI " .. has("GetNumWorldStateUI") .. ", GetWorldStateUIInfo " .. has("GetWorldStateUIInfo")
        .. ", GetBattlefieldWinner " .. has("GetBattlefieldWinner") .. ", UnitAura " .. has("UnitAura"))
    add("tables: C_Map " .. has("C_Map") .. ", C_AreaPoiInfo " .. has("C_AreaPoiInfo")
        .. ", C_UIWidgetManager " .. has("C_UIWidgetManager") .. ", C_PvP " .. has("C_PvP"))
    if GetNumMapLandmarks then add("classic landmark count: " .. tostring(GetNumMapLandmarks())) end
    if C_Map and C_Map.GetBestMapForUnit then
        local ok, id = pcall(C_Map.GetBestMapForUnit, "player")
        add("map id for player: " .. tostring(ok and id or "none"))
        if ok and id and C_Map.GetMapInfo then
            local ok2, mi = pcall(C_Map.GetMapInfo, id)
            if ok2 and type(mi) == "table" then add("map name: " .. tostring(mi.name)) end
        end
        if ok and id and C_AreaPoiInfo and C_AreaPoiInfo.GetAreaPOIForMap then
            local ok3, ids = pcall(C_AreaPoiInfo.GetAreaPOIForMap, id)
            add("area points of interest: " .. ((ok3 and type(ids) == "table") and #ids or "error"))
        end
    end
    for i, lm in ipairs(ReadLandmarks()) do
        if i > 30 then add("  ..."); break end
        add(string.format("  marker %s | %s | %s | icon %s", tostring(lm.i), lm.name, lm.desc, tostring(lm.tex)))
    end
    -- everything the game says about each objective: all fields, seconds left, attached widgets
    if C_AreaPoiInfo then
        local names = {}
        for k, v in pairs(C_AreaPoiInfo) do if type(v) == "function" then names[#names + 1] = k end end
        table.sort(names)
        add("C_AreaPoiInfo functions: " .. table.concat(names, ", "))
    end
    if C_Map and C_Map.GetBestMapForUnit and C_AreaPoiInfo and C_AreaPoiInfo.GetAreaPOIForMap then
        local okm, mid = pcall(C_Map.GetBestMapForUnit, "player")
        local oki, ids = false, nil
        if okm and mid then oki, ids = pcall(C_AreaPoiInfo.GetAreaPOIForMap, mid) end
        if oki and type(ids) == "table" then
            local W2 = C_UIWidgetManager
            for n, id in ipairs(ids) do
                if n > 30 then add("  ..."); break end
                local ok2, info = pcall(C_AreaPoiInfo.GetAreaPOIInfo, mid, id)
                if ok2 and type(info) == "table" then
                    local keys = {}
                    for k, v in pairs(info) do
                        local tv = type(v)
                        if tv == "string" or tv == "number" or tv == "boolean" then keys[#keys + 1] = k end
                    end
                    table.sort(keys)
                    local parts = {}
                    for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. tostring(info[k]) end
                    local secs = "n/a"
                    if C_AreaPoiInfo.GetAreaPOISecondsLeft then
                        local ok3, sl = pcall(C_AreaPoiInfo.GetAreaPOISecondsLeft, id)
                        secs = ok3 and tostring(sl) or "error"
                    end
                    add(string.format("poi %s | seconds left: %s | %s", tostring(id), secs, table.concat(parts, "; ")))
                    local setID = info.tooltipWidgetSet or info.widgetSetID
                    if setID and W2 and W2.GetAllWidgetsBySetID then
                        local ok4, widgets = pcall(W2.GetAllWidgetsBySetID, setID)
                        if ok4 and type(widgets) == "table" then
                            for _, w in ipairs(widgets) do
                                local wid = (type(w) == "table") and w.widgetID or w
                                add("    tooltip widget " .. tostring(wid) .. " of set " .. tostring(setID))
                                for _, getter in ipairs(WIDGET_GETTERS) do
                                    local g = W2[getter]
                                    if g then
                                        local ok5, wi = pcall(g, wid)
                                        if ok5 and type(wi) == "table" then
                                            local wk = {}
                                            for k, v in pairs(wi) do
                                                local tv = type(v)
                                                if tv == "string" or tv == "number" or tv == "boolean" then wk[#wk + 1] = k end
                                            end
                                            table.sort(wk)
                                            local wp = {}
                                            for _, k in ipairs(wk) do wp[#wp + 1] = k .. "=" .. tostring(wi[k]) end
                                            add("      " .. getter .. ": " .. table.concat(wp, "; "))
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    if GetNumWorldStateUI then
        add("world state entries: " .. tostring(GetNumWorldStateUI()))
        for i = 1, min(GetNumWorldStateUI() or 0, 20) do
            local r = { pcall(GetWorldStateUIInfo, i) }
            local parts = {}
            for k = 2, #r do parts[#parts + 1] = tostring(r[k]) end
            add("  world state " .. i .. ": " .. table.concat(parts, " | "))
        end
    end
    local W = C_UIWidgetManager
    if W then
        for _, setGetter in ipairs({ "GetTopCenterWidgetSetID", "GetBelowMinimapWidgetSetID", "GetObjectiveTrackerWidgetSetID" }) do
            local fn = W[setGetter]
            if fn then
                local ok, setID = pcall(fn)
                add(setGetter .. ": " .. tostring(ok and setID or "error"))
                if ok and setID and W.GetAllWidgetsBySetID then
                    local ok2, widgets = pcall(W.GetAllWidgetsBySetID, setID)
                    if ok2 and type(widgets) == "table" then
                        for _, w in ipairs(widgets) do
                            local id = (type(w) == "table") and w.widgetID or w
                            add("  widget " .. tostring(id) .. " type " .. tostring(type(w) == "table" and w.widgetType or "?"))
                            for _, getter in ipairs(WIDGET_GETTERS) do
                                local g = W[getter]
                                if g then
                                    local ok3, info = pcall(g, id)
                                    if ok3 and type(info) == "table" then
                                        local keys = {}
                                        for k, v in pairs(info) do
                                            local tv = type(v)
                                            if tv == "string" or tv == "number" or tv == "boolean" then keys[#keys + 1] = k end
                                        end
                                        table.sort(keys)
                                        local parts = {}
                                        for _, k in ipairs(keys) do parts[#parts + 1] = k .. "=" .. tostring(info[k]) end
                                        add("    " .. getter:gsub("Get", ""):gsub("WidgetVisualizationInfo", "") .. ": " .. table.concat(parts, "; "))
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return L
end

-- Everything needed to diagnose a problem, in one block that can be copied out of the game
local function Snapshot()
    local L = {}
    local function add(x) L[#L + 1] = x end
    add(string.format("BG Timers snapshot | game build %s | BG %s%s", tostring(GetBuildInfo and select(4, GetBuildInfo()) or "?"),
        tostring(curBG), forcedBG and " (forced)" or ""))
    add(string.format("start: %s | entered %ds ago | result recorded: %s | my side: %s",
        matchStart and string.format("%s, %ds ago", startSrc, floor(GetTime() - matchStart)) or "not seen",
        floor(GetTime() - enteredAt), tostring(matchOver), tostring(MySide())))
    for _, lm in ipairs(ReadLandmarks()) do
        add(string.format("marker #%d | %s | %s | icon %s", lm.i, lm.name, lm.desc, tostring(lm.tex)))
    end
    for _, str in ipairs(CollectStrings()) do add("score text | " .. str) end
    add("--- what this client provides ---")
    for _, l in ipairs(ProbeLines()) do add(l) end
    for i = 1, 40 do
        local n, _, _, _, _, e = UnitAura and UnitAura("player", i, "HELPFUL")
        if not n then break end
        add(string.format("buff | %s | %s", n, tostring(e and e > 0 and floor(e - GetTime()) or 0)))
    end
    add("--- battleground messages (oldest first) ---")
    for _, l in ipairs(db.log) do add(l) end
    return table.concat(L, "\n")
end

local logWin
local function ShowLog()
    if not logWin then
        local w = CreateFrame("Frame", "BGTimersLog", UIParent, BackdropTemplateMixin and "BackdropTemplate" or nil)
        w:SetSize(560, 380)
        w:SetPoint("CENTER")
        w:SetFrameStrata("DIALOG")
        w:SetMovable(true)
        w:EnableMouse(true)
        w:RegisterForDrag("LeftButton")
        w:SetScript("OnDragStart", w.StartMoving)
        w:SetScript("OnDragStop", w.StopMovingOrSizing)
        w:SetBackdrop({
            bgFile = "Interface\\DialogFrame\\UI-DialogBox-Background",
            edgeFile = "Interface\\DialogFrame\\UI-DialogBox-Border",
            tile = true, tileSize = 32, edgeSize = 32,
            insets = { left = 11, right = 12, top = 12, bottom = 11 },
        })
        tinsert(UISpecialFrames, "BGTimersLog")
        local t = w:CreateFontString(nil, "OVERLAY", "GameFontNormal")
        t:SetPoint("TOP", 0, -14)
        t:SetText("BG Timers log - press Ctrl+C to copy, then paste it to Claude")
        local x = CreateFrame("Button", nil, w, "UIPanelCloseButton")
        x:SetPoint("TOPRIGHT", -6, -6)
        local sf = CreateFrame("ScrollFrame", "BGTimersLogScroll", w, "UIPanelScrollFrameTemplate")
        sf:SetPoint("TOPLEFT", 18, -40)
        sf:SetPoint("BOTTOMRIGHT", -34, 16)
        local eb = CreateFrame("EditBox", nil, sf)
        eb:SetMultiLine(true)
        eb:SetAutoFocus(false)
        eb:SetFontObject(ChatFontNormal or GameFontHighlightSmall)
        eb:SetTextColor(1, 1, 1)
        eb:SetTextInsets(2, 2, 2, 2)
        eb:SetWidth(490)
        eb:SetHeight(300)
        eb:SetScript("OnEscapePressed", function(self) self:ClearFocus(); w:Hide() end)
        eb:SetScript("OnEditFocusLost", function(self) self:HighlightText(0, 0) end)
        -- never leave keyboard focus in a hidden box, or Enter stops opening the chat line
        w:SetScript("OnHide", function() eb:ClearFocus() end)
        x:SetScript("OnClick", function() eb:ClearFocus(); w:Hide() end)
        sf:SetScrollChild(eb)
        w.edit = eb
        logWin = w
    end
    local text = Snapshot()
    logWin.edit:SetText(text)
    local _, nl = text:gsub("\n", "")
    logWin.edit:SetHeight(max(300, (nl + 2) * 15))
    logWin:Show()
    logWin.edit:SetFocus()
    logWin.edit:HighlightText()
end

------------------------------------------------------------
-- Events / startup
------------------------------------------------------------
ev = CreateFrame("Frame")
ev:RegisterEvent("ADDON_LOADED")
ev:RegisterEvent("PLAYER_ENTERING_WORLD")
ev:RegisterEvent("ZONE_CHANGED_NEW_AREA")
ev:RegisterEvent("PLAYER_REGEN_DISABLED")    -- combat starts
ev:RegisterEvent("PLAYER_REGEN_ENABLED")     -- combat ends
-- Only channels that players cannot write to. Player-typed channels (raid warning,
-- raid, say, ...) must never be parsed, or anyone could fake a capture timer by
-- typing a message that looks like one.
ev:RegisterEvent("CHAT_MSG_BG_SYSTEM_NEUTRAL")
ev:RegisterEvent("CHAT_MSG_BG_SYSTEM_ALLIANCE")
ev:RegisterEvent("CHAT_MSG_BG_SYSTEM_HORDE")
ev:RegisterEvent("CHAT_MSG_RAID_BOSS_EMOTE")
ev:RegisterEvent("CHAT_MSG_MONSTER_YELL")
ev:RegisterEvent("CHAT_MSG_MONSTER_SAY")
ev:RegisterEvent("CHAT_MSG_MONSTER_EMOTE")

local debugOn = false
ev:SetScript("OnEvent", function(_, event, arg1, arg2)
    if event:find("^CHAT_MSG") then
        if X.Hidden(arg1) then                 -- unreadable: note it and check the map soon instead
            if X.Recording() then X.Record(event .. " : <hidden>") end
            if db and curBG then
                LogLine("--- " .. event:gsub("^CHAT_MSG_", "") .. ": text hidden by the client")
                nextSync = min(nextSync, GetTime() + 1)
                if not X.hiddenWarned then
                    X.hiddenWarned = true
                    print("|cff55ccffBG Timers:|r the client hid a battleground message; relying on the map for it.")
                end
            end
            return
        end
        if X.Hidden(arg2) then arg2 = "" end
        if X.Recording() then X.Record(event .. " : " .. tostring(arg2 or "") .. " : " .. tostring(arg1)) end
    end
    if debugOn and event:find("^CHAT_MSG") and select(2, IsInInstance()) == "pvp" then
        print("|cff55ccffBGT debug|r", event, arg1, arg2 or "")
    end
    if db and event:find("^CHAT_MSG") and (forcedBG or select(2, IsInInstance()) == "pvp") then
        LogMsg(event, arg1, arg2)
    end
    if event == "ADDON_LOADED" then
        if arg1 ~= ADDON then return end
        InitDB()
        if db.combatSwitched then db.mini, db.combatSwitched = false, false end   -- reloaded mid-fight
        local f = db.frame
        local s = db.mini and db.miniFrame or f
        frame:SetSize(s.w, s.h)
        frame:ClearAllPoints()
        frame:SetPoint(f.point, UIParent, f.relPoint or f.point, f.x, f.y)
        ApplyAppearance()
        PlaceMinimap()
        mm:SetShown(db.showMinimap)
        UpdateTitle()
        if db.shown then frame:Show() end
    elseif event == "PLAYER_ENTERING_WORLD" or event == "ZONE_CHANGED_NEW_AREA" then
        if db then DetectBG() end
    elseif event == "CHAT_MSG_BG_SYSTEM_ALLIANCE" then
        OnBGMessage(arg1, "Alliance")
    elseif event == "CHAT_MSG_BG_SYSTEM_HORDE" then
        OnBGMessage(arg1, "Horde")
    elseif event == "CHAT_MSG_MONSTER_YELL" or event == "CHAT_MSG_MONSTER_SAY"
        or event == "CHAT_MSG_MONSTER_EMOTE" or event == "CHAT_MSG_RAID_BOSS_EMOTE" then
        OnBGMessage(arg1, nil, arg2 or "")
    elseif event == "CHAT_MSG_BG_SYSTEM_NEUTRAL" then
        OnBGMessage(arg1, nil)
    elseif event == "PLAYER_REGEN_DISABLED" then
        if db and db.combatMini and curBG and not db.mini then
            SetMini(true)
            db.combatSwitched = true
        end
    elseif event == "PLAYER_REGEN_ENABLED" then
        if db and db.combatSwitched then SetMini(false) end
    end   -- any other event is ignored on purpose
end)

------------------------------------------------------------
-- Slash commands
------------------------------------------------------------
SLASH_BGTIMERS1 = "/bgt"
SLASH_BGTIMERS2 = "/bgtimers"
SlashCmdList["BGTIMERS"] = function(input)
    local cmd, arg = (input or ""):lower():match("^(%S*)%s*(%S*)")
    if cmd == "" or cmd == "toggle" then
        frame:SetShown(not frame:IsShown())
    elseif cmd == "config" or cmd == "options" or cmd == "settings" then
        ToggleConfig()
    elseif cmd == "record" then
        if arg == "clear" then db.record, X.rec.start = {}, nil end
        print("|cff55ccffBG Timers:|r recorded lines: " .. #(db.record or {}) .. (X.Recording() and " (recording now)" or ""))
    elseif cmd == "debug" then
        debugOn = not debugOn
        print("|cff55ccffBG Timers:|r debug " .. (debugOn and "ON - battleground chat lines will be printed" or "OFF"))
    elseif cmd == "map" then
        local lms = ReadLandmarks()
        print("|cff55ccffBG Timers:|r map markers (" .. #lms .. "):")
        for _, lm in ipairs(lms) do
            local kind = "base"
            for _, o in ipairs(AV_OBJ) do if lm.name:lower():find(o[1]:lower(), 1, true) then kind = o[2] end end
            local st, who = Classify(curBG or "", kind, lm)
            print(string.format("  #%d %s | %s | icon %s | read as: %s", lm.i, lm.name, lm.desc, tostring(lm.tex), st and (st .. (who and (" " .. who) or "")) or "unknown"))
        end
        local n = 0
        for _, L in pairs(db.learned or {}) do for _ in pairs(L) do n = n + 1 end end
        print("  learned icon meanings: " .. n)
    elseif cmd == "status" then
        local P = function(x) print("  " .. x) end
        print("|cff55ccffBG Timers status:|r")
        P("battleground: " .. (curBG and DEFS[curBG].name or "none") .. (forcedBG and " (forced)" or ""))
        P("match start: " .. (matchStart and string.format("seen via %s, %d:%02d ago", startSrc,
            floor((GetTime() - matchStart) / 60), floor((GetTime() - matchStart) % 60)) or "not seen (clock falls back to time since you entered)"))
        local n, s2 = 0, 0
        for _, t in pairs(timers) do n = n + 1; if t.static then s2 = s2 + 1 end end
        P(string.format("rows: %d (%d owned/destroyed)", n, s2))
        local lms = ReadLandmarks()
        local learned = 0
        for _, L in pairs(db.learned or {}) do for _ in pairs(L) do learned = learned + 1 end end
        P(string.format("map markers: %d, learned icon meanings: %d", #lms, learned))
        local si = scoreInfo
        P(string.format("score text read: Alliance %s, Horde %s", tostring(si.Alliance.res or si.Alliance.reinf or si.Alliance.flags or "no"),
            tostring(si.Horde.res or si.Horde.reinf or si.Horde.flags or "no")))
        P(string.format("saved messages: %d (use /bgt log), matches in history: %d", #db.log, #db.history))
        P("player side: " .. tostring(MySide()) .. ", result recorded: " .. tostring(matchOver))
    elseif cmd == "log" then
        if arg == "clear" then
            wipe(db.log)
            print("|cff55ccffBG Timers:|r message log cleared")
        elseif arg == "chat" then
            local text = Snapshot()
            print("|cff55ccffBG Timers log:|r")
            for line in (text .. "\n"):gmatch("(.-)\n") do print("  " .. line) end
        else
            ShowLog()
        end
    elseif cmd == "probe" then
        print("|cff55ccffBG Timers probe:|r")
        for _, l in ipairs(ProbeLines()) do print("  " .. l) end
    elseif cmd == "scores" then
        print("|cff55ccffBG Timers:|r score text the game reports:")
        for _, str in ipairs(CollectStrings()) do print("  " .. str) end
        local p = ParseScores(CollectStrings())
        for _, side in ipairs({ "Alliance", "Horde" }) do
            local q = p[side]
            print(string.format("  read as %s: resources %s/%s, bases %s, reinforcements %s, flags %s", side,
                tostring(q.res), tostring(q.max), tostring(q.bases), tostring(q.reinf), tostring(q.flags)))
        end
    elseif cmd == "layout" then
        if arg == "detailed" or arg == "compact" then
            db.layout = arg
            ApplyAppearance()
            print("|cff55ccffBG Timers:|r layout: " .. arg)
        else
            print("|cff55ccffBG Timers:|r use /bgt layout compact | detailed")
        end
    elseif cmd == "mini" then
        SetMini(not db.mini)
        frame:Show()
        print("|cff55ccffBG Timers:|r mini view " .. (db.mini and "on" or "off"))
    elseif cmd == "boss" then
        print("|cff55ccffBG Timers:|r target: " .. BossProbe())
        LogLine("boss probe: " .. BossProbe())
    elseif cmd == "score" and arg == "flip" then
        db.barFlip = not db.barFlip
        print("|cff55ccffBG Timers:|r score bar: " .. (db.barFlip and "left = Horde, right = Alliance" or "left = Alliance, right = Horde"))
    elseif cmd == "score" then
        local a, h = (input or ""):match("^%s*%S+%s+(%d+)%s+(%d+)")
        if curBG ~= "ab" then
            print("|cff55ccffBG Timers:|r /bgt score only applies in Arathi Basin")
        elseif a then
            abEst.Alliance, abEst.Horde = min(AB_WIN, tonumber(a)), min(AB_WIN, tonumber(h))
            tallyOn, lastTally = true, GetTime()
            print(string.format("|cff55ccffBG Timers:|r score set to Alliance %d, Horde %d - the estimate continues from here", abEst.Alliance, abEst.Horde))
        else
            print("|cff55ccffBG Timers:|r use /bgt score <alliance points> <horde points>, for example /bgt score 1200 800")
        end
    elseif cmd == "lock" then
        db.clickThrough = not db.clickThrough
        ApplyAppearance()
        print("|cff55ccffBG Timers:|r click-through " .. (db.clickThrough and "ON (type /bgt lock again, or use the minimap icon, to turn it off)" or "OFF"))
    elseif cmd == "history" then
        if arg == "clear" then
            db.history = {}
            print("|cff55ccffBG Timers:|r history cleared")
        else
            local H, tot = db.history or {}, {}
            for _, h in ipairs(H) do
                tot[h.bg] = tot[h.bg] or { win = 0, loss = 0, other = 0 }
                local k = (h.result == "win" or h.result == "loss") and h.result or "other"
                tot[h.bg][k] = tot[h.bg][k] + 1
            end
            print("|cff55ccffBG Timers history:|r " .. #H .. " matches")
            for _, id in ipairs(ORDER) do
                local t2 = tot[id]
                if t2 then print(string.format("  %s: %d won, %d lost%s", DEFS[id].name, t2.win, t2.loss,
                    t2.other > 0 and (", " .. t2.other .. " unfinished/unknown") or "")) end
            end
            for i = max(1, #H - 9), #H do
                local h = H[i]
                print(string.format("  %s  %s  %s  %s  (taken: %d yours / %d theirs)",
                    (date and h.date and h.date > 0) and date("%m/%d %H:%M", h.date) or "-", DEFS[h.bg].name,
                    h.result, Fmt(h.duration), h.ours or 0, h.theirs or 0))
            end
        end
    elseif cmd == "auras" then
        print("|cff55ccffBG Timers:|r your current buffs (name, seconds left):")
        for i = 1, 40 do
            local name, _, _, _, _, expires = UnitAura and UnitAura("player", i, "HELPFUL")
            if not name then break end
            print("  " .. name .. "  " .. ((expires and expires > 0) and floor(expires - GetTime() + 0.5) or 0))
        end
    elseif cmd == "sound" then
        local kinds = SOUND_KINDS
        local i = 0
        print("|cff55ccffBG Timers:|r playing test sounds: " .. table.concat(SOUND_KINDS, ", "))
        local was = db.sound
        db.sound = true
        local function nextOne()
            i = i + 1
            if kinds[i] then
                print("  " .. kinds[i])
                Alert(kinds[i])
                if C_Timer and C_Timer.After then C_Timer.After(1.5, nextOne) end
            else
                db.sound = was
            end
        end
        nextOne()
    elseif cmd == "clear" then
        if arg == "all" then wipe(timers) else ClearAll() end
    elseif cmd == "reset" then
        BGTimersDB = nil
        ReloadUI()
    elseif cmd == "bg" then
        if arg == "" or arg == "auto" then
            forcedBG = nil
        elseif arg == "off" or DEFS[arg] then
            forcedBG = arg
        else
            print("|cff55ccffBG Timers:|r use /bgt bg wsg | ab | av | dsi | off | auto")
            return
        end
        DetectBG()
    elseif cmd == "test" then
        local now = GetTime()
        local function T(key, label, icon, dur, elapsed, color, o)
            o = o or {}
            o.key, o.label, o.icon, o.color = key, label, icon, color
            o.start, o.duration = now - (elapsed or 0), dur
            timers[key] = o
        end
        local function Own(obj, kind, who, extra)
            local o = { static = true, owner = who, text = who:upper(), section = KIND_SECTION[kind], order = AV_ORDER[obj] or 99 }
            if extra then for k, v in pairs(extra) do o[k] = v end end
            timers["o:" .. obj] = { key = "o:" .. obj, label = obj, icon = ICON[kind], color = FC(who), start = now, duration = 0 }
            for k, v in pairs(o) do timers["o:" .. obj][k] = v end
        end
        local function Cap(obj, kind, capturer, owner, elapsed, verb)
            T("o:" .. obj, obj .. " - " .. capturer .. verb, ICON[kind], 240, elapsed, FC(capturer),
                { section = KIND_SECTION[kind], order = AV_ORDER[obj] or 99, owner = owner, capturer = capturer, fillUp = true })
        end
        -- Graveyards
        Own("Stormpike Aid Station", "graveyard", "Alliance")
        Cap("Snowfall Graveyard", "graveyard", "Alliance", "Horde", 100, " capturing")
        Cap("Iceblood Graveyard", "graveyard", "Horde", nil, 40, " capturing")
        Own("Frostwolf Graveyard", "graveyard", "Horde")
        -- Bunkers / towers
        Cap("Dun Baldar North Bunker", "bunker", "Horde", "Alliance", 150, " attacking")
        Own("Icewing Bunker", "bunker", "Alliance")
        timers["o:Stonehearth Bunker"] = { key = "o:Stonehearth Bunker", label = "Stonehearth Bunker", icon = ICON.bunker,
            color = COLOR.destroyed, start = now, duration = 0, static = true, destroyed = true, text = "DESTROYED",
            section = "bunkers", order = AV_ORDER["Stonehearth Bunker"] }
        Cap("Iceblood Tower", "tower", "Alliance", "Horde", 215, " attacking")
        Own("Tower Point", "tower", "Horde")
        -- Bosses
        timers["boss:Drek'Thar"] = { key = "boss:Drek'Thar", label = "Drek'Thar engaged", icon = ICON.boss,
            color = COLOR.Horde, start = now - 75, duration = 0, up = true, engaged = true, owner = "Horde",
            section = "bosses", order = BOSS_ORDER["Drek'Thar"], expireAt = now + 120, flashUntil = now + 10, hp = 64 }
        timers["boss:Vanndar Stormpike"] = { key = "boss:Vanndar Stormpike", label = "Vanndar Stormpike alerted",
            icon = ICON.boss, color = COLOR.Alliance, start = now, duration = 0, up = true, dim = true,
            owner = "Alliance", section = "bosses", order = BOSS_ORDER["Vanndar Stormpike"], expireAt = now + 60 }
        print("|cff55ccffBG Timers:|r sample Alterac Valley rows added. Shift-click Clear (or /bgt clear all) removes them.")
    else
        print("|cff55ccffBG Timers commands:|r")
        print("  /bgt - show/hide window")
        print("  /bgt config - settings")
        print("  /bgt clear - clear countdowns (keeps owned/destroyed rows); /bgt clear all clears everything")
        print("  /bgt test - add sample timers to preview the window")
        print("  /bgt bg wsg|ab|av|dsi|off|auto - force a battleground (for testing)")
        print("  /bgt sound - play each alert sound once to test them")
        print("  /bgt status - what the addon currently sees (start source, rows, scores)")
        print("  /bgt log chat - print that snapshot into chat instead of a window")
        print("  /bgt probe - show which map and score functions this client has (for troubleshooting)")
        print("  /bgt log - copyable snapshot of messages, markers and buffs (send to Claude when something is wrong)")
        print("  /bgt history - win/loss record; /bgt history clear")
        print("  /bgt scores - show the score text the game reports")
        print("  /bgt score flip - swap which side of the top score bar is Alliance")
        print("  /bgt score <alliance> <horde> - set the Arathi Basin score estimate from what you see")
        print("  /bgt lock - toggle click-through (mouse ignores the window)")
        print("  /bgt layout compact|detailed - row style")
        print("  /bgt mini - switch the mini view on/off")
        print("  /bgt boss - show what the game lets us read about your target (use on a boss)")
        print("  /bgt map - list the map markers the game reports (for troubleshooting)")
        print("  /bgt auras - list your buffs and time left (to find the start-countdown buff)")
        print("  /bgt debug - print raw battleground chat lines (to diagnose missing timers)")
        print("  /bgt record - lines recorded from unknown battlegrounds; /bgt record clear")
        print("  /bgt reset - wipe all saved settings and reload")
    end
end
