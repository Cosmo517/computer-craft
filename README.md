# ComputerCraft base programs

CC:Tweaked programs for the base. Each computer runs one of them, and keeps
it up to date itself from this repo's `release` branch.

| Program | Files the updater keeps up to date | Downloaded once, never overwritten | Data it never touches |
|---|---|---|---|
| `wool_farm` | wool_farm.lua, ButtonManager.lua, notify.lua | wool.cfg | chest_wool_data, activity_log.dat, ui_state.dat, basehub.cfg |
| `super_smelter` | super_smelter.lua, notify.lua | smelter.cfg | smelter_setup, smelter_stats, smelter_state, smelter.log, basehub.cfg |
| `player_info` | player_info.lua, notify.lua | player_info.cfg | player_data.txt, marks.txt, basehub.cfg |
| `navhud` (also the status hub) | navhud.lua, navlib.lua, navstore.lua, radarlib.lua, sitelib.lua, hudcfg.lua, visitlib.lua, hubapp.lua, hubui.lua, hublib.lua, notify.lua, ButtonManager.lua | | nav.db, radar.db, visits.db, hud.cfg, basehub.cfg, hub_state |
| `tree_farm` (turtle) | tree_farm.lua, notify.lua | tree_farm.cfg | tree_farm_setup, tree_farm_state, basehub.cfg |

