# Feature: Base Status Hub (v1)

Revision 3: revision 2 (after `docs/reviews/base-status-hub-review.md`), default assumptions approved by the user, plus auto-start (14), an install script (15), one shear refill rule and a two-phase build order. Revision 4: playtest 1 rulings (`docs/reviews/base-status-hub-playtest1-rulings.md`). Paths are relative to the `computercraft` project root. NavHUD is described as of commit `e50d93b` (start from that or later, with a clean tree) and cited by function name. Line numbers are for the other programs.

## 1. Purpose
Any program in the base can post a notification in one line. A hub computer collects them, shows a list with details on a monitor, and shows unacknowledged warnings and critical alerts on NavHUD goggles.

## 2. Architecture and hardware

```
sender programs --(channel)--> status hub --(channel+1)--> NavHUD
(smelter, wool, player_info,   (own computer + monitor)    (own computer)
 NavHUD, future scripts)
```

- The hub runs on its own computer and is the only source of truth. NavHUD only draws what the hub sends; it is separately an ordinary sender. Running the hub on the NavHUD computer, or a sender on the hub computer, is not supported (a modem does not receive its own transmissions).
- **Raw modem API**, not rednet: `modem.transmit(channel, replyChannel, table)`, `modem.open`, event `modem_message`. Senders never open a channel. No acknowledgements.

| Computer | Needs |
|---|---|
| Hub | Computer, advanced monitor at least 4x3 blocks (text scale 0.5, 79x38), modem |
| Each sender | A modem directly on a side of the computer |
| NavHUD | A modem on a free side |

Modems: **ender** (default; any distance and dimension), wireless (range limited), or wired. Computers must be chunk-loaded to send or receive. Attach the hub monitor directly to the hub computer.

**Wired option:** use a separate notification cable, on its own side modem of each computer, **never joined to any machine cabling**. Joining machine networks lets the wool farm claim any empty networked chest as backup storage (`getUnassignedEmptyChests`, 381), including smelter chests, and refill every networked dispenser.

### 2.1 Config and security
`basehub.cfg` beside each program, in `textutils` form: `{ channel = 4210, key = "change-me" }`. `channel` must be a whole number 0-65534; the hub sends to NavHUD on `channel + 1`. A missing or invalid file or field means 4210 and `""`; loading never raises. The hub header shows `NO KEY` when the key is empty.

- Receivers drop messages with the wrong tag, version or key, type-check every field, strip non-printable characters and truncate strings. Junk must never crash anything. Nothing received triggers an action.
- The hub logs a dropped wrong-key `basehub` message on its terminal as `ignored: wrong key from computer <cid> (<src>)` (both sanitised; `?` if missing or invalid), at most one such line per 30 s.
- **Limits:** on wireless or ender modems the key is plain text. A player who finds the channel can read all notifications and, with the key seen there, forge alerts and clears. The key and channel only stop accidents and casual snooping; computer IDs prove nothing. A separate wired cable requires physical access instead.

## 3. Sender library: `libs/notify.lua`

```lua
notify.setup("smelter")                      -- source name, max 16 chars
notify.info(title, detail, opts)             -- events; detail and opts optional
notify.warn(title, detail, opts)             -- opts = { hud = false } keeps it off the goggles
notify.crit(title, detail, opts)
notify.raise(key, severity, title, detail)   -- condition; "warn" or "crit" only
notify.clear(key)
notify.loop()                                -- never returns; add to parallel.waitForAny
notify.tick()                                -- instead of loop, in own loops (at least every 1 s)
notify.config(dir)                           -- { channel, key, found }; dir optional (default: program folder)
```

Rules:
1. Never yields (except `sleep(1)` in `loop`), so it is safe in click handlers (see the timer note in `wool_farm.lua` `uiLoop`).
2. Never errors or prints. Public functions are `pcall`-wrapped; arguments are `tostring`-ed and truncated to the caps in 5.2. `Terminated` from the sleep in `loop` propagates.
3. `loop` never returns, even with no modem, because returning would end the caller's `parallel.waitForAny`.
4. Transmits only on side modems (`redstone.getSides()` + `peripheral.getType(side) == "modem"`), checked at each send.
5. Runs under CC and the Lua 5.1 / LuaJIT sim.

`modem.transmit` not yielding, and `shell` being visible inside a required module, are unverified in game (A13; pass `dir` if needed).

