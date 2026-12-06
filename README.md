# BG Timers

<img src="BGTimers-logo.png" alt="BG Timers logo" width="120">

Battleground timers for **WoW Forever** (Classic Era based). A small, resizable window that keeps track of what's about to happen in your battleground, so you don't have to count in your head.

## Battlegrounds

- **Warsong Gulch**: flag return and respawn timers, capture score
- **Arathi Basin**: 60-second countdowns on contested bases, base owners, score and estimated time to win
- **Alterac Valley**: graveyard, tower and bunker countdowns, mines, destroyed objectives, boss alerts

## Features

- Compact mini view for combat
- Alliance (blue) and Horde (red) color-coded rows, with warnings as timers run low
- Sounds, banners and themes
- Per-battleground and per-timer settings
- Match history and a minimap button

## Install

1. Download the latest zip from the Releases page.
2. Extract it so the `BGTimers` folder ends up in `World of Warcraft/_forever_/Interface/AddOns/`.
3. Restart the game.

Type `/bgt` to open the window, or `/bgt help` for the commands.

## Status

Work in progress. Some features, including boss detection and parts of the Arathi score board, haven't been fully confirmed in the live game. If a timer looks wrong or you get an error, open an issue and say which battleground and what you saw.

## Development

Tests run on LuaJIT with a fake WoW API:

```
luajit tests/harness.lua BGTimers.lua
```

## License

MIT. See [LICENSE](LICENSE).