Every program sends base alerts (`notify.lua`) to the status hub, which runs
inside NavHUD (goggles, chat and an optional monitor). Docs per program:
`status_hub/README.md` (the hub, alerts, moving from the old hub computer),
`navhud/README.md`, `tree_farm/README.md` (the farm, GPS hosts and turtle
setup). There is no separate `status_hub` program any more: a computer still
set to it says `status_hub is not in the manifest.` and keeps running its
installed old hub until you retire it (`status_hub/README.md`, "Moving from a
hub computer").

| Path | What |
|---|---|
| `updater/startup.lua` | the updater: one file, the same for every program |
| `manifest.lua` | which files each program needs, and the released versions (data only) |
| `tools/release.ps1` | releases `main` to the computers |
| `updater/tests/`, `tools/tests/` | tests and the simulated computer (not shipped) |

## Install on a computer

On the computer (HTTP must be enabled in the CC:Tweaked config; it is by default):

    wget https://raw.githubusercontent.com/Cosmo517/computer-craft/release/updater/startup.lua startup.lua
    reboot

The `release` branch exists only after the first release (see Release);
until then this URL has nothing to fetch.

`wget` will not overwrite a file: on a computer that already has a
`startup.lua` (for example an older hand-made one), run `rm startup.lua` first.
Also remove a **file** named `startup` (no extension): CC runs that instead
of `startup.lua`, so the updater would never start. A **folder** named
`startup` is fine to keep (CC runs its scripts after `startup.lua`), but while
it exists the updater cannot update itself and says so.

At the first boot it lists the programs; type the number or the name. The
choice is saved in `update.cfg`; delete that file to choose again. Then, at
every boot:

1. It downloads `manifest.lua`. A file is downloaded only if it is missing or
   its `-- version: N` line differs from the manifest (so with nothing new,
   only the manifest is downloaded). The first boot, and the first boot after
   the branch changed, compare every file instead (see Testing on main).
2. Every download is checked before anything is replaced. Program files must
   be valid Lua; configs must be valid Lua that returns a table. From
   `release`, each file must also have the version and the exact size the
   manifest says. If any check fails, nothing changes this boot (GitHub can
   serve an old file for about 5 minutes after a release; the next boot gets
   it). A download whose connection breaks is reported by CC as failed.
3. Replaced files are kept, one backup each, in `.update/old/` (`ls` hides
   dot folders: `cd .update/old`). A reboot or a full disk part-way never
   leaves the computer unable to start: the next boot finishes the update.
4. Only for a program that sends alerts, when the update succeeded and there
   is no `basehub.cfg`: the alert setup gate (see Base alerts below).
5. It runs the program. If the program stops with an error it is restarted
   after 5 s; Ctrl+T (or the program ending normally) stops it. Updates are
   checked at boot only: reboot to update.

Offline, HTTP disabled, a bad manifest or a failed check: it says why, waits
5 s so you can read it (a key skips the wait; programs that clear the screen
would hide it), and starts the installed copy. If the program is not
installed yet it retries every 30 s (Ctrl+T cancels). A download that does
not answer is given up after 20 s.

Ctrl+T stops a running program at once: `wool_farm` prints `wool_farm
stopped.` and `player_info` prints `player_info stopped.`, both a normal exit,
so the updater does not restart them. Any other error is sent as an alert
("Wool farm crashed", "Player Info crashed") and the program is restarted.

### Switching an existing computer to the updater

A computer set up by hand keeps its data files, but its program files are
replaced by the released ones, even ones with the current version header.
Before you switch:

- **Wool farm:** note the three chest names in its old `wool_farm.lua`
  (`retrieveChestName`, `depositChestName`, `shearsChestName`) and write them
  into `wool.cfg` first (`edit wool.cfg`, see below). Otherwise the updater
  creates a blank `wool.cfg` and the farm will not start until you fill it in.
- Copy any hand edits you want to keep somewhere safe.

When the updater replaces a file it did not install itself, it keeps that
original for good in `.update/orig/` (later backups go to `.update/old/`) and
says so. This also holds if you first chose the wrong program and then the
right one: a file counts as the updater's only once the updater has written
it (or found it identical). When it creates a missing config that must be
filled in (`wool.cfg`) for a program that was already installed, it says so
too; `smelter.cfg` and `player_info.cfg` work as shipped and are only listed
among the new files. Both notices stay on screen for
20 s (a key skips the wait), and are shown again if a reboot interrupted the
update.

A new `wool.cfg` is blank, so after those 20 s the farm stops at once and says
which chests to fill in; it does not touch any chest or its data until then,
and it is not restarted. Fill in `wool.cfg` and reboot (or run `wool_farm`).

Config and data files are never overwritten. `wool.cfg`, `smelter.cfg` and
`player_info.cfg` are downloaded only when missing (delete one to get the
shipped one back). The shipped configs hold only blank or generic settings,
never one base's setup: `wool.cfg` has no chest names, `smelter.cfg` leaves
its peripherals unset (the first run asks) and has vanilla fuel and item
lists, `player_info.cfg` finds its peripherals automatically.
`basehub.cfg` is never downloaded or overwritten; the updater only helps
create it (next section).

The updater updates itself the same way; the new copy runs from the next boot.

## Base alerts (basehub.cfg)

Every program sends alerts to the status hub in NavHUD with the channel and
key in `basehub.cfg`, for example `{ channel = 4210, key = "change-me" }`. Use
the **same** channel and key on **every** computer, and give each an ender (or
wireless) modem on a side (a turtle: equipped). Without the file the defaults
apply (channel 4210, no key). Details, hardware and the in-game checks:
`status_hub/README.md`.

**Setup gate.** After a boot whose update succeeded, a program that sends
alerts (`basehub = true` in `manifest.lua`: all of them) shows, when there is
no `basehub.cfg`:

    Base alerts are not set up
    (no basehub.cfg).
    Enter: set up now    N: never ask here
    Skipping in 20 s.

- **Enter:** asks `Channel [4210]:` (a whole number 0-65534) and `Key (any
  word, Enter for none):` (at most 32 characters; no key means anyone on the
  channel can send alerts), shows them, `Save? (Y/n)`; `n` asks both again.
  The file is written whole (a power cut never leaves half of one), then the
  program starts.
- **N:** never asks on this computer again (`.update/nobasehub`).
- **Nothing for 20 s:** the program starts and the gate shows again at the
  next boot, so an unattended reboot waits at most 20 s.
- Offline boots, failed updates and an existing `basehub.cfg` never show it.
  A `basehub.cfg` that is not a `{ ... }` table is reported (`basehub.cfg is
  broken`) and left alone.

**Changing it:** stop the program (Ctrl+T), run `startup basehub`, then
reboot. It shows the current values (Enter keeps each, even a hand-written
key the questions would not accept; a lone `-` empties the key), and only when
you answer yes at Save copies the old file to `basehub.cfg.old` and writes the
new one. Keeping both values leaves the file exactly as it is. It needs no network and does not
run the program. It also turns the gate back on after `N`. By hand: `edit
basehub.cfg`.

**Computers installed before this release** run the old updater at their
first boot after it: that boot installs the new programs and the new updater
(`The new updater runs from the next boot.`) and runs with the existing
`basehub.cfg` or the defaults. The gate appears from the second boot. So on
each sender: reboot, let it start, hold Ctrl+T, run `startup basehub` and
enter the base's channel and key, reboot (or reboot twice and press Enter at
the gate). The full order for moving the hub into NavHUD is in
`status_hub/README.md`, "Moving from a hub computer".

