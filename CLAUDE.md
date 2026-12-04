# BG Timers - World of Warcraft "Forever" (Classic Era based) battleground timer addon

Owner: Michael. Single-file Lua 5.1 addon: `BGTimers/BGTimers.lua` (~2600 lines) + `BGTimers/BGTimers.toc`.
Current version: 1.4.3. SavedVariables: `BGTimersDB`. Slash command: `/bgt` (help: `/bgt help`).

## Folders and backup
- **Edit here (live addon, working copy):** `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\BGTimers`
- **Mirror:** `D:\Projects\BGTimers`. After editing, copy the changed live files here. `BGTimers.lua` and `BGTimers.toc` sit at the top level; `CLAUDE.md` lives only here.
- **Git backup:** local repository in `D:\Projects\BGTimers`.
- Before editing, compare the live and mirror files. If they differ, ask the owner which is correct before copying either way.

## Standing rules from the owner (follow these)
- **Make no code changes unless he specifically tells you to.** When he reports a problem or asks a question, diagnose and explain first, propose the change, and wait for a go-ahead ("do it", "fix it", "yes, make those changes").
- Alliance = **blue**, Horde = **red**. Never revert this.
- `## Interface: 16001` in the .toc (the Forever client). Keep it.
- Bump `## Version:` in the .toc on every delivered build.
- Be honest that nothing can be tested in the real client from here; say what is verified (mock tests) and what is a guess.

## What it does
Small resizable window with sections, icons, clearable rows, per-BG and per-timer settings, minimap clock icon, sounds,
banners, themes, compact/detailed layout, match history, message log.
- **Warsong Gulch**: flag return/respawn timers, capture score.
- **Arathi Basin**: contested-base countdown (60s), base owners, Score section: real scores from the top status bar widget
  plus time-to-win using the rate for bases held (1->0.83/s, 2->1.11/s, 3->1.67/s, 4->3.33/s, 5->30/s; win at 2000).
  Fallbacks: tally estimated from bases held since match start (shown with "~"), or rates only when joined late.
  `/bgt score flip` swaps which side of the bar is Alliance (assumed left = Alliance, UNVERIFIED), `/bgt score <a> <h>` sets a manual score.
- **Alterac Valley**: graveyard/tower/bunker countdowns (300s default - the owner's server), mines, destroyed rows, boss rows.
  A boss yell is treated as "engaged" (combat log only sees nearby fights). Late join: state read from map area POIs.

## Architecture (BGTimers.lua)
Locals at the top: `db, curBG, timers, dismissed, abOwner, avOwner, scoreInfo, abEst, seenState ...`.
Order of blocks: COLOR/THEMES -> DEFS (per-BG timer definitions with default durations) -> SECTION_ORDER ->
helpers (Fmt, Notify, LogLine, CollectStrings, ReadScoreBar, ParseScores, CountBases, TallyScores, UpdateScores) ->
map block (ReadAreaPOIs, Classify, ICON_MEANING, SyncLandmarks) -> OnBGMessage -> Tick (every 0.1s) -> BuildList ->
row drawing (MakeRow/DrawRow) -> minimap button -> BuildConfig (options window) -> snapshot/log -> slash handler.
`timers[key]` rows have fields: static/up/duration/section/order/owner/capturer/fillUp/conflict/approx/dim/destroyed/engaged.
Keys: `b:<base>` (AB), `o:<objective>` (AV), `boss:<name>`, `score:<side>`.

## Client facts (this client lacks many classic APIs - verified with /bgt probe)
- MISSING: GetNumMapLandmarks, GetMapLandmarkInfo, GetNumWorldStateUI, GetWorldStateUIInfo, UnitAura.
- PRESENT: C_Map, C_AreaPoiInfo (GetAreaPOIForMap/Info; GetAreaPOISecondsLeft returns nil), C_UIWidgetManager, C_PvP, GetBattlefieldWinner.
- Map ids: AV 1459, AB 1461. AV POI descriptions: "Alliance Controlled", "Horde Controlled", "In Conflict", "Destroyed". AB: "Uncontrolled" at start.
- AB score = DoubleStatusBar widget 7467 in the top-center set (leftBarValue/rightBarValue, max 2000). Widget 1645 (type 14) is probably base icons per side.
- Only trusted chat events are used (BG system messages; NPC yells from "Herald" and the bosses) so players cannot spoof timers.
- AV icon meanings observed: graveyard 4 = Alliance capturing, 14 = Horde capturing, 15 = Alliance held, 13 = Horde held; bunker 12 = Horde attacking; tower 9 = Alliance attacking; mine 3 = Alliance, 2 = Horde; destroyed 55.
- Real-client behavior of several guesses is still unverified (see Open items).

## Testing
Lua is tested with a mocked WoW API in Python (lupa):
```
pip install -r requirements.txt
python3 tests/test_bgt.py        # prints PASS/FAIL per check, ends with "FAILS: n"
```
The harness appends a hook that exposes locals (`BGT = {timers, Tick, list=BuildList, ...}`), mocks `GetTime` with `ADV(seconds)`, and uses
helpers `fresh(zone)`, `ev(lua, event, ...)`, `slash(lua, cmd)`, `entries(lua)`. When behavior intentionally changes, update the matching tests.
Also syntax-check with Lua 5.1: `from lupa.lua51 import LuaRuntime` and `loadstring(source)`.
Deliver builds as `BGTimers.zip` containing the `BGTimers/` folder (drop into `World of Warcraft/_classic_era_/Interface/AddOns/`).

## Open items / unverified
1. AV "under attack" Herald line once produced no countdown in the live client though it works in the harness. Ask for `/bgt log chat` right after one.
2. AB score bar side order (left = Alliance) unconfirmed; base counts from widget 1645 not yet used.
3. Owner mentioned "some minor issues with timers showing up" and graveyard timers not inline with the real capture (fixed the 240s->300s default); details not collected yet.
4. Eye of the Storm not implemented (unknown whether Forever has it).
5. Boss rows: a yell now counts as engaged; resets/mid-fight yells can cause false rows.
6. Diagnostic commands for the owner: `/bgt probe`, `/bgt log`, `/bgt log chat`, `/bgt status`, `/bgt map`, `/bgt debug`, `/bgt test`.
