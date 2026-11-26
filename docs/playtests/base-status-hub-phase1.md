# Playtest: base status hub, phase 1

Date: 2026-11-25. Build: working tree (hub files not yet committed).

## Verdict

Every phase 1 criterion that can be checked outside Minecraft passes. One Major
installer bug (the dry run gives false results) should be fixed before the
in-game check, because the README tells the user to dry run first. A second
Major bug (hub timer can be lost) is severe but was only forced artificially.

## How it was tested

- `python status_hub\tests\run.py`: all pass (LuaJIT and Lua 5.1; installer 32/32).
- `python navhud\tests\run_all.py`: all pass.
- `status_hub\tests\hubsim.py` with my own command scripts.
- A scratch copy of the harness with extra commands (`put` a state file, `pause`
  the game, `droptimer`, fail on write, run Lua). Marked **[scratch]** below.
- `hubsend.lua` run against mocks.
- `install.ps1` run from a temp copy of the sources into temp folders only.
- Code reading of `notify.lua`, `hublib.lua`, `status_hub.lua`, `startup.lua`,
  and CC:Tweaked source for the event queue, `require`, `textutils`, `peripheral`.

No source file or existing test was changed (hashes compared). Nothing was
written to a Minecraft folder. No git changes.

## Acceptance criteria (phase 1)

| ID | Result | Notes |
|---|---|---|
| A2 (monitor part) | Pass (sim) | Row and detail appear at once |
| A8 (first sentence) | Pass (sim) | Grey "No sources heard" on new hub; unacked crit still Active after 61 min |
| A11 | Pass (sim) | For a sender that keeps running. A one-shot `hubsend` sent while the hub is off is lost, as the spec allows |
| A12 | Pass (sim) | Wrong key, bad channel and junk change nothing. See B5 for the misleading config message |
| A16 | Pass (sim) | Views, selection, paging, Ack, Ack All, Forget at 79x38. See D5, D7 |
| A17 | Pass | Hub tests and NavHUD tests |
| A18 (hub) | Not verifiable here | `startup_test` passes and the code looks right; reboot and Ctrl+T need the game |
| A19 | Pass as written | `-WhatIf` changes nothing, file sets and order correct, data files unchanged. But see B1 and B8 |

## Bugs

### Major

**B1. `install.ps1 -WhatIf` reports changed files as "same".** Reproduced every time.
1. Make an empty temp folder `C`; run `.\install.ps1 -Program hub -ComputerDir C`.
2. Put the text `old` in `C\hublib.lua`.
3. Run the same command with `-WhatIf`.
- Expected: it says `hublib.lua` would be backed up and overwritten.
- Actual: `same     hublib.lua`, `0 copied, 4 unchanged`, mixed with noise lines
  `What if: Performing the operation "Retrieve the value for property 'ProviderPath'" ...`.
  A real run does overwrite it. A customised `startup.lua` also shows as `same`
  instead of the "kept ... yours differs" warning. Only missing files are reported correctly.
- Cause (verified standalone, PowerShell 5.1.26100): `Get-FileHash` returns
  nothing while `$WhatIfPreference` is true, so both hashes are empty and compare equal.
- Likely fix: set `$WhatIfPreference = $false` inside the hashing helpers. Add a
  test that checks the dry-run output, not only that nothing changed.

**B2. If the hub's 1 s timer event is ever lost, the hub half-dies silently.**
**[scratch]**, trigger forced; not observed in a natural run.
1. `start`; `sender m 4 loop`; `wait 12`; `droptimer`; `loop m off`.
2. `sender o 6`; `warn o "after timer lost" "x"`; `wait 7200`.
- Expected: `m offline` after about 45 s; state saved; HUD message every 5 s.
- Actual: two hours later `m` still shows `online`, there is no offline record,
  the new warning is not saved to disk, and no HUD message has been sent since
  the last modem message (the hub now only reacts to messages and taps). The
  monitor kept showing `WARN 1` past the 60 min expiry until a tap, then turned
  green "All clear" with the dead source still `online`.
- Why it can happen: CC:Tweaked silently drops events when a computer already has
  256 queued (checked in `ComputerExecutor.java`), and the timer is re-armed only
  when its event arrives (`status_hub.lua` 392-395). `notify.crit` bypasses the
  1 s gap: 400 `crit` calls in a loop made 400 transmissions. Whether a real hub
  falls that far behind is **unverified in game**.
- Possible fix: on any event, start a new timer if no tick has run for a few seconds.

### Minor

**B3. "Last heard" and "Last:" go back in time after a hub restart.**
`start`; `sender smelter 5 loop`; `raise smelter fuel crit "Out of fuel" "d"`;
`wait 3600`; `loop smelter off`; `restart`; open Sources, wait 46.
- Expected: last heard about 01:00.
- Actual: `offline ... last 00:00`, and the condition detail shows `Last: 00:00:00`
  (it showed 01:00:00 before the restart). Heartbeats do not mark the state
  changed, so these times are not saved, even on Ctrl+T. A user would think the
  sender died an hour earlier.

