# Base status hub

A hub computer collects notifications from the other base programs and shows
them on a monitor: what is wrong now (Active), what happened (History) and who
is reporting (Sources). It also sends the unacknowledged warnings and critical
alerts to NavHUD for the goggles. Design: `docs/features/base-status-hub.md`.

**Phase 1 (this build):** the hub, `notify.lua`, the `hubsend` test sender and
the installer. The smelter, wool farm, player info and NavHUD do not send
anything yet (phase 2), and NavHUD does not show alerts yet.

## Files

| File | What |
|---|---|
| `status_hub.lua` | the hub program (monitor UI, modem, saving) |
| `hublib.lua` | the hub's rules, no peripherals |
| `startup.lua` | starts the hub when the computer boots; restarts it 5 s after a crash |
| `hubsend.lua` | test tool: `hubsend warn "Title" "Detail"` |
| `../libs/notify.lua` | the library every sender uses (and the hub, for the config) |
| `../libs/ButtonManager.lua` | the UI library (shared with the wool farm) |

## Hardware

| Computer | Needs |
|---|---|
| Hub | a computer, an **advanced monitor at least 4 wide x 3 high** placed directly against the computer, and a modem on a side |
| Each sender (including the one you run `hubsend` on) | a modem directly on a side of the computer |

- Use **ender modems** (any distance, any dimension). Wireless modems work within range.
- The hub must be its own computer: a modem does not hear its own messages, so
  `hubsend` on the hub computer shows nothing.
- All the computers must be loaded (chunk loaded) to send or receive.
- Wired modems only on a **separate notification cable**, never joined to the
  smelter or wool farm cabling (the wool farm would claim chests on it).

## basehub.cfg

Create the same `basehub.cfg` on **every** computer (hub and senders), next to the programs:

```lua
{ channel = 4210, key = "change-me" }
```

- `channel`: whole number 0-65534. The hub sends to NavHUD on `channel + 1`.
- `key`: any text; messages with a different key are ignored. With an empty
  key the hub header shows `NO KEY`. The key is sent as plain text, so it only
  stops accidents and casual snooping.
- Missing or broken file: channel 4210, empty key. The installer never creates
  or changes this file.

In game: `edit basehub.cfg`, type the line, Ctrl, Save, Exit.

## Install

From the `computercraft` folder, in PowerShell. The computer folder is
`...\saves\<world>\computercraft\computer\<id>` (run `id` on the computer to see
its number). If the folder does not exist yet, create `basehub.cfg` in game
first; that makes it.

```powershell
# dry run first: shows what would be copied
.\install.ps1 -Program hub -ComputerDir "C:\...\computercraft\computer\5" -WhatIf
.\install.ps1 -Program hub -ComputerDir "C:\...\computercraft\computer\5"

# the test sender, on a different computer
.\install.ps1 -Program hubsend -ComputerDir "C:\...\computercraft\computer\6"
```

