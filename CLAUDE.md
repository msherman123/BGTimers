# BG Timers - World of Warcraft "Forever" (Classic Era based) battleground timer addon

Owner: Michael. Single-file Lua 5.1 addon: `BGTimers/BGTimers.lua` (~3600 lines) + `BGTimers/BGTimers.toc`.
Current version: 1.9.2. SavedVariables: `BGTimersDB`. Slash command: `/bgt` (help: `/bgt help`).

## Folders and backup
- **Edit here (main folder):** `D:\Projects\BGTimers`. `BGTimers.lua` and `BGTimers.toc` sit at the top level.
- **Mirror (live addon the game loads):** `C:\Program Files (x86)\World of Warcraft\_forever_\Interface\AddOns\BGTimers`. After editing, copy
  only the changed `BGTimers.lua` / `BGTimers.toc` / `BGTimers-icon.tga` there. `CLAUDE.md`, `tests/`, the logo PNG
  and the post page stay in the main folder.
- **Icon (1.8.3)**: `BGTimers-icon.tga` (64x64, 32-bit uncompressed) is the stopwatch logo, used for the minimap button, the
  .toc `IconTexture` and the clock rows. It must ship in the zip. UNVERIFIED in the live client.
- **Git:** local repository in `D:\Projects\BGTimers`.
- Before editing, compare the main and live files. If they differ, ask the owner which is correct before copying either way.

## Standing rules from the owner (follow these)
- **Make no code changes unless he specifically tells you to.** When he reports a problem or asks a question, diagnose and explain first, propose the change, and wait for a go-ahead ("do it", "fix it", "yes, make those changes").
- Alliance = **blue**, Horde = **red**. Never revert this.
- `## Interface: 16001` in the .toc (the Forever client). Keep it.
- Bump `## Version:` in the .toc on every delivered build.
- Be honest that nothing can be tested in the real client from here; say what is verified (mock tests) and what is a guess.

## What it does
Small resizable window with sections, icons, clearable rows, per-BG and per-timer settings, minimap clock icon, sounds,
banners, themes, compact/detailed layout, mini view (`/bgt mini` or the -/+ header button), match history, message log.
- **Look (1.7.0, both views)**: flat dark panel with 1px border (`db.classic` restores the old full-window border); header with
  BG name + match clock and a score/totals strip (second line if it does not fit); `clear`, gear, `-`/`+`, `x` buttons and the resize
  grip only on mouseover; engaged bosses are pinned banners with health bar and pulsing border; rows have faction stripe, name, gray
  status word, fixed timer column; soft color at 30s, yellow pulse at 10s; a finished capture lingers 3s flashing the winner's color
  (`finished` table). Short names and wording live in `ShortName`/`Words`. Mini view: no section headers, shrinks to fit up to
  `db.miniFrame.h`.
- **1.8.0**: full-view section headers are small gray titles with A/H/lost count chips; held objectives are slim dot rows (`db.slim`);
  AB has a two-color score board with winner time that replaces the two score rows when both scores are known; row/banner tooltips;
  `db.autoHide` (on) hides on leaving a BG; `db.combatMini`
  (off) switches to mini in combat. Edge snapping was declined by the owner.