Include in every program:

```lua
local ok, notify = pcall(require, "notify")
if not ok then
    notify = setmetatable({ loop = function() while true do sleep(3600) end end },
        { __index = function() return function() end end })
end
```

Copy `notify.lua` and `basehub.cfg` beside each program. `status_hub/hubsend.lua` is a test tool: `hubsend warn "Title" "Detail"` (source `hubsend`).

## 4. Notification model
**Severity:** `crit` = production stopped or program dead; `warn` = needs attention; `info` = history only.
**Event** = happened once. **Condition** = true until cleared; identified by source + key; warn or crit only.

Senders have one message, a full snapshot, sent on change and every 10 s:

```lua
{ p = "basehub", v = 1, kind = "snap", key = ..., src = "smelter", cid = <computer id>,
  boot = <epoch ms at load>, n = <send counter>, hb = 10,  -- 0 until loop/tick is called
  conds = { fuel = { sev = "crit", title = "...", detail = "..." } },
  events = { { seq = 7, sev = "warn", title = "...", detail = "...", age = 3, hud = true } } }
```

Sender: keeps the last 8 events (max 10 min) in every snapshot. Sends new events, new or removed conditions and severity/title changes at once, at most once per 1 s (`crit` ignores the gap; so does every event until `loop`/`tick` is first called, so one-shot scripts never lose events to the gap); detail-only changes wait for the heartbeat. `clear` is held 10 s and cancelled by `raise`. An 11th condition key is ignored. Conditions need `loop`/`tick`; one-shot scripts send events only (a condition raised by one never clears; only Forget removes it; README must say so).

### 4.1 Hub rules
A source is `cid` + `src`. A **record** is one event or condition occurrence. Its **order time** is when it was last raised, reopened, escalated or (events) repeated; a heartbeat does not change it. "Newest" means latest order time.

| Case | Rule |
|---|---|
| Duplicate snapshot | Ignore `n` <= last `n` for the same `boot` |
| Events | Accept `seq` greater than the last for that boot |
| Repeated event | Event records only, never a condition with the same title. Merge into the newest event record with the same source, severity and title if it is Active or was last seen under 2 min ago: count up, update detail and time. A repeated warn/crit **removes the ack**. Titles must be stable; variable text goes in detail |
| Condition re-raised within 2 min of clearing | Reopen the same record, keeping its acked severity. Later than that, or if it was cleared by Forget: new, unacked record |
| Condition ack | Remember the severity acked. It stays acked until severity exceeds that |
| Condition absent, `hb` > 0, same boot that last reported it | Clear |
| Condition absent, `hb` > 0, newer boot | Clear only once that boot has been reporting for 90 s |
| Any `hb` = 0 snapshot | Delivers events and may add or update conditions. **Never clears** and never changes whether the source is monitored |
| Source silent | A source that has sent `hb` > 0 and nothing at all for 45 s gets a `warn` condition "<src> offline". Its other conditions stay, marked stale. Any snapshot clears "offline" |
| Hub restart | Records, acks, sources and counters are restored. Conditions are stale until the source reports. The 45 s timer starts at hub boot |
| Flood | Over 30 new `info` event records, or over 30 new `warn` event records, per source per minute (separate budgets): dropped silently. `crit` events and conditions are never limited by this |
| 21st source | Ignored; header shows `SOURCES FULL` until one is forgotten |
| 11th condition from a source | Ignored |

**Active** records (shown in the Active view):
- every uncleared condition, acked or not;
- every unacked `crit` event (no expiry);
- unacked `warn` events last seen under 60 min ago.

Events are lost if the hub is down over 10 min, more than 8 occur meanwhile, or the sender exits first. Conditions recover while the sender runs.

## 5. Hub program
`status_hub/status_hub.lua` (peripherals, UI), `status_hub/hublib.lua` (pure logic, `now` passed in, includes goggle line selection), `status_hub/startup.lua` (as `navhud/src/startup.lua`). Requires the real `notify.lua` (for `config`) and `ButtonManager.lua`.

One event loop (`modem_message`, `monitor_touch`, 1 s `timer`, `monitor_resize`, `peripheral`), no sleeps in handlers. Without a modem or monitor it keeps running, reports it (`NO MODEM` in header, or on the terminal) and picks the device up when attached.

### 5.1 Monitor
One layout, minimum 79x38; larger monitors give the list more rows. Smaller: "Monitor too small, need 4x3".