**B4. The hub computer's screen cuts off what matters.** `detach modem`; `start`; `term`.
- The `Header:` line is full at 51 columns after `sources 0/0`, so no flag
  (`DISK`, `SOURCES FULL`, `NO KEY`...) is ever visible there.
- Log lines are cut: `NO MONITOR: attach an advanced monitor, 4x`,
  `hub_state was unreadable: moved to hub_sta`. Runtime errors show only the
  start of the file path, not the message (**[scratch]**, longer path than in game;
  the cut itself is real).
- README says this screen shows "the last messages". Received notifications are
  never listed; only hub log lines are. With no monitor you see counts only.

**B5. A broken `basehub.cfg` is reported as missing, or accepted silently.**
- `cfg "channel = 4300, key = [[secret]]"` (braces forgotten), `start`, `term`:
  shows `basehub.cfg not found, using defaults` and `NO KEY`. The file exists.
- `cfg "{ channel = [[4300]], Key = [[secret]] }"`: shows `Config: basehub.cfg`,
  then channel 4210 and `NO KEY` with no warning.
- `hubsend` also prints "not found" for the first case, and prints `Sent ...`
  without saying the key is empty.

**B6. Header flags are cut when several are present; `DISK` is lost first.**
`cfg {channel=4210,key=[[]]}`; `start`; 21 loop senders each raising a crit;
`failwrites on`; `detach modem`; `tap "Ack All"`; `wait 6`.
- Actual row 1: `... sources 20/20 SOURCES FULL  NO KEY  NO MODEM  ` and no `DISK`,
  although the save is failing.

**B7. "Monitor too small" is itself cut on a small monitor.** `detach monitor`;
`start`; `monitor 15 10 left` (1x1 block) shows `Monitor too sma`.

**B8. Two installs of the same program in the same second overwrite each other's backup.**
Give temp folders A and B different `hubsend.lua` files, then
`foreach ($t in A,B) { .\install.ps1 -Program hubsend -ComputerDir $t }`.
Both report `old copy in install-backups\<same stamp>-hubsend`; only B's file is
there. A's is gone. Needs a loop or pasted commands. The folder name also does
not say which computer a backup came from.

**B9. Any error during a redraw freezes the monitor for good and stops the HUD.**
**[scratch]**, trigger needs a hand-edited state file. Put a `hub_state` whose one
record has `detail = {}`, start, tap the row, then send a new crit.
- Actual: the monitor never updates again (`CRIT 1` while the terminal says
  `CRIT 2`), no HUD message in 60 s, tabs and Ack All do nothing visible, no restart.
- Cause: the error leaves `BM.beginUpdate` unbalanced; in `tick`, the failed
  `refresh` also skips `sendHud`.
- Related: a state with `cleared = "x"` crashes the hub at start. The file is not
  moved to `hub_state.bad`, so each restart would crash again.

**B10. A `monitor_resize` that ends at the same size leaves a blank screen.**
`start`; `sender a 2`; `warn a "x" "y"`; `wait 1`; `resize 79 38`; `wait 5`; `screen`.
The mock clears the monitor on resize and the hub redraws nothing. Whether a real
monitor can do this (block broken and replaced very fast) is unverified.

**B11. README: smelter, wool and player_info installs also replace the program.**
README says they copy `notify.lua` and `hubsend.lua` "beside the unchanged
programs". Installing `smelter` over an edited `super_smelter.lua` overwrote it
(with a backup). The installer matches spec section 15; the wording does not.

**B12. Small items.**
- `hubsend warn Fuel is out` sends title `Fuel`, detail `is`; `out` is dropped silently.
- A folder named `startup.lua`, or a locked destination file, aborts the install
  midway: new libraries beside the old entry program. The error is shown.
- README in-game step 5: repeating the same title merges into one row, and `info`
  never shows in Active, so say "at least 21 warnings with different titles".

## Design and feel issues (spec-conformant unless noted)

**D1. A flood silently eats a critical alert.** `sender flood 11`; 32 `info` with
different titles, 1.05 s apart; then `crit flood "CRIT AFTER FLOOD"`. It is not
in Active, even 90 s later; no record is made (so none in History or the goggles)
and nothing on screen says anything was dropped. Info events use up the same 30-per-minute budget.
Suggestion: exempt crit, or count and show drops.

**D2. One-shot scripts lose events.** `sender job 3`; `warn job "Step 1 failed"`;
`warn job "Step 2 failed"`; `info job "done"`; `wait 30`. Only Step 1 arrives,
because the others fall in the 1 s gap and the script never ticks again. This
defeats "post a notification in one line" and the README does not warn.
Likewise `notify.raise` from a one-shot script makes a condition that never
clears (`clear` does nothing; only Forget removes it).

