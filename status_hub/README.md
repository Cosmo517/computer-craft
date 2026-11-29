# Base status hub (inside NavHUD)

The base programs (smelter, wool farm, player info, tree farm, NavHUD itself)
send notifications with `notify.lua`. **NavHUD is the hub**: the computer with
the AR controller collects them and shows

- in the **goggles**: an `ALERTS` panel with the unacknowledged warnings and
  critical alerts (below the navigation card, top right);
- in **chat** (trusted players): `!alerts`, `!ack`, `!alerts sources`, ...;
- on an optional **advanced monitor** (4x3 or larger): the full screen with
  Active / History / Sources and Ack buttons.

The monitor is optional: everything can be done from the goggles and chat.
There is no separate hub program any more (`status_hub.lua` is gone; see
"Moving from a hub computer" below).

## Files

| File | What |
|---|---|
| `hubapp.lua` | the hub without a screen: `basehub.cfg`, `hub_state`, side modems, the 1 s check, the goggle lines, `!alerts` / `!ack` |
| `hubui.lua` | the monitor screen (optional) |
| `hublib.lua` | the hub's rules, no peripherals |
| `hubsend.lua` | test tool: `hubsend warn "Title" "Detail"` (quotes around anything with spaces) |
| `../libs/notify.lua` | the library every sender uses (NavHUD too, for its own alerts). A one-shot script that never calls `notify.loop`/`tick` has every notification sent at once |
| `../libs/ButtonManager.lua` | the UI library (shared with the wool farm) |
| `../navhud/src/navhud.lua` | runs the hub: forwards events, draws the panel, the chat commands |

The updater installs all of them with the `navhud` program. If `notify.lua`,
`hublib.lua` or `hubapp.lua` is missing (or the hub fails to start), NavHUD
works as before and prints one line `Alerts off: <reason>`; `!alerts` and
`!ack` answer the same, and `hub_state` is never written. Without `hubui.lua`
or `ButtonManager.lua` there is no monitor screen; the rest works.

## Hardware

| Computer | Needs |
|---|---|
| NavHUD (the hub) | AR controller, chat box, optional player detector, an **ender modem** on a side, optional advanced monitor at least 4 wide x 3 high (directly against it, or on a wired modem). Keep it **chunk loaded** |
| Each sender | an ender (or wireless) modem directly on a side of the computer; a turtle has it equipped |

- **Ender modems** reach any distance and dimension; wireless modems work within range.
- A wired side modem only carries alerts on its own cable. Use wired modems
  only on a **separate notification cable**, never joined to the smelter or
  wool farm cabling (the wool farm would claim chests on it).
- All the computers must be loaded to send or receive.
- A computer does not hear its own modem messages: NavHUD's own alerts go
  straight into the hub (`notify.deliver`), and `hubsend` must run on another computer.

## basehub.cfg

The **same** `basehub.cfg` on **every** computer (NavHUD and every sender), next to the programs:

```lua
{ channel = 4210, key = "change-me" }
```

- `channel`: whole number 0-65534.
- `key`: any text; messages with a different key are ignored. With an empty
  key the monitor header shows `NO KEY`. The key is sent as plain text, so it
  only stops accidents and casual snooping.
- Missing file: channel 4210, empty key. A broken file: the defaults for the
  broken parts, a terminal line and one `basehub.cfg problem` warning.
- The updater asks for channel and key the first time a flagged program starts
  without the file, and `startup basehub` changes it later (see `../README.md`).
  It is never downloaded or overwritten otherwise. By hand: `edit basehub.cfg`.

A sender with the wrong key raises the warning `Wrong key: computer <id>` on
the hub (once per computer per NavHUD run, at most 5 per run; a hub with
a key also rejects a sender with no key, and the reverse). A sender on another
channel is never heard: `!alerts sources` is the check for that.

## Goggles: the ALERTS panel

```
ALERTS (5)
#42 smelter: Out of fuel        (red)
#38 tree_farm: Turtle blocked   (orange)
#31 wool: Shears low            (orange)
+2 more (!alerts)
```

- Shown only while there is at least one unacknowledged Active warning or
  critical alert. Crit first, then newest. Info never shows (History only).
