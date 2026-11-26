# Review: Base Status Hub (v1)

Spec: `docs/features/base-status-hub.md`. Reviewed 2026-11-25 against the source tree.

## Re-review of revision 2 (second and final round)

### Verdict: Approve with changes

No Must fix remains. The items below are small clarifications that can go into the spec or be handed to the engineer without another review. The first review follows, unchanged, for the record.

Checked against NavHUD `master` at `e50d93b` (a clean working tree was not verified). Newly cited lines, function names, `scen20` as the next free number, and the `hudtest` / `scen18` expectations match the code. Nothing was run.

### Previous Must fixes

| Item | Result |
|---|---|
| M1 NavHUD section | Resolved. Panel element, `!hud` control, function names, test and installer changes all fit the current code |
| M2 Wired network | Resolved. Isolated notification cable, with the reason stated |
| M3 False "All clear" | Resolved, all six cases |
| M4 Smelter silent stop | Resolved, including the stale `fuelCommitted` path. The partial-batch limit is documented |
| M5 Wool storage | Resolved. Second return value is safe at the existing sum; unknown and two-pass rules cover false clear and flapping |
| M6 Goggle selection | Resolved by moving selection to the hub. Ordering needs one definition (R1) |

### Previous Should fixes
S1, S2, S3, S5 and S6 are resolved. S4 is resolved apart from R3. S7 is resolved apart from R6.

### Rejected or modified points

| Point | Judgement |
|---|---|
| Reopen window 2 min, not 10 | **Accept.** A reopen keeps the ack, so a longer window would keep a real new outage off the goggles. The shorter window is safer |
| "Furnaces disconnected" kept | **Accept.** It only fires on a drop in count and merges repeats |
| NavHUD save failures as events | **Accept with R2.** No "resolved" state is a fair v1 limit, provided retries do not nag |
| Ack always removed on a repeat | **Accept.** Simple and closes the crash-loop hole. Control the nag at the senders (R2) |
| Scan instead of rescanning for backup chests | **Accept.** It follows the program's on-demand scan design, and the detail text and A7 now say so |

### New changes checked
- **`distributeFuel` move: safe.** The targets loop does not touch the fuel chest, the early return still precedes any push, and idle furnaces now reset as they already do when fuel is present. A missing or unreadable fuel chest causes no new calls on it.
- **`listLines`: fits.** Worst case with every element at `bottom` is 53 characters on line 1; lines 2 and 3 are shorter. The short corner names are accepted back by `!hud move`. `scen17` should be unaffected, since it runs no `!hud` command and has no alerts or `basehub.cfg`.

### Should fix

- **R1. Define "most recently seen" (6.1).** A condition is re-sent every 10 s. Read literally, standing warn conditions reshuffle on each heartbeat and outrank a new warn event, which may never leave "+N more". Order by the time the record was raised, reopened, escalated or (for events) last repeated; a heartbeat does not count. Use the same meaning for "newest" in the Active view.
- **R2. Repeating faults will nag.** `saveGraph` retries every 30 s and `rebalanceLoop` every 60 s. Each repeat removes the ack, so the warning returns to the goggles and cannot be silenced without hiding all alerts. Send "Save failed", "Wool save failed" and "Rebalance failed" once when work starts failing, and again only after a success in between.
- **R3. Guard the stub in NavHUD.** With `notify.lua` missing, the stub's `notify.config` returns nothing, while 6.3 passes it to `alertlib` and opens `channel + 1`. Unguarded, NavHUD would crash at start and A1 would fail. State that a nil config disables receiving.
- **R4. Protect the new shears check.** The re-listing in 8.2 runs after the `pcall`-wrapped pass. An error there would end `parallel.waitForAny` and stop the whole wool farm. Require it to be protected, with an error leaving the condition unchanged.

### Consider
- **R5.** "Unchanged" conditions do not survive a sender restart: with refill paused (restored from saved UI state), or the pass failing, the new run never raises `shears`, so the hub clears it after 90 s although shears may still be out. The same applies to an `unknown` storage colour. Either accept this as a stated limit or evaluate shears once at startup even when paused.
- **R6.** A7 needs "existing backup chests for that colour are full"; with room in a backup, no alert is correct.
- **R7.** Say that repeated-event merging applies to event records only, never to a condition with the same title.

## First review (revision 1)

### Verdict: Revise and re-review

**Working well (keep):** hub as the only source of truth, full-snapshot heartbeats, a send-only library that never yields or errors, safe stub include, nothing received ever triggers an action, `hublib` kept pure, and no hub alerts in toasts or chat.

**Note:** NavHUD source changed while this review was in progress (HUD settings and then the visit log landed: `hudcfg.lua`, `visitlib.lua`, scen18, scen19).

## Must fix

