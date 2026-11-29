# NavHUD

A ComputerCraft program for the CC: AR mod: AR-goggle navigation through a
graph of waypoints you record by walking, plus a base radar (Advanced
Peripherals Player Detector). Player documentation: [docs/NAVHUD.md](docs/NAVHUD.md).

## Layout
| Path | What |
|---|---|
| `src/` | The program as it runs on the computer: `navhud.lua` (entry point: peripherals, commands, drawing), pure logic modules `navlib.lua` (graph, routing), `radarlib.lua` (zones, trust, alerts, demo), `sitelib.lua` (sites = zones, per-site names), `hudcfg.lua` (HUD settings and layout), `visitlib.lua` (visit log), plus `navstore.lua` (safe file writes, loading, backups). Tunables are the `C` table at the top of `navhud.lua`. NavHUD is also the base status hub: its files live in `../status_hub/` (`hubapp.lua`, `hubui.lua`, `hublib.lua`) and `../libs/` (`notify.lua`, `ButtonManager.lua`); see `../status_hub/README.md`. |
| `tests/navtest.lua`, `tests/*test.lua` | Unit tests for the pure modules. They also run in game if you copy them to the computer (`navtest` etc.). |
| `tests/sim/` | Headless simulation: a fake CC environment (`mockcc.lua`, `mock_sched.lua` = CC's event/parallel model, AR controller, chat box, player detector) and full-program scenarios `scen*.lua`. |
| `tests/sim/fixtures/` | Copies of real graph / radar files used by some scenarios, and `hud_golden.txt` (the baseline HUD, see `scen17.lua`). |
| `tests/run_all.py` | Runs everything (copies the hub files from `../status_hub/` and `../libs/` too). `scen20` is the hub inside NavHUD (alerts panel, `!alerts` / `!ack`, trust, idle, no modem); `scen21`-`scen23` check that NavHUD runs without `hubapp.lua` / `notify.lua` and leaves `hub_state` untouched, and that a crash is saved. |


## Test
```
python tests/run_all.py            # everything
python tests/run_all.py scen3 -v   # one test, full output
```
The first run creates `.venv` with `lupa` (real Lua 5.1 / LuaJIT). Every run
works on a fresh copy in a temp folder; tests never touch a Minecraft folder.

## Install
NavHUD is installed and kept up to date by the base updater (the
`computercraft` repo's `README.md`): put the updater's `startup.lua` on the
computer, reboot and choose `navhud`. It downloads the seven files in `src/`
and the hub files (`notify.lua`, `ButtonManager.lua`, `hublib.lua`,
`hubapp.lua`, `hubui.lua`), and never touches the data files (`nav.db*`,
`radar.db*`, `hud.cfg*`, `visits.db*`, `basehub.cfg`, `hub_state*`). The updater also starts NavHUD at boot and restarts it 5 s
after a crash.