**A computer with a folder named `startup`** never updates `startup.lua`, so it
has neither the gate nor `startup basehub`: write `basehub.cfg` by hand
(`edit basehub.cfg`), then reboot.

What each program sends (the hub merges repeats; nothing is sent on Ctrl+T):

| Program | Alerts |
|---|---|
| `super_smelter` (`smelter`) | Chest missing, Out of fuel, Output chest full (critical while items are queued), Output chest low, Furnaces waiting for fuel, Unknown fuel, Jam cleared, Furnaces disconnected, Smelter error / failed to start. Checked every 5 s, raised after 10 s. While paused: no fuel, waiting or full-output critical |
| `wool_farm` (`wool`) | Not configured, Waiting for chests (after 30 s), Out of shears, Shears low, Wool storage full, No space for wool, Wool <action> failed, Wool save failed, Rebalance failed, Shear refill failed, Failed to start, Crashed |
| `player_info` (`players`) | Player Info stopped (bad config), Device missing (after 30 s), `<name>` joined / left (History only), Player Info crashed |
| `tree_farm` | Turtle blocked, chest problems, No GPS fix, GPS inconsistent, Out of fuel, Out of saplings, Turtle outside farm: see `tree_farm/README.md` |
| `spruce_farm` | the same, from a `tree_farm` turtle set up as a spruce farm: see `tree_farm/README.md` section 7 |
| `navhud` | its own alerts: `status_hub/README.md` |

Wool shears: after restocking, "Out of shears" can take about 1 min to change
and "Shears low" up to 10 min to clear (the shears are checked once per refill
cycle: every minute while out, otherwise every 10 minutes). "Wool storage
full" means a nearly full main chest that no empty chest can relieve: connect
an empty chest, then tap Scan; it clears after two clean rebalance passes.

## Wool farm chests (wool.cfg)

The retrieve, deposit and shears chests are set in `wool.cfg`. It ships
blank; type each chest's peripheral name between the quotes. To find a name:

- right-click the chest's wired modem: chat shows the name. That click turns
  the modem on or off: on a modem that is already on (lit red), the click
  **disconnects** the chest (chat says it was disconnected). Right-click it
  once more to connect it again, and check that chat says connected.
- On a small network you can also run `peripherals` on the computer: it lists
  every connected name and its type without changing anything. It does not
  page, so with many chests only the last screenful is visible, and it does
  not say which chest is which.

```lua
return {
    retrieve = "minecraft:chest_12",  -- retrieved wool is delivered here
    deposit  = "minecraft:chest_13",  -- player puts wool to deposit here
    shears   = "minecraft:chest_14",  -- spare shears for the dispensers
}
```

There are no built-in chest names. With `wool.cfg` missing, any chest blank,
or the file broken (bad syntax, a misspelled or extra name), the farm says
what to edit and stops (a normal exit, so the updater does not restart it)
before it touches any chest or data. Edit `wool.cfg`, then run `wool_farm`.

At start it also checks that each of the three names is connected and is an
inventory. If one is not, it names the setting and the chest (`not found` or
`not a chest`) and **waits**, checking again every 5 s and whenever a
peripheral is attached: after a chunk or server restart a chest can be missing
for a moment, so it never gives up on its own. It starts as soon as all three
are there, and touches no chest or data before that. A `not found` chest may
have its modem off: right-click the modem (see above). For a wrong name press
Ctrl+T (a normal stop, not restarted), `edit wool.cfg`, then run `wool_farm`
or reboot.