### M1. Section 6 and the NavHUD test plan target code that no longer exists
- All 2D elements are now "panels" placed by `hudcfg.layout`; `ELEMENTS = status, card, radar, messages`, each movable and switchable with `!hud`. `drawCard` no longer draws at a fixed spot, so "record its bottom edge, 4 px below" is obsolete, and a fixed top-right card would overlap anything the user moved there.
- `scen15.lua` to `scen19.lua` already exist. "Add `scen15.lua`" would overwrite a test.
- Most NavHUD line numbers are wrong. At first read only `HELP (625)` matched and the rest were off by 8; they have moved again since. Latest seen: HELP 686, COMMANDS 1124, drawStatus 1233, drawCard 1248, radarAlerts 1565 (intruder loop 1581), tick 1638, mainLoop 1742, main 1793, crash `error` 1826.
- **Change:** add an `alerts` element to `hudcfg` (default top-right, stacked after `card`), draw it with `newPanel`, and widen the status panel for `HUB?`. Use `!hud alerts on/off` and drop `!alerts off/on` (the new one lets any stranger hide alerts, while `!hud` needs trust). Update `hudtest` (it asserts three `listLines`), `!hud` usage text and A10. Cite function names, take the next free scenario number, and start NavHUD work only after the in-progress change is finished.

### M2. The wired-network advice can move items between systems
Sections 2 and 2.1 and question 3 recommend putting all computers on one cable network. `wool_farm.lua:291` finds every networked chest, and `getUnassignedEmptyChests` (381) claims any empty, unassigned one as backup storage. An empty smelter input, fuel or output chest would get wool pushed into it. `refillShearsOnce` would also fill every networked dispenser, and the smelter setup would see all chests. The monitor warning covers the least harmful case.
- **Change:** delete "put all computers on one cable network". If wired is offered, require a separate notification cable on its own side modem, never joined to any machine cabling.

### M3. "All clear" can be shown while something is broken
1. **Acked crash loop is silent.** A repeat within 60 s keeps the ack. An acked event leaves Active, so a smelter crashing every 5 s shows "All clear" indefinitely.
2. **Unacked crit events expire.** After 60 min "Smelter failed to start" or "Wool farm crashed" leaves Active unseen.
3. **Failed restart erases evidence.** A restarted smelter whose `init` fails sends only the crit event, with a new `boot` and `hb = 0`. By the table, old conditions clear after 90 s as "sender restarted" and the source becomes "not monitored", so no offline warning follows.
4. **Nothing heard** (wrong key or channel, fresh install) shows green "All clear".
5. **Acked active crit** (still out of fuel) gives a green title bar.
6. **NavHUD started while the hub is down** shows neither card nor `HUB?`.
- **Change:** a repeated crit/warn event removes the ack (or does so at most every N minutes); unacked crit stays Active until acked; an `hb = 0` snapshot never clears conditions or turns off offline monitoring; green "All clear" only with at least one source and nothing active, otherwise "No sources heard" or a neutral colour; show `HUB?` after 20 s when `hub.cfg` and a modem are present, even if the hub was never heard.

### M4. Smelter can stop with no alert
`fuel` needs fuel chest empty and input items > 0; `waiting` needs the fuel chest not empty. If the last items are loaded and fuel then runs out, the input is empty, furnaces wait forever, and both conditions clear.
- **Change:** raise `fuel` when the fuel chest is empty and (input items > 0 or any furnace is stuck waiting).

### M5. "Wool storage full" gives false, stuck and early-cleared alerts
- **False and permanent:** "nearly full" counts occupied slots, but only the assigned colour is moved. A main chest filled with another colour or junk moves 0 even with free backups.
- **A4 is false:** `chestsByName` is refreshed only at startup and by Scan (290, 423, 1145, 1148). Connecting a new backup chest, the obvious fix, never clears the alert.
- **Crash risk:** if "blocked" is the first return value, `totalMoved + rebalanceColor(...)` (940) errors.
- **False clear:** an unreadable main chest counts as not blocked.
- **Flapping:** a backup with a little room alternates moved/blocked on successive 60 s passes.
- **Change:** blocked only if the chest still holds movable wool of that colour, nothing moved and no empty chest could be claimed; return it as a second value; hold state when a chest is unreadable; require two consecutive clean passes to clear; either rescan the chest list in the rebalance pass or put "connect a chest, then tap Scan" in the detail and A4.

### M6. Goggle selection rules are incomplete and conflict
- A crit event older than 120 s is still sent (`pinned = false`), but table 6.2 has no row for unpinned crit.
- "(event) 120 s old" (6.2) conflicts with "last seen under 120 s ago" (6.1); `age` is from first occurrence.
- The single summary line is "`+N more` or `+N warnings`" with no rule when both apply, or for hidden pinned crits.
- **Change (simplest):** the hub does all selection and sends the final lines plus one `more` count; NavHUD only draws them and handles staleness. If the 12 s flash is kept, write one table covering every severity, pinned state and overflow case.