| Rows (79x38) | Content |
|---|---|
| 1 | `BASE STATUS   CRIT 1  WARN 2   sources 3/4` (counts are Active records; sources online/monitored, so one-shot "not monitored" sources are not counted) and any header flags |
| 3 | Buttons `Active`, `History`, `Sources` (selected highlighted; not hidden tab panels) |
| 5-24 | List |
| 26-33 | Detail: source, severity, state, first and last time, count, text |
| 35-37 | `Ack` (in Sources: `Forget`), `Ack All`, `Page Up`, `Page Down` |

**Title bar colour:** red if any Active crit, else orange if any Active warn, **acked or not**. With nothing Active: green "All clear" only if at least one source has been heard since the hub started and none is being ignored (`SOURCES FULL`); otherwise grey, showing "No sources heard" or the flag.

Row: `14:02 CRIT smelter    Out of fuel                          x3 ACK`. Red crit, orange warn, light grey info; acked or cleared rows grey. Stale rows keep their colour unless acked and end in `STALE` (acked: `ACK STALE`).

- **Active:** unacked first, then severity, then newest.
- **History:** all records, newest first; cleared ones show "resolved after 12m".
- **Sources:** name, computer ID, online/offline/not monitored, last heard, Active count.
- **Ack / Ack All:** removes events from Active; conditions stay, greyed. Acked records leave the goggles. Conditions cannot be force-cleared.
- **Ack** acts only on the selected record while its row is visible on the current page; otherwise it does nothing.
- **Ack All** works only in Active; in History and Sources it is drawn grey and does nothing.
- **Confirm:** Ack All and Forget need two taps. The first relabels the button `Confirm`; a second tap on it within 5 s acts. Any other tap, a view change or 5 s cancels.
- **Forget:** removes the source, clears its conditions and acks its events. It returns if it sends again.

ButtonManager: add optional, backwards-compatible `itemColors[index]` (unselected row text colour) to `drawList`; this is the only library change. `setListItems` resets scroll and selection, so refresh with `updateControl` and restore selection by record ID. Page buttons use `scrollList`. Batch redraws with `beginUpdate`/`endUpdate`. `wrapText` does not split long words; the hub must.

### 5.2 Persistence
`hub_state`, written to `.tmp` then moved, at most every 5 s and immediately after a button action. Unreadable: move to `hub_state.bad`, start empty. Failed write: `DISK` in header, retry. Never store one table in two places (`textutils.serialise` rejects it).

Caps: 150 records, 20 sources, 10 conditions per source, title 40 and detail 200 chars. Over 150, evict the oldest in this order: inactive info, other inactive, Active warn events, Active crit events. Uncleared conditions are never evicted.

## 6. NavHUD display

### 6.1 Message from the hub
Sent on change (at most once per 1 s) and every 5 s. **The hub does all selection:**

```lua
{ p = "basehub", v = 1, kind = "hud", key = ...,
  lines = { { sev = "crit", text = "smelter: Out of fuel" } }, more = 0 }
```
Candidates: Active, unacked warn/crit records with `hud ~= false` (stale included). Order: crit first, then newest (order time, 4.1). `lines` holds the first 3 as `<src>: <title>`, clipped to 36 chars; `more` counts the rest.

### 6.2 In the goggles
- A panel titled `ALERTS`: up to 3 lines (crit red, warn orange) and `+N more`. No lines: no panel. Lines stay until acked, cleared or no longer Active.
- Never put in the toast queue or sent to chat. Existing intruder toast and chat alert are unchanged.
- `HUB?` (orange, status line): nothing valid received for 20 s, and either the hub was heard this run, or `basehub.cfg` was found and a modem is present (counted from start). The alerts panel is removed while stale.
- Set `dirty` only when the displayed lines or `HUB?` change, so heartbeats do not end idle mode.
- Control: `!hud alerts on|off` and `!hud move alerts <corner>` (trusted players, like all `!hud`). No new chat command.
- NavHUD needs `notify.lua` for the config. Without it, or without a modem, no alerts are received and NavHUD behaves as today.