- New helpers live in the table `X`: the main chunk is at Lua's 200-local limit, so add new things to a table, not new locals.
- **No chat sending (1.8.2)**: the live client blocks addons from posting to battleground chat (owner saw "the client blocked
  the addon from posting", and a pre-filled chat line would not send). Posting and the announce option were removed. Do not re-add.
- **No combat log (1.8.2)**: Register/UnregisterEvent for it raised ADDON_ACTION_FORBIDDEN in the live client. Do not re-add.
- Chat text can be "secret" (seen in BugGrabber, AV, 2026-11-29): `X.Hidden` skips it and brings the map read forward.
  Never touch chat arguments before that check.
- **Warsong Gulch**: flag return/respawn timers, capture score.
- **Arathi Basin**: contested-base countdown (60s), base owners, Score section: real scores from the top status bar widget
  plus time-to-win using the rate for bases held (1->0.83/s, 2->1.11/s, 3->1.67/s, 4->3.33/s, 5->30/s; win at 2000).
  Fallbacks: tally estimated from bases held since match start (shown with "~"), or rates only when joined late.
  `/bgt score flip` swaps which side of the bar is Alliance (assumed left = Alliance, UNVERIFIED), `/bgt score <a> <h>` sets a manual score.
- **Alterac Valley**: graveyard/tower/bunker countdowns (300s default - the owner's server), mines, destroyed rows, boss rows.
  Bosses: a yell only gives a quiet "alerted" row; "engaged" needs the boss seen fighting (target, focus, mouseover, nameplate,
  raid member's target). Generals use the loud sound, captains a quieter one. Late join: state read from map area POIs.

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
LuaJIT with a fake WoW API (covers boss detection, the mini view, header strip, banners, wording and finished captures):
```
luajit tests/harness.lua BGTimers.lua
```
Prints PASS/FAIL per check and ends with "FAILS: n". Add checks for new features.
The older Python (lupa) suite (`tests/test_bgt.py`, `requirements.txt`) is not in this folder, and Python was not found on this PC.
Deliver builds as `BGTimers.zip` containing the `BGTimers/` folder (drop into `World of Warcraft/_classic_era_/Interface/AddOns/`).

## Darkspear Islands (added in 1.9.0, not yet seen working in the live client)
Key `dsi`: 60s base countdowns and owners, score board with NO time to win (owner had it hidden in 1.9.1: bases-only
projections were far off in replays because flags give a large share of points), flag row (carrier, value, "next capture wins", DROPPED counting up from the drop (1.9.2), 20s respawn then
"ANY MOMENT"). Contested bases pay nobody, so counts come from `abOwner`, not the rows.
TEMPORARY recorder (`X.Record*`, `db.record`, `/bgt record`): records Darkspear and unrecognized battlegrounds by itself;
the owner plays, `/reload`s, and you read `BGTimersDB.record`. Still wanted: flag value with 4 bases (owner wants it blank
until seen) and more unclaimed dropped flags (a reset countdown waits for 1-2 more samples). Remove the recorder before the next public release.

Measured from three recorded matches (2026-12-07):
- Zone `Darkspear Islands`; bases and "Darkspear Flag" confirmed as map markers (`Neutral`, `Contested`, `<Side> Controlled`).
- Messages: `<name> has assaulted the <base>!`, `The <Side> has taken control of the <base>!`, `<name> has defended the <base>!`,
  `<name> has taken the flag!`, `The flag has been dropped!` (carrier's side), `<name> has captured the flag!`, `The flag has been reset.`,
  `The <Side> has gathered <n> resources, and is near victory!` (ignored; seen at ~1600)
- Capture 60s (16 of 16). Flag reset 20-25s after a capture (23 samples). Score widget 7467, left = Alliance, max 2000.
- Points per ~2s tick by bases held: 2, 3, 4, 50. Flag value: 75 (1 base), 85 (2), 100 (3), 4 unseen (leave blank).
  Match 3 confirmed 75/85 over 7 captures; a base being taken pays nobody for the flag value either.
- No start announcement seen. An unclaimed dropped flag reset 11.5s after the drop (1 sample);
  other drops were re-taken within 1-3s, once by the enemy side (flag can be picked up by either side).
- Contested icons (A/H): Cove 147/149, Tower 152/154, Camp 32/34, Ruins 218/219.

## Open items / unverified
1. AV "under attack" Herald line once produced no countdown in the live client though it works in the harness. Ask for `/bgt log chat` right after one.
2. AB score bar side order (left = Alliance) unconfirmed; base counts from widget 1645 not yet used.
3. Owner mentioned "some minor issues with timers showing up" and graveyard timers not inline with the real capture (fixed the 240s->300s default); details not collected yet.
4. Eye of the Storm not implemented (unknown whether Forever has it).
5. Boss detection by sight is UNVERIFIED in the live client (values may be hidden). Ask for `/bgt boss` while targeting a fighting
   boss, and `/bgt log chat` after a pull to get the real yell wording.
6. Diagnostic commands for the owner: `/bgt probe`, `/bgt log`, `/bgt log chat`, `/bgt status`, `/bgt map`, `/bgt debug`, `/bgt test`, `/bgt boss`.
7. The 1.7.0 look has not been seen in the real client (including the gear icon texture `Interface\Buttons\UI-OptionsButton`).
8. UNVERIFIED in the live client: StatusBar reverse fill
   (Horde side of the AB board), and tooltips.
