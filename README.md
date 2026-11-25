# NavHUD

A ComputerCraft program for the CC: AR mod: AR-goggle navigation through a
graph of waypoints you record by walking, plus a base radar (Advanced
Peripherals Player Detector). Player documentation: [docs/NAVHUD.md](docs/NAVHUD.md).

## Layout
| Path | What |
|---|---|
| `src/` | The program as it runs on the computer: `navhud.lua` (entry point: peripherals, commands, drawing), pure logic modules `navlib.lua` (graph, routing), `radarlib.lua` (zones, trust, alerts, demo), `sitelib.lua` (sites = zones, per-site names), `hudcfg.lua` (HUD settings and layout), `visitlib.lua` (visit log), plus `navstore.lua` (safe file writes, loading, backups) and `startup.lua`. Tunables are the `C` table at the top of `navhud.lua`. |
| `tests/navtest.lua`, `tests/*test.lua` | Unit tests for the pure modules. Also installed on the computer (run `navtest` etc. in game). |
| `tests/sim/` | Headless simulation: a fake CC environment (`mockcc.lua`, `mock_sched.lua` = CC's event/parallel model, AR controller, chat box, player detector) and full-program scenarios `scen*.lua`. |
| `tests/sim/fixtures/` | Copies of real graph / radar files used by some scenarios, and `hud_golden.txt` (the baseline HUD, see `scen17.lua`). |
| `tests/run_all.py` | Runs everything. |
| `install.ps1` | Copies the program into a computer folder. |
| `archive/` | Old one-off capability tests (not installed). |

## Test
```
python tests/run_all.py            # everything
python tests/run_all.py scen3 -v   # one test, full output
```
The first run creates `.venv` with `lupa` (real Lua 5.1 / LuaJIT). Every run
works on a fresh copy in a temp folder; tests never touch a Minecraft folder.

## Install
```
powershell -ExecutionPolicy Bypass -File install.ps1 -WhatIf     # dry run
powershell -ExecutionPolicy Bypass -File install.ps1             # default computer folder
powershell -ExecutionPolicy Bypass -File install.ps1 -ComputerDir <folder>
```
It copies `src/*.lua`, `docs/NAVHUD.md` and the in-game tests. It never
touches data files (`nav.db*`, `radar.db*`, `hud.cfg*`, `visits.db*`) and checks
their hashes before and after. Overwritten files are backed up to
`install-backups/<timestamp>/` (gitignored). Then restart NavHUD in game
(Ctrl+T, then `navhud`, or reboot the computer).