### 6.3 Code changes
- `hudcfg.lua`: add element `alerts` to `ELEMENTS` right after `card` (stacking order), default corner `topright`, alias `alert`, and add it to `USAGE`. `listLines` must show all five elements in 3 lines of at most 60 chars (`TOAST_LINES`, `TOAST_CHARS`). Full corner names no longer fit, so use `tl`, `tr`, `bl`, `br`, `bottom` there: line 1 status, card, alerts; line 2 radar, messages; line 3 colours. `listText` keeps full names.
- New pure module `navhud/src/alertlib.lua`: given the config key, validate messages, hold lines, report changes and staleness.
- `navhud.lua`:
  - `main`: `notify.config(progDir)`, pass it to `alertlib`, open `channel + 1` on side modems. A nil config (the stub, when `notify.lua` is missing) disables receiving: skip all of this, the `modem_message` handling and `HUB?`.
  - `mainLoop`: handle `modem_message`; reopen on `peripheral` events (a separate check from the chat box branch). This loop makes no blocking calls; keep it so.
  - `tick`: check staleness beside `expireToasts`; call `drawAlerts` after `drawNav`, before `emitPanels`, in every drawn frame.
  - `drawAlerts`: build with `newPanel("alerts", ...)`, `pRect`, `pText`, sized like `drawCard`; ids `hud.alerts.*`. `hudcfg.layout` places it.
  - `drawStatus`: add `HUB?` after REC/EDIT and widen the panel.
- `navhud/install.ps1`: add `..\libs\notify.lua` to `$files` if present, **before** the line that moves `navhud.lua` to the end (so the entry point is still copied last); add `basehub.cfg*` to `Test-DataFile` and the description. The installer therefore never creates `basehub.cfg`; the user does. Note `libs/` is outside the NavHUD git repo.
- `NAVHUD.md`: document alerts, `basehub.cfg` and `!hud alerts`.

## 7. Source names
`smelter`, `wool`, `players`, `navhud`; each calls `notify.setup` once after the include.

## 8. Events per program

### 8.1 Super Smelter (`super_smelter/super_smelter.lua`)
| Key / title | Type | Where and rule |
|---|---|---|
| `chest` "Chest missing" | condition, crit | **New:** input, fuel or output chest is nil, or `list`/`size` fails |
| `fuel` "Out of fuel" | condition, crit | Fuel chest empty **and** (input items > 0 **or** any furnace stuck waiting) |
| `output` "Output chest full" / "Output chest low" | condition, crit or warn | crit: full with input items > 0. warn: full without, or free <= `outputWarnSlots` when `outputWarnSlots` < chest size (0 disables low) |
| `waiting` "Furnaces waiting for fuel" | condition, warn | Furnaces stuck waiting and fuel chest not empty |
| "Unknown fuel: <item>" | event, warn | `noteUnknownFuel`, inside the once-per-name block |
| "Jam cleared: <type>" | event, warn | `ejectStuck`, after the eject; detail = item, furnace, count |
| "Furnaces disconnected" | event, warn | `findFurnaces`, only when the count drops |
| "Smelter error, restarting" | event, crit | Main restart loop (2029), not on `Terminated` |
| "Smelter failed to start" | event, crit | Fatal startup branch (2049), not on `Terminated` |

Changes:
- Add `readLevels()` (item count, fuel count, output free and size; or "unreadable" if any call fails), called once per loop. `drawMonitorUnsafe` uses its result instead of reading chests itself (1181-1185), so there are no extra peripheral calls. When unreadable the monitor shows `?` for the three values and a red `CHEST NOT READABLE` banner. **Largest smelter change.**
- `watchWaiting` returns the stuck count (0 when paused). Then a new `reportStatus` raises or clears the four conditions. When unreadable, skip `watchWaiting`, raise `chest`, and leave the other three unchanged.
- `distributeFuel`: move the `totalFuel == 0` early return (654) to after the targets loop, so idle furnaces still reset `fuelCommitted` when the fuel chest is empty. Today a stale value can make an unfuelled furnace look fuelled, hiding it from `watchWaiting`.
- Add `notify.loop` to the `parallel.waitForAny` at 2017.

After a smelter restart, `waiting` (and `fuel` when it depends on stuck furnaces) returns only after `waitAlertSec`. Up to about 200 s this reuses the record (90 s grace plus 2 min reopen); longer settings create a new one.

Known limit (existing behaviour, not changed): a furnace that runs dry part-way through a batch is treated by `ejectStuck` as a jam, so that shows as "Jam cleared", not necessarily "Out of fuel".