## Should fix

- **S1. Re-raise and flapping.** Say whether raising a cleared key reopens the record or makes a new one. `output` can toggle warn/crit as items arrive at a full chest, removing the ack each time. Suggest: reopen within 10 min, and drop the ack only when severity exceeds the highest acked. Also, an output inventory with `outputWarnSlots` (6) or fewer slots warns forever, as does a farm that normally keeps 4 or fewer spare shears. Make both thresholds explicit and tunable.
- **S2. Info conditions contradict "info = history only"** (Active lists all uncleared conditions, so a paused program blocks "All clear"). `shears_paused` is also evaluated only once per refill sleep, so it can lag 10 minutes both ways. Cut both paused conditions, or raise and clear in the toggle handler (1680) and state the Active rule.
- **S3. "All notifications" coverage.** Missing: wool "Save error" (`saveChestData`, 274), NavHUD `hud.cfg` and `visits.db` save failures, NavHUD "file was unreadable, moved to .bad" at load. Wool startup errors before line 1752 (for example the monitor at 82) are not wrapped. Add them, and list what is deliberately excluded (routine logs, deposits, rebalances, chat replies, marks) so the user can agree. Join/leave being history-only means they never reach the goggles; say so when asking question 4.
- **S4. Config and deployment.** `hub.cfg` sits beside NavHUD's `hud.cfg`, one letter apart; rename (e.g. `basehub.cfg`). `install.ps1` copies only `src/*.lua`, NAVHUD.md and tests, so it needs `libs/notify.lua` and must protect the new config. Say who loads the config for the hub and `alertlib` (no loader is in the `notify` API), and whether NavHUD still displays alerts without `notify.lua`.
- **S5. Test harness.** The `run_lua.py` shim defines `textutils.serialize` only: no `serialise`, and no rejection of repeated tables, so the stated serialise test cannot work as written. Name the shim changes.
- **S6. Smelter details.** Say what the monitor shows when `readLevels` returns "unreadable", and that `watchWaiting`/`reportStatus` skip on it. `waiting` is re-raised only after `waitAlertSec`; above about 85 s it misses the 90 s grace and A5 fails.
- **S7. Acceptance criteria.**
  - A6 is wrong: 45 s runs from the last message, so offline appears about 35-46 s after stopping.
  - A1 and A9 "as before": list the observable checks.
  - A4 and A11 "about": give ranges (HUB? is 15-20 s after the hub stops). A4 needs "up to 10 min to raise" and an empty dispenser for crit.
  - `hubsend` must run on a computer other than the hub; say so in A2.
  - Add criteria for M3 cases, M4, "Chest missing", crash loop giving one record, and NavHUD alerts with moved HUD elements.

## Consider (scope cuts for v1)

| Cut | What is lost |
|---|---|
| `!alerts` query command (keep `!hud alerts on/off`) | Reading titles in chat |
| 12 s warn flash, `pinned`, age ticking on NavHUD (show top 3 unacked, crit first) | Warnings occupy lines until acked |
| "Notifications missed" gap record and flood "suppressed" record (drop silently or keep only the limit) | No visibility of dropped events |
| Both paused conditions, "Unsmeltable moved", "Furnaces disconnected" (if the user does not care) | Minor history entries |
| `shears_err`, `rebalance_err` as conditions (plain events) | No auto "resolved" for these |
| Clear History and its confirm (the 150 cap already trims) | Manual wipe |
| Small-monitor second layout (support one layout, minimum 4x3) | 3x2 monitors; ask question 2 first |
| NavHUD `save` and `detector` conditions (second pass) | NavHUD faults only on its own screen. This narrows "all programs", so confirm with the user |
| `name#cid` display | Telling apart same-named sources |

Keep: three views with Forget, the event buffer, coalescing, the smelter level refactor.

Also: set NavHUD `dirty` only when displayed lines change (hub messages every 5 s would otherwise end idle mode); validate `channel` is a number in 0-65534; define behaviour at the 21st source and 11th condition.

## Verification notes
- Cited lines in `super_smelter.lua`, `wool_farm.lua` and `player_info.lua` match, as do the three `parallel.waitForAny` hook points (2017, 1752, 822). Referenced existing files exist (NAVHUD.md is `navhud/docs/NAVHUD.md`).
- ButtonManager claims are correct: single list colour, `setListItems` resets scroll and selection, `wrapText` does not split words.
- CC:Tweaked, from general knowledge, not tested in game: `modem.transmit` not being a main-thread call, `redstone.getSides`, `getType(side)` returning `"modem"`, program-relative `require` with a per-run module cache, and `textutils.serialise` rejecting repeats all look right. Keep A9 as the in-game check for transmit.