## Player info peripherals (player_info.cfg)

`player_info` finds its Advanced Peripherals **Chat Box** and **Player
Detector** by itself, on any side of the computer or over a wired modem (type
names `chat_box` / `player_detector`, or `chatBox` / `playerDetector` in older
Advanced Peripherals versions). If one is missing it says which and waits for
it to be attached (Ctrl+T stops it). If there are several of one kind it lists
them and stops: write the one to use in `player_info.cfg`.

`player_info.cfg` is optional; a missing file, or a missing line, means the
default. It holds the two peripheral names (`""` = find automatically) and
the chat settings: `chatPrefix`, `chatBrackets` (exactly 2 characters, such
as `"[]"` or `"<>"`; `""` = the Advanced Peripherals default, `[]`; with
`chatUtf` an emoji counts as 2, as Advanced Peripherals counts it),
`chatBracketColor`, `chatRange` (0 = the Advanced Peripherals default),
`chatUtf`, and `trackInterval` (seconds between position checks). A broken
file, or brackets of another length (Advanced Peripherals would refuse to send
anything), stops the program with a message saying what is wrong.

## Changing programs

Every file in `manifest.lua` starts with a `-- version: N` line (a whole
number). It is the only number you edit.

- **Change a file:** edit it and raise its version by one. Commit to `main`.
- **Add a file to a program:** give it `-- version: 1`, add a line for it under
  `files` in `manifest.lua` (`["name.lua"] = { path = "folder/name.lua", version = 1, size = 0 },`
  on one line) and add its name to the program's `files` list.
- **Add a program:** its entry file must be `<program>.lua`; add the files as
  above and a line under `programs`. Program files must end in `.lua`. A
  program that sends alerts lists `notify.lua` and has `basehub = true` (the
  updater then offers to create `basehub.cfg`).
- **Add a config file** (downloaded only if missing): a line under `configs`,
  `["name.cfg"] = { path = "folder/name.cfg", size = 0 },` (the release script
  adds `size` if you leave it out), and the name in the program's `configs`
  list. Configs have no version and must be Lua returning a table. If the
  program cannot run until the config is filled in, end the entry with
  `fill = true` (`{ path = "folder/name.cfg", size = 0, fill = true },`): the
  updater then tells the user to edit it when it creates it.

Leave `version` and `size` in `manifest.lua` alone: the release script writes
them. Program names use letters, digits and `_` only. Save files as UTF-8
**without** a byte order mark (PowerShell 5.1's `Set-Content -Encoding utf8`
adds one; the release script refuses such files).

## Release

In Windows PowerShell, from this folder, on `main` with everything committed
(the work must be merged to `main` first). Windows blocks scripts by default,
so run it through `-ExecutionPolicy Bypass`:

    powershell -ExecutionPolicy Bypass -File tools\release.ps1 -DryRun   # check, show, change nothing
    powershell -ExecutionPolicy Bypass -File tools\release.ps1

It refuses, naming each file, and releases nothing if:

- a file has no `-- version: N` first line, or differs from `release` without
  a **higher** version. Files are matched by their name on the computer, so a
  file moved to another folder still needs a higher version if it changed;
- a file starts with a UTF-8 byte order mark;
- the computers would reject the release. It boots the release, exactly as it
  will be downloaded, on simulated computers with the released updater: every
  Lua file must compile, every config return a table, and every program
  install and start (`updater\tests\check_release.py`). A broken
  `manifest.lua` (a missing comma, a program name with `-`, a program listing
  a file that is not under `files`, a misspelt field or value such as
  `fil = true` or `fill = ture`) is caught here;
- the updater itself changed and its tests fail (`updater\tests\run.py
  --quick updater`, a minute or two);
- `origin/main` has commits you have not pulled, or `release` was moved by hand.