### 8.2 Wool Farm (`wool_farm/wool_farm.lua`)
No shears-empty or storage-full alert exists today; both need **new detection**.

**`shears` condition**, evaluated after each successful `refillShearsOnce` pass by re-listing the shears chest and dispensers: crit "Out of shears" if no `minecraft:shears` are left and a dispenser has none; else warn "Shears low" if left <= `SHEARS_LOW` (new constant, 4; 0 disables); else clear. A failed or paused pass leaves it unchanged, except that the check also runs once at startup even when paused. The re-listing and evaluation need their own `pcall` (an escaped error would end `parallel.waitForAny` and stop the farm); on error leave the condition unchanged. While raised, `refillShearsLoop` sleeps 60 s instead of 600.

**`storage` condition**, crit "Wool storage full", detail = blocked colours plus "connect an empty chest, then tap Scan" (the chest list is only refreshed at startup and by Scan):
- `rebalanceColor` returns a **second** value (the first stays the moved count): *blocked* if the nearly full main chest still holds wool of that colour, nothing moved and no empty chest could be claimed; else *unknown* if a main chest it checked is missing or unreadable; else *clean*.
- `rebalanceAllColors` keeps per-colour state: blocked adds the colour; unknown leaves it; two consecutive clean passes remove it. Raise while any colour is listed, else clear.
- Limit: only the first nearly full main chest per colour is examined each pass, as today.
- Known limit: after a restart, if a colour is only *unknown* (or the startup shears check errors), the new run does not raise it, so the hub clears the old alert after 90 s although the fault may remain.

| Title | Type | Where |
|---|---|---|
| "No space for wool" | event, warn | `startDeposit` leftover loop, recognised wool only |
| "Wool <action> failed" | event, warn | `reportError` |
| "Wool save failed" | event, warn | `saveChestData` |
| "Rebalance failed" | event, warn | `rebalanceLoop` error branch |
| "Shear refill failed" | event, warn | `refillShearsLoop` error branch |
| "Wool farm failed to start" | event, crit | New check: no monitor (81); post, then error. Include and setup go above this |
| "Wool farm crashed" | event, crit | `pcall` the final `parallel.waitForAny` (1752). On `Terminated`, return normally (section 14); otherwise post and re-raise |

Send "Wool save failed", "Rebalance failed" and "Shear refill failed" only when that work starts failing, and again only after a success in between (otherwise each retry removes the ack). For shears, success is a `refillShearsOnce` pass without error; a paused cycle does not count.

Add `notify.loop` to line 1752. Other early errors are only seen as "offline" (for a source seen before).

### 8.3 Player Info (`player_info/player_info.lua`)
"<name> joined" and "<name> left" (info, in `playerJoining` / `playerLeaving`); "Player Info crashed" (crit, `pcall` line 822 as for wool, including the normal return on `Terminated`). Add `notify.loop` there. Never send marks, whispers or command replies: marks are private and the hub is shared.

### 8.4 NavHUD as a sender
Events only. Call `notify.tick()` from `runTick` in `mainLoop`.