**D3. Healthy looks broken.** After the first test the header reads
`sources 0/1 ... All clear`. One-shot sources count as known but never online and
stay until forgotten (and use up the 20 slots).

**D4. Pausing the game can raise false "offline" alerts.** **[scratch]**: two loop
senders, `wait 12`, wall clock jumps 300 s with no timers, `wait 3`: History gains
`smelter offline ... resolved after 0s`. It depends on whose timer fires first.
Same risk after a long server stall. Unverified in game.

**D5. The list moves under the user.**
- New records push rows down while you read page 2 (rows moved by three in my run).
- Ack works on a selection that is no longer on screen: select on page 2, Page Up,
  Ack, and the unseen record is acked. The detail panel is the only clue.
- No "page 2 of 8"; the scroll bar is a grey strip with a lone `^` or `v`.

**D6. Acks come back after flapping.** An acked `offline` that recurs within 2 min
shows `x2 ACK` and is not sent to the goggles. Forget on a running sender returns
its condition within 10 s, still acked.

**D7. Destructive buttons are easy to hit.** `Ack All` and `Forget` act on one tap.
`Ack All` also works from History and Sources, where you cannot see what it
affects. `Forget` sits where `Ack` was. `Ack` with nothing selected, or on an
inactive record, gives no feedback.

**D8. History is hard to read back.** Times have no date. Order is by raise time,
so a long alert that just resolved is buried pages down. The resolve time is never
shown. From code: with `resolved after ...`, list titles are cut to about 30
characters or fewer.

**D9. Troubleshooting a silent sender.** A wrong key leaves no trace on the hub.
A terminal line such as `ignored message: wrong key (computer 12)` would help.
Two computers using one source name look identical in the list and goggles.

**D10. Readability.** A stale critical turns dim grey under a red title bar, so it
looks handled, and `STALE` replaces `ACK`. Unselected tabs are black on grey.
In-game contrast is unverified.

**D11. From code only.** The hub takes the first monitor found, even if it is too
small and another is big enough; it also accepts a basic monitor, which cannot be
touched, without saying so.

## What felt good

- Layout is clear: counts and colour in row 1, list, detail, four large buttons.
- Selection follows the record through new arrivals and re-sorting.
- Acks save at once; Ctrl+T and restart keep records; no duplicates or false
  offline for senders that kept running.
- Garbage and empty state files go to `hub_state.bad`; a leftover `.tmp` is recovered.
- A failed write shows `DISK`, keeps the old file and retries successfully.
- Missing monitor or modem is reported and picked up when attached; 100x38,
  121x52 and 164x81 lay out correctly.
- 20-source and 150-record limits held; state was about 81 KB at 144 records.
- Installer left all 23 planted data files unchanged for all five programs, and
  handled brackets in paths, relative paths, empty and BOM-only `startup.lua`.
- CC:Tweaked's `require` loads modules in the program's environment, so `shell`
  should be visible inside `notify.lua` (part of A13; confirm in game).

## Mock realism gaps

| Mock | CC:Tweaked | Effect |
|---|---|---|
| Unlimited event queue | Drops beyond 256 | Hides B2 |
| Write fails only at `fs.open` | Can fail during `write`; has a capacity | Mid-write path untested by the suite (passed in my scratch test) |
| `textutils` writes keyword keys bare | Brackets them | A condition key such as `end` would corrupt state in the sim only (from code) |
| Detached monitor object still accepts writes | Wrapped calls return nil | Detach race not modelled (from code, looks self-healing) |
| Peripherals listed alphabetically | Listed in side order | Which monitor is picked differs |
| No game pause or lag | Timers stop, wall clock runs | Hides D4 |

## Could not test

Anything in game: real touch coordinates, colours and glyphs, modems (range,
dimensions, wired), chunk loading, reboot auto-start, real Ctrl+T, Cobalt
behaviour and speed with 150 records, the real disk limit, a default PowerShell
execution policy (all my runs used Bypass; the README's `.\install.ps1` line may
need it), NavHUD display and the phase 2 senders.

## Harness requests

1. `pause <s>`: advance `os.epoch` without firing timers or sender ticks (D4).
2. A 256-event queue limit with drops, and `droptimer` (B2).
3. `put <file> <text>` to plant state and config files with any content (B9).
4. Disk model: failure on `write`/`close` and a size limit.
5. Run the real `hubsend.lua` and `startup.lua` inside the harness.
6. Several monitors at once, side-order peripheral names, detached wrappers
   returning nil.
7. Keyword-safe `textutils.serialise` in the shim.
8. An option to hide blank rows in `screen`, and no reprint of the whole terminal
   history in `log`.
9. An `install_test.ps1` case that asserts the `-WhatIf` output (B1).