- `#42` is the alert's number, used by `!alerts 42` and `!ack 42`. Numbers
  never change and are never reused (also after a restart).
- No sound, toast or chat message for a new alert.
- `!hud alerts off|on`, `!hud move alerts <corner>` (alias `alert`). Off hides
  only the goggle panel.

## Chat commands (trusted players only)

Trusted is NavHUD's list (`!trust`); while nobody is trusted, the first goggle
wearer who uses a trusted command becomes trusted. Lists go to the asker only,
one chat message per line.

| Command | Result |
|---|---|
| `!alerts` (or `!alert`) | `5 active, 3 unacked`, then up to 6 alerts in Active order, `and N more`. Line: `#42 CRIT smelter: Out of fuel (5m)` plus ` x3`, ` [acked]`, ` [stale]` |
| `!alerts <n>` | one message with everything about alert #n (also History-only alerts) |
| `!ack <n>` (or `#n`) | acknowledge it. An event leaves Active; a condition stays Active (and is "listed until fixed") but leaves the goggles until its severity rises; a repeated warn/crit event un-acks itself |
| `!ack all` | acknowledge every Active alert at least 5 s old (`1 new alert left: !alerts` says what it kept) |
| `!alerts sources` | every computer heard: `tree_farm #5 online, heard 4s ago` (online, offline, waiting, not monitored) |
| `!alerts forget <source>` | like Forget on the monitor: removes a retired computer's "offline". Two computers with one name: `tree_farm#5` |
| `!alerts help` | the commands |

A chat ack or forget is saved at once.

## The monitor

- Row 1: `BASE STATUS  CRIT n  WARN n  sources online/monitored` and flags
  (`DISK`, `NO MODEM`, `SOURCES FULL`, `NO KEY`, `No sources heard`, `All clear`).
  Only programs that keep running (`notify.loop`/`tick`) are counted in
  `sources` (NavHUD itself is one); one-shot senders such as `hubsend` are
  listed in Sources as "not monitored" but not counted.
  Red if anything critical is Active, orange for warnings (acked or not), green
  for all clear, grey before anything has been heard.
- **Active / History / Sources** switch the list. Tap a row for its details.
- **Ack** acts on the selected row, only while that row is on the screen.
  Acked events leave Active; acked conditions stay, greyed, until they clear.
- **Ack All** works only in Active (grey elsewhere) and needs a second tap: it
  turns into **Confirm**; tap that within 5 s. Any other tap cancels it.
- **Forget** (the Ack button in Sources) also needs **Confirm**. It removes a
  source until it sends again; a condition it was showing comes back as a new,
  unacked alert if the program still reports it.
- `STALE` means the hub has not heard that source since it restarted, or the
  source is offline. A stale row keeps its colour unless acked (`ACK STALE`).
- A condition raised by a script that never calls `notify.loop` or
  `notify.tick` never clears; remove it with Forget on its source.
- Too small: `Monitor too small, need 4x3`. After Ctrl+T the header says
  `NAVHUD STOPPED: alerts are not updated`.

## NavHUD's terminal

Hub lines are ordinary lines among NavHUD's output:

    Alerts: channel 4210, key set; modem back (wireless); monitor top 79x38

at start and whenever the side modems change (an ender modem shows as
`wireless`; `wired` means alerts only arrive over that cable). Also: monitor
found or detached, save problems, `ignored: wrong key from computer <id>
(<name>)` at most every 30 s, and `No tick for N s ... offline timers restarted`
after the game was paused.

## NavHUD's own alerts

| Alert | Severity |
|---|---|
| `Intruder: <name>` / `Players already inside` | info (History; the toast and chat alert already exist) |
| `Save failed: <file>` (nav.db, radar.db, hud.cfg, visits.db) | warn, once per streak of failures |
| `Unreadable file: <file>` at start (nav.db, radar.db, hud.cfg, visits.db, and `hub_state`: alerts, acks and History were lost) | warn |
| `No modem for alerts` (`basehub.cfg` exists, no side modem for 10 s) | warn, clears when attached |
| `Cannot save alerts` (hub_state could not be written) | warn, clears after a good save |
| `basehub.cfg problem` | warn |
| `Wrong key: computer <id>` | warn |
| `NavHUD crashed` | crit (saved before the restart) |