The Lua checks need Python with lupa (`navhud\.venv`). If they cannot run it
refuses; `-SkipLuaChecks` releases without them (avoid it).

Otherwise it writes the versions and sizes into `manifest.lua`, commits that
to `main`, and pushes `main` and `release` together (`release` only
fast-forwards to `main`). If the push fails, the commit is undone and nothing
is released. The first release creates the `release` branch. A changed config
is released too, but only computers that do not have it yet get it.

Computers pick the release up at their next boot (allow ~5 min for GitHub's cache).

If a released updater ever broke anyway (computers show only a Lua error and
the program no longer starts), each computer needs the updater again by hand,
after a fixed release: `rm startup.lua`, then the `wget` line and `reboot`.

## Testing on main

A test computer can follow `main` instead of `release`: delete `update.cfg`
and run `startup main` (or edit `update.cfg` to say `branch = "main"`).
Versions on `main` may be stale, so such a computer downloads every program
file at each boot and replaces the ones whose contents differ (still checked
as valid Lua first). Push to `main`; reboot the test computer; release when
it works. Release computers never see `main`.

To switch it back, delete `update.cfg` and choose again (or set
`branch = "release"`). Whenever the branch changes, the next boot compares
every file with the new branch and replaces any that differ, even at the
same version, so the computer ends up with exactly that branch's files (all
or nothing, as for any update). `startup main` only applies when there is no
`update.cfg`; otherwise the updater says so.

On `main` the manifest has no up-to-date sizes, so a file there is checked
only as valid Lua (configs: returning a table). A connection that breaks is
reported by CC as a failed download, so a cut-short file is unlikely; if
GitHub ever served a short file that still compiles, it would be installed
and the next good boot replaces it. This is accepted for test branches.

## Rollback

Put the old code back under a **new, higher** version and release it:

    git checkout <good commit> -- libs/notify.lua
    # set its first line to one more than the version on release, e.g. -- version: 4
    git commit -am "Roll back notify.lua"
    powershell -ExecutionPolicy Bypass -File tools\release.ps1

(The updater installs any version that differs from the manifest, so even a
lower number would install, but the release script requires a higher one so a
changed file can never go out under an old number.)

On one computer, in an emergency: stop the program (Ctrl+T), then
`rm notify.lua` and `cp .update/old/notify.lua notify.lua` (`cp` will not
overwrite). That copy lasts until the next boot that reaches GitHub. A file
from before the updater is in `.update/orig/` instead.

## Tests

Everything runs on temp copies; nothing touches a Minecraft folder or GitHub.
Python with `lupa` (`navhud/.venv`, created by the NavHUD runner) and Windows
PowerShell 5.1:

    python updater\tests\run.py          # updater, senders, release script, end to end
    python status_hub\tests\run.py       # status hub rules, hubapp/hubui, notify, UI scripts
    python tree_farm\tests\run.py        # tree farm turtle (a few minutes; --quick: LuaJIT only)
    cd navhud ; python tests\run_all.py  # NavHUD

`python updater\tests\run.py -v updater` prints every check. The parts:

| Test | What |
|---|---|
| `updater` | `updater/startup.lua` on a simulated computer and a simulated GitHub serving a fixed fixture (small generated program files, so it does not depend on the repo's current versions, programs or configs; the release script runs it whenever the updater changed): every acceptance criterion, failure injection (offline, HTTP off, blocked, 404, hung, truncated, HTML, stale, wrong size, broken manifests), a power cut at every single disk change of an update, full disks, `main` and switching branches, migrating hand-edited computers, the restart loop, pauses, 51-column output; the `basehub.cfg` setup gate (Enter, N, timeout, input queued before it, bad answers, power cuts, unflagged programs, offline boots, existing files) and `startup basehub` |
| `manifest` | the repo's `manifest.lua` against the expected program table (which files and configs each program gets, the `basehub` flags), headers present, configs return tables |
| `playerinfo` | the real `player_info.lua` on stub peripherals: auto-detection (sides, wired names, old and new type names, several, missing, attached later), `player_info.cfg` settings, `chatBrackets` lengths and broken files; its alerts (recording `notify` stub) and running without `notify.lua` |
| `woolcfg` | the real `wool_farm.lua` with blank, missing, partial, complete and broken `wool.cfg` files: it stops cleanly before touching any chest or data; misspelled, absent and non-chest names: it waits (Ctrl+T stops it) and starts once they appear; its startup alerts and running without `notify.lua` |
| `smelter` | the real `super_smelter.lua` on stub chests and furnaces (they never smelt) with a recording `notify` stub: every condition and its 10 s hold, paused, a detached or silent chest, the idle-furnace fuel reset, the events, running without `notify.lua` |
| `release` | `tools/release.ps1` on a temp git repo with a local bare remote: first release, dry runs, every refusal (including a BOM, a broken manifest, non-compiling Lua, a broken updater, a moved file, checks that cannot run), rejected and failed pushes, unpulled `main`, a hand-moved `release` |
| `e2e` | `release.ps1` releases a temp copy into a bare repo; the simulated computer installs and updates from it |
| `cobalt` | every Lua file in `manifest.lua` against CC:Tweaked's own compiler (Cobalt), which is stricter than the Lua the other tests use: it refuses a function once more than 200 locals are in scope counting all enclosing functions (190 fails here, 150 warns). The count needs no Java; a real Cobalt compile also runs when a JDK and a CC:Tweaked jar are found locally (`JAVA_HOME`, `COBALT_JAR`, or the PrismLauncher / `.minecraft` mods folders; never downloaded), otherwise it says `SKIP` |

### Booting a simulated computer by hand

`updater\tests\boot.py` boots one simulated computer whose disk is an ordinary
folder, so you can boot it repeatedly, poke at its files between boots and
inject faults. It prints the 51-column screen, every download, each
`shell.run` and every file added, changed or removed.

    python updater\tests\boot.py %TEMP%\pc1 --input wool_farm         # first boot: choose wool_farm
    python updater\tests\boot.py %TEMP%\pc1                           # next boot: only the manifest
    python updater\tests\boot.py %TEMP%\pc1 --fault *=offline         # offline: installed copy runs
    python updater\tests\boot.py %TEMP%\pc1 --crash-after 9           # power cut part-way...
    python updater\tests\boot.py %TEMP%\pc1                           # ...and the recovery
    python updater\tests\boot.py %TEMP%\pc1 --run error,error,ok      # program crashes twice

Options: `--input`, `--arg main`, `--fault KEY=KIND` (KEY `*`, `manifest.lua`,
a file name or repo path; KIND `offline`, `blocked`, `404`, `hang`,
`truncate`, `garbage`, `empty`, `stale` (an older copy: header one lower),
with `x2` for the first two requests only),
`--http-off`, `--crash-after N`, `--disk BYTES`, `--run ok,error,terminate`,
`--ctrl-t SECONDS`, `--repo PATH`. `python updater\tests\boot.py -h` for all.

By default every branch serves this working tree with `manifest.lua` filled in
as a release would. To see a real release: make a temp git repo with a bare
remote (as `updater\tests\e2e_test.py` does), run `powershell -ExecutionPolicy Bypass -File tools\release.ps1` in it,
then `boot.py <pc> --repo <the bare repo>`; bump a file, release, boot again.
`--repo` serves branches by their exact name, as GitHub does (git on Windows
would otherwise also find `Release`). In that temp repo, run the release with
`$env:RELEASE_PYTHON` set to `navhud\.venv\Scripts\python.exe` of this repo,
since the temp copy has no `.venv` of its own.

What is real and what is simulated: the updater, the wool farm, the smelter,
player info, the release script, git and the manifest are real. The CC APIs
(`fs`, `http`, `os` events and timers, `shell.run`, `read`, `textutils`,
`load`, scripted `key`/`char` events) are a simulation of CC:Tweaked's
documented behaviour (`updater/tests/sim/ccsim.lua` lists it); the peripherals
are stubs. When the updater starts a program, `shell.run` only checks the file
exists and compiles. Check new behaviour on a real computer too.