| Title | Type | Where |
|---|---|---|
| "Intruder: <name>" / "Players already inside" | warn, `hud = false` | Event loop in `radarAlerts`; skip `radar.DEMO_NAMES` |
| "Save failed: <file>" | warn | `saveGraph`, `saveRadar`, `saveHud`, `saveVisits` (the latter three must check `store.save`'s result) |
| "Unreadable file: <file>" | warn | `main`, when a load reports `bad` or `restored`, or `loadHud` reports a broken `hud.cfg` |
| "NavHUD crashed" | crit | Before the final `error` |

Send "Save failed: <file>" only when saving that file starts failing, and again only after a successful save in between (`saveGraph` retries every 30 s).

### 8.5 Deliberately not sent
Routine logs; start, pause, config and mode changes; successful deposits, retrievals, scans and rebalances; claimed or freed chests; unsmeltable items moved; cleared fuel containers; chat command replies and navigation messages; the visit log; marks and whispers.

## 9. Tunables
| Name | Default | Where |
|---|---|---|
| `channel` / `key` | 4210 / "" | `basehub.cfg` |
| Heartbeat / min send gap | 10 s / 1 s | notify |
| Clear hold | 10 s | notify |
| Event buffer / age | 8 / 600 s | notify |
| Offline after | 45 s | hub |
| New-boot grace | 90 s | hub |
| Merge / reopen window | 120 s | hub |
| Warn events stay Active | 60 min | hub |
| New event records per source | 30 / min each for info and warn; crit unlimited | hub |
| Confirm window (Ack All, Forget) | 5 s | hub |
| Wrong-key log line | at most 1 per 30 s | hub |
| Record / source / condition caps | 150 / 20 / 10 | hub |
| Save interval | 5 s | hub |
| HUD send interval / min gap | 5 s / 1 s | hub |
| Alert lines / chars | 3 / 36 | hub |
| Hub stale after | 20 s | NavHUD |
| `outputWarnSlots` | 6 | smelter (existing) |
| `SHEARS_LOW` | 4 | wool |
| Refill sleep while `shears` is raised | 60 s | wool |

## 10. Testing outside Minecraft
- `navhud/tests/sim/run_lua.py` shim: add `textutils.serialise` / `unserialise` aliases and make serialising a repeated table an error.
- `status_hub/tests/run.py` (uses that runner on temp copies): `notify_test.lua` (fake `peripheral`, `redstone`, `fs`, `shell`, `os.epoch`: no modem, throwing transmit, stub include, send gap, clear hold, buffer, `hb`, bad config) and `hublib_test.lua` (every row of 4.1, Active rules, title colour, eviction, save round trip, junk, line selection; fed with real `notify` snapshots).
- NavHUD: `alerttest.lua`; `scen20.lua` (next free number) for panel, moved corners, `!hud alerts`, `HUB?` with and without a hub ever heard, idle mode, junk. Add a flagged modem and `redstone.getSides` to `mock_sched.lua` (else `strict.lua` complains).
- `run_all.py`: copy `../libs/notify.lua`; write `basehub.cfg` for `scen20` in `setup_scen`.
- Update `hudtest.lua` (its `!hud` list pattern gains `alerts` after `card`; check all `listLines` are at most 60 chars with every element in a bottom corner) and the `!hud` list expectation in `scen18.lua`. `scen17` golden output must pass **unchanged**.
- `tests/install_test.ps1` (phase 1): runs `install.ps1` against temporary folders only and checks A19.
- Smelter and wool changes, startup files, the monitor and real modems are checked in game.

## 11. Acceptance criteria
- [ ] A1. With no modem, and again with `notify.lua` deleted: all four programs start without errors; smelter moves items and its buttons work; wool deposits, retrieves and refreshes stock every 15 s; player_info answers `help`; NavHUD navigates and shows replies.
- [ ] A2. `hubsend warn "Test" "Hello"`, run on a computer other than the hub, appears on the monitor within 2 s with detail, and in the goggles within 4 s.
- [ ] A3. Empty smelter fuel with items queued: one crit within 5 s. Ack removes it from goggles; it stays in Active and the title stays red. Refuel: clears in 10-15 s with a duration in History.
- [ ] A4. Fuel and input chests empty, items placed by hand in a furnace: "Out of fuel" within `waitAlertSec` + 5 s.
- [ ] A5. Disconnect the fuel chest: "Chest missing", no new "Out of fuel", monitor shows `?`; reconnect clears it.
- [ ] A6. Empty shears chest and one empty dispenser: crit on the next pass (up to 10 min; restarting the program forces one). Restock with more than `SHEARS_LOW` spares left after refilling: clears within 90 s.
- [ ] A7. Main chest nearly full of its colour, that colour's existing backup chests full, no empty chest: alert after one pass (up to 60 s plus pass time). A chest nearly full of junk with an empty chest available: no alert. Connect an empty chest and Scan: clears within 3 min.
- [ ] A8. A new hub, or a restarted one that has heard nothing yet and has nothing Active, shows "No sources heard", not green. A smelter crash loop gives one record with a rising count, which returns to Active after Ack on the next repeat. An unacked crit event is still Active after 60 min (unit test). A failed smelter restart leaves old conditions in place and raises "offline".
- [ ] A9. Restart hub: records and acks kept, no duplicates, no "offline" for senders that are still running. Restart smelter during an alert (default `waitAlertSec`): no second record.
- [ ] A10. Stop a sender: "offline" appears 35-46 s later; restarting clears it.
- [ ] A11. An event sent while the hub is off for under 10 min arrives once.
- [ ] A12. Wrong key, invalid `channel` and malformed messages crash nothing; bad messages change nothing.
- [ ] A13. In game: a script that calls `os.queueEvent("x")`, then `notify.warn`, still receives `x`. Tapping wool and smelter buttons during alerts works, and NavHUD prints no "no tick" line.
- [ ] A14. Goggles show at most 3 alerts plus `+N more`, crit first, nothing for info or acked. `!hud alerts off|on` works for trusted players only. Moving alerts, card, radar and messages into one corner gives no overlap.
- [ ] A15. `HUB?` appears 15-20 s after the hub stops, and 20-21 s after starting NavHUD (with `basehub.cfg` and modem) while the hub is down.
- [ ] A16. On a 4x3 monitor: three views, selection kept across updates, paging, Ack, Ack All, Forget. Ack does nothing when the selected row is off the page; Ack All does nothing outside Active; Ack All and Forget act only on a confirming second tap within 5 s. A stale unacked crit stays red.
- [ ] A21. Phase 1 (sim): 32 `info` then one `crit` from one source within a minute: the crit is Active. A one-shot script sending three `warn`s in a row: all three arrive. A wrong-key message logs one terminal line. A `hubsend`-only source is not counted in `sources n/m`. A forgotten running source's condition returns unacked.
- [ ] A17. New tests and all NavHUD tests pass.
- [ ] A18. Auto-start, for hub, smelter, wool and player_info: a reboot starts the program, and one Ctrl+T while it is running returns to the shell with no restart. Hub, wool and player_info: after an error exit the program restarts in 5 s, and Ctrl+T during the countdown stops it. Smelter: a main loop error is restarted only by the smelter itself; Ctrl+T during that 5 s wait ends at the shell with no restart; Ctrl+T during startup sends no "Smelter failed to start".
- [ ] A19. Installer: `-WhatIf` changes nothing; no computer folder is ever assumed; each program gets exactly its files in 15, entry point last; overwritten files are backed up; an existing `smelter.cfg` and all data files are byte-identical afterwards; a missing `smelter.cfg` is copied; a non-empty `startup.lua` is kept without `-ReplaceStartup` and backed up then replaced with it; an empty one is replaced without the switch; smelter, wool and player_info install cleanly in phase 1.
- [ ] A20. With the shears chest disconnected, two or more failed passes give one "Shear refill failed" with count 1, and an ack stays. A failure after a successful pass sends it again (merged if within 2 min, per 4.1).

### Build order
**Phase 1:** `notify.lua`; `hublib` and hub UI (with the ButtonManager change); `hubsend`; hub `startup.lua`; `install.ps1`; their tests. **Then stop for the user to check in game.** Checkable then: A2 (monitor part), A8 (first sentence), A11, A12, A16, A17, A18 (hub), A19, A21. `hubsend` sends events only, so conditions and "offline" wait for phase 2 (unit tests cover them).

**Phase 2:** smelter and wool changes and their startup files; NavHUD; player_info and its startup file. All remaining criteria.

## 12. Later ideas
Ack from goggles; chat or speaker/redstone alarm for crit; signing and encryption; filters and mute; smaller monitor layout; flashing new warnings; chat query of alerts; NavHUD standing "save failing" and "detector lost" conditions; dropped-notification counts; clear history. From playtest 1 (`docs/reviews/base-status-hub-playtest1-rulings.md`): clock-jump guard against false "offline" after a pause; page indicator and a list that does not shift while reading; Ack feedback when nothing happens; History dates, resolve time and ordering; freeing slots held by one-shot sources; telling apart two computers with one source name; prefer an advanced, big-enough monitor and warn about basic ones; tab contrast after the in-game check.

## 13. Open questions (defaults assumed)
1. Which programs run on which computers, and can each take a modem? Default: separate computers, ender modems, one new hub computer.
2. Is your hub monitor at least 4x3? Smaller needs a second layout (extra work).
3. Is snooping or spoofing a concern? Default: shared key. If yes, a separate wired cable.
4. Player join/leave is history only and never reaches the goggles. Is that right?
5. Warnings, not only crits, stay in the goggles until acked on the monitor or expired. Too much?
6. Alerts in chat when not wearing goggles? Default no.
7. Resolved: smelter, wool farm and player_info get startup files (14).
8. NavHUD "radar detector lost" is left out of v1, and save failures are one-off events. Acceptable?
9. New: if the smelter's furnaces or chests take over about 10 s to attach after a reload, it stops with "Smelter failed to start" (existing behaviour). Default: no automatic retry.
10. New: are the in-game programs saved as `super_smelter`, `wool_farm` and `player_info`? The installer and startup files assume so.

## 14. Auto-start
Startup files are `<folder>/startup.lua` in `super_smelter`, `wool_farm`, `player_info` (and `status_hub`, section 5), installed in the computer's root. A normal Ctrl+T stop must never restart.

| Program | `startup.lua` | Program change needed |
|---|---|---|
| Hub | As `navhud/src/startup.lua`, running `status_hub` | Return normally on `Terminated` |
| Wool farm | Same loop, running `wool_farm` | Return normally on `Terminated` (8.2) |
| Player Info | Same loop, running `player_info` | Return normally on `Terminated` (8.3) |
| Super Smelter | **No loop:** a single `shell.run("super_smelter")` | Only the 8.1 `Terminated` check |

- Loop message: `<program> stopped with an error. Restarting in 5 s (Ctrl+T to cancel).` Each file has the same kind of header comment as NavHUD's.
- Smelter: it already restarts its own main loop and returns normally after Ctrl+T or a fatal startup error. Ctrl+T during its restart sleep ends it with an error, which an outer loop would wrongly restart. Never pass `setup`; that stays a manual command. If no chests are configured, the existing setup wizard waits for input.
- Known limit: Ctrl+T during wool farm's startup work, before its main loops run, may need a second Ctrl+T during the countdown.
- A wool or player_info crash loop merges into one crit record that returns to Active on each repeat.

## 15. Install script: `install.ps1`
At the `computercraft` root, Windows PowerShell 5.1, modelled on `navhud/install.ps1` (which stays NavHUD's installer).

```powershell
.\install.ps1 -Program hub -ComputerDir <folder> [-ReplaceStartup] [-WhatIf]
```

`-Program` (`hub`, `smelter`, `wool`, `player_info`, `hubsend`) and `-ComputerDir` are mandatory, with **no default folder**. The folder must already exist. It copies to local folders only and **cannot reach a remote server's computers**; the help text says so.

All files land in the computer's root. Copy in the order listed (entry point last):

| Program | Files, in order (source folder is the program's own unless shown) | Never overwritten |
|---|---|---|
| `hub` | `libs/notify.lua`, `libs/ButtonManager.lua`, `hublib.lua`, `startup.lua`, **`status_hub.lua`** | `hub_state`, `hub_state.tmp`, `hub_state.bad`, `ui_state.dat` |
| `smelter` | `libs/notify.lua`, `status_hub/hubsend.lua`, `smelter.cfg` (only if missing), `startup.lua`, **`super_smelter.lua`** | `smelter.cfg`, `smelter_setup`, `smelter_stats`, `smelter_state`, `smelter.log`, `smelter.log.old` |
| `wool` | `libs/notify.lua`, `libs/ButtonManager.lua`, `status_hub/hubsend.lua`, `startup.lua`, **`wool_farm.lua`** | `chest_wool_data`, `chest_wool_data.tmp`, `activity_log.dat`, `activity_log.dat.tmp`, `ui_state.dat` |
| `player_info` | `libs/notify.lua`, `status_hub/hubsend.lua`, `startup.lua`, **`player_info.lua`** | `player_data.txt`, `marks.txt` |
| `hubsend` (test sender) | `libs/notify.lua`, **`status_hub/hubsend.lua`** | none of its own |

- The data guard covers **every** name in the last column for every program, plus `basehub.cfg*` and NavHUD's `nav.db*`, `radar.db*`, `hud.cfg*`, `visits.db*`. These are hashed before and after; any change, removal or new data file fails loudly. The one exception is creating a missing `smelter.cfg`. The installer never creates `basehub.cfg`; it prints a reminder if it is missing.
- Other files: identical ones are skipped; changed ones are first backed up to `install-backups/<timestamp>-<program>/`.
- `startup.lua`: copied if missing, empty or whitespace only. If it differs and is non-empty, keep it and warn, unless `-ReplaceStartup` (back up, then replace). The rest of the install continues. If a file or folder named `startup` (no extension) exists, never touch it, skip `startup.lua` even with the switch, and warn.
- Phase 1: a missing source `startup.lua` is skipped with a "not in this build" line. If the entry source never mentions `notify`, install it anyway and print that this version sends no notifications yet. Any other missing source file aborts before anything is copied.