## Files NavHUD keeps for the hub

`hub_state` (alerts, acks, History, Sources; written as `hub_state.tmp` then
moved), and `hub_state.bad` (an unreadable `hub_state` moved aside). It is
written only after this run's load completed: loaded, missing, or the bad file
was moved away. If that move fails, nothing is written until the next start.

## Moving from a hub computer

Before this release the hub was its own computer running `status_hub`. After
the release that computer prints `status_hub is not in the manifest.` /
`Delete update.cfg to choose again.` at each boot, waits 5 s and runs its
installed old hub, which keeps working until you retire it. Steps:

1. Release (done by the maintainer).
2. **Old hub computer:** hold Ctrl+T. Put a disk drive with a floppy beside it.
   `cp basehub.cfg disk/basehub.cfg` (if there is no such file the base is on
   the defaults: skip it), then `cp hub_state disk/hub_state`. If that says out
   of space, skip it (only the history is lost).
3. **NavHUD computer:** hold Ctrl+T. Run `drive`: at least **400 KB** should
   remain. If not, `rm .update/orig` frees space (it holds only the programs
   that were there before the updater).
4. Same computer: move the floppy to a drive beside it. If step 2 copied
   `basehub.cfg`: `rm basehub.cfg` if one exists, then `cp disk/basehub.cfg basehub.cfg`.
   If it copied `hub_state`: `rm hub_state.tmp`, `rm hub_state`, then
   `cp disk/hub_state hub_state` (`rm` of a missing file is harmless). Remove the drive.
5. Move the old hub's **ender modem** to a free side. Optional: its advanced
   monitor (4x3 or larger). The computer needs up to five faces (AR controller,
   chat box, detector, ender modem, monitor), six while the drive is attached;
   a monitor on a wired modem is the alternative.
6. Reboot it. It installs the merged program and the new updater. The
   `Alerts:` start line must show a **wireless** modem (ender modems show as
   wireless). Keep this computer **chunk loaded**: it is now the hub.
   If step 2 copied no `basehub.cfg`, the setup gate may appear on this boot
   or the next. Press Enter, then Enter at Channel and at Key to keep the
   defaults (4210, no key), and `Y`. Anything else means giving every sender
   the new values in step 7.
7. **Every sender computer and turtle** (smelter, wool farm, player info, tree
   farm): check it has an ender modem on a side (turtle: equipped). Reboot it,
   let the program start, hold Ctrl+T, run `startup basehub`, enter the same
   channel and key, reboot. (If that prints `update.cfg says branch release`:
   a computer with a folder named `startup` cannot use it, so go to step 8.
   Otherwise the old updater was still there: it updates now; Ctrl+T and run
   it again. GitHub may need about 5 min after a release.) Alternative: reboot, let it
   start, reboot again and press Enter at the setup gate. A computer whose
   `basehub.cfg` already matches, such as a set-up turtle, only needs a reboot.
8. A computer with a **folder** named `startup` never updates its updater, so
   it has neither the gate nor `startup basehub`: write the file by hand
   (`edit basehub.cfg`: `{ channel = 4210, key = "..." }`), then reboot.
9. Check with `!alerts sources`: **every** sender computer must show as
   `online` (an entry carried over in `hub_state` shows `waiting` until it is
   really heard). A computer that is missing or not online has the wrong
   channel or key, no suitable modem, or is unloaded. Each sender booted
   before step 7 with the wrong (or no) key has left a `Wrong key: computer
   <id>` warning: once every computer is online, clear those with `!ack <n>`
   for each one (`!ack all` would also ack real alerts). (A computer that is
   still wrong does not warn again until NavHUD restarts, so `!alerts sources`
   is the check, not the warnings.) A carried-over source you have retired
   stays `waiting`, or shows `offline` later: remove it with
   `!alerts forget <source>`.
   For a test message, on a computer other than the hub, with the same
   `basehub.cfg`, fetch the sender (the updater does not install it; skip the
   first line if `notify.lua` is there), then run `hubsend warn "Test" "Hello"`.
   Run it on a computer whose program you can stop (Ctrl+T), or in a second
   shell tab, and reboot that computer afterwards. A stopped program shows as
   `<name>: offline` after 45 s.

       wget https://raw.githubusercontent.com/Cosmo517/computer-craft/release/libs/notify.lua notify.lua
       wget https://raw.githubusercontent.com/Cosmo517/computer-craft/release/status_hub/hubsend.lua hubsend.lua