- It only copies to folders on this PC. For a remote server, copy the files
  in game instead (`hub` needs `notify.lua`, `ButtonManager.lua`, `hublib.lua`,
  `startup.lua`, `status_hub.lua` in the computer's root).
- Changed files are backed up to `install-backups\` first. Data files
  (`hub_state*`, `basehub.cfg`, ...) are never written.
- An existing, different `startup.lua` is kept; add `-ReplaceStartup` to back
  it up and replace it.
- `-Program smelter`, `wool` and `player_info` also work now; they copy
  `notify.lua` and `hubsend.lua` beside the unchanged programs (no startup
  files yet) and say "sends no notifications yet".

## Start and stop

- Reboot the hub computer (or run `status_hub`). It starts by itself on every
  boot from then on.
- **Ctrl+T** (hold) stops it and returns to the shell; it does not restart.
- If it crashes it prints `status_hub stopped with an error. Restarting in 5 s
  (Ctrl+T to cancel).` and starts again.
- The computer's own screen shows the channel, key state, monitor, modem, the
  header line and the last messages (handy when there is no monitor).

## Using the monitor

- Row 1: `BASE STATUS  CRIT n  WARN n  sources online/known` and flags
  (`No sources heard`, `All clear`, `NO KEY`, `NO MODEM`, `DISK`, `SOURCES FULL`).
  Red if anything critical is Active, orange for warnings (acked or not), green
  for all clear, grey before anything has been heard.
- **Active / History / Sources** switch the list. Tap a row for its details.
- **Ack** (Forget in Sources), **Ack All**, **Page Up**, **Page Down**.
  Acked events leave Active; acked conditions stay, greyed, until they clear.
  Forget removes a source until it sends again.

## Checking it works in game (phase 1)

1. Start the hub. The monitor shows the layout with a grey header `No sources
   heard`; the computer screen shows `Monitor: ... 79x38` and `Modem: <side>`.
2. On another computer: `hubsend warn "Test" "Hello"`. Within 2 s a
   `WARN hubsend  Test` row appears and the header turns orange. Tap it: the
   detail shows `Hello`.
3. `hubsend crit "Boom"`: header red, crit sorted first. Tap a row, **Ack**: it
   leaves Active. **Ack All**: header green `All clear`. **History** still has both.
4. **Sources**: `hubsend  #<id>  not monitored`. Tap it, **Forget**: it is gone.
5. Send about 25 `hubsend info` / `warn` messages (one per second or slower),
   then use **Page Down** / **Page Up**; a selected row stays selected while
   new messages arrive.
6. Ctrl+T the hub, start it again: the records and acks are still there.
7. Wrong key: change `key` in `basehub.cfg` on the hubsend computer and send:
   nothing appears. Put it back.
8. Auto-start: reboot the hub computer, it starts. Ctrl+T once: back at the
   shell. To see the crash restart: `mv hublib.lua hublib.bak`, reboot, see
   the restart message every 5 s, press Ctrl+T during the countdown (back at the
   shell), then `mv hublib.bak hublib.lua`.
9. Break off a monitor block (or use a 2x2 one): `Monitor too small, need 4x3`.
   Rebuild it: the UI comes back. Remove the modem: header shows `NO MODEM`;
   put it back: it goes away.

Optional loop test (conditions, offline, a message sent while the hub is
off). On the sender computer, `edit looptest.lua`:

```lua
local notify = require("notify")
notify.setup("looptest")
notify.raise("demo", "warn", "Demo condition", "Raised by looptest")
notify.warn("Looptest started")
notify.loop()
```

Run `looptest`: the condition shows in Active. Ctrl+T it: about 35-46 s
later `looptest offline` appears. Stop the hub, start `looptest`, start the
hub again within a few minutes: "Looptest started" arrives once.

## Testing outside Minecraft

Needs Python with `lupa` (the NavHUD tests create `navhud\.venv` with it; the
runner uses that automatically).

```powershell
python status_hub\tests\run.py            # everything (Lua 5.1 and LuaJIT, UI scripts, installer)
python status_hub\tests\run.py -v hublib_test
powershell -NoProfile -ExecutionPolicy Bypass -File status_hub\tests\install_test.ps1
```

Everything runs on temporary copies; nothing is written to the repo or to Minecraft.

### UI harness (for playtesting)

`status_hub\tests\hubsim.py` runs the real `status_hub.lua` against a mock
79x38 monitor (on `top`), a modem (on `back`), an in-memory disk and a fake
clock, with real `notify.lua` senders.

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
tap "Out of fuel"              # touch where that text is
tap "Ack"
colors                         # monitor with colour codes (CC blit letters)
hud                            # last message sent to NavHUD
loop smelter off               # the sender program stops ...
wait 50                        # ... "smelter offline" appears
resize 100 50                  # a bigger monitor
detach modem                   # header shows NO MODEM
modem back
restart                        # Ctrl+T, then start again (state kept)
term                           # the hub computer's own screen
```

`help` lists every command, including `expect ...` checks used by the scripts
in `status_hub\tests\ui\`.