10. Retire the old hub computer (break it, or `rm startup.lua`).

If the `basehub.cfg` copy is skipped, the updater asks for channel and key at
the setup gate (this boot or the next, see step 6); until then the defaults apply (4210, empty key) and
senders with a different key raise the wrong-key warning.

## Checking it works in game

1. Start NavHUD: the terminal shows the `Alerts:` line; with a monitor it
   shows the layout (`All clear` once NavHUD has reported itself).
2. On another computer: `hubsend warn "Test" "Hello"`. Within 3 s the goggles
   show `ALERTS (1)` / `#n hubsend: Test`, and the monitor a `WARN hubsend
   Test` row. `!alerts` lists it in chat; `!alerts <n>` shows `Hello`.
3. `hubsend crit "Boom"`: crit sorted first, monitor header red. `!ack <n>`:
   it leaves the goggles and Active. `!ack all`: the panel goes away.
4. `!alerts sources`: `hubsend #<id> not monitored`, `navhud #<id> online`.
   `!alerts forget hubsend`: gone.
5. Monitor: tap a row, **Ack**; **Ack All**, **Confirm**; **History**; page
   with 21+ different titles. Navigate while tapping: no `no tick` line.
6. Ctrl+T NavHUD, start it again: records, acks and numbers are kept.
7. Wrong key: change `key` on the hubsend computer and send: nothing arrives,
   `Wrong key: computer <id>` shows in the goggles. Put it back.
8. Remove the ender modem: after 10 s `No modem for alerts`; put it
   back: it clears. Break a monitor block: `Monitor too small, need 4x3`.

## Testing outside Minecraft

Needs Python with `lupa` (the NavHUD tests create `navhud\.venv` with it; the
runner uses that automatically).

```powershell
python status_hub\tests\run.py            # everything (Lua 5.1 and LuaJIT, UI scripts)
python status_hub\tests\run.py -v hublib_test
python navhud\tests\run_all.py scen20     # the hub inside NavHUD: panel, chat, trust, idle, no modem
```

Everything runs on temporary copies; nothing is written to the repo or to Minecraft.

### UI harness (for playtesting)

`status_hub\tests\hubsim.py` runs the real `hubapp.lua` and `hubui.lua`, with a
small stand-in for NavHUD's main loop, against a mock 79x38 monitor (on `top`),
a modem (on `back`), an in-memory disk and a fake clock, with real `notify.lua`
senders. The hub's own source is `navhud` on computer 0.

```powershell
python status_hub\tests\hubsim.py                          # interactive: type help
python status_hub\tests\hubsim.py status_hub\tests\ui\basic.txt
python status_hub\tests\hubsim.py --echo my_script.txt     # echo each command
```

Example session:

```
start
sender smelter 5 loop          # a sender running notify.loop on computer 5
raise smelter fuel crit "Out of fuel" "12 items queued"
warn smelter "Jam cleared: iron"
wait 2
screen                         # print the monitor
hud                            # the goggle lines
chat "!alerts"                 # a trusted player's command ...
replies                        # ... and the answers
chat "!ack 1"
tap "History"                  # touch where that text is
colors                         # monitor with colour codes (CC blit letters)
loop smelter off               # the sender program stops ...
wait 50                        # ... "smelter: offline" appears
detach modem                   # header shows NO MODEM; 10 s later NavHUD warns
modem back
restart                        # Ctrl+T, then start again (state kept)
term                           # NavHUD's terminal (hub lines only)
```

`help` lists every command, including the `expect ...` checks used by the
scripts in `status_hub\tests\ui\`, and fault injection: `pause <s>` (game
paused: the clock jumps, nothing fires), `droptimer` (the next timer is lost,
as when 256 events are queued), `flood <n>` (n junk messages at once; the mock
queue drops past 256 like CC), `put <file> <text>` (plant a state or config
file), `failwrites on`, `monerror on` (monitor writes fail), and for the save
guard `fault before`, `failreads on`, `failmoves on`, `crash`,
`snapfile` / `expectsame`.
