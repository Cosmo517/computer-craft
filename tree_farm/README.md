# Tree farm turtle (`tree_farm`)

One CC:Tweaked turtle harvests and replants an oak farm, in a cycle: harvest,
wait `plantDelay`, plant, wait `harvestDelay`, harvest again. It finds its
position by GPS at every start, so a reboot, a server restart or Ctrl+T at any
moment is safe. It breaks only oak logs and oak leaves, nothing else.
Spec: `docs/features/tree-farm-oak.md`.

## 1. The farm

- Path columns every 3rd block, plus a path row at each end. Between the
  columns, strips 2 wide of dirt or grass for saplings. Default 4 strips, 14
  long: 13 wide x 16 deep.
- Nothing may stand on the paths. No flowers in or next to the farm (bee
  nests).
- Light: light does not pass through an opaque block, so a lamp under a path
  block does nothing. Use a light-emitting block (for example glowstone, a sea
  lantern or a shroomlight) **as the path floor block itself**: the turtle moves
  in the space above the floor, so it never touches it. Saplings need light 9 or
  more to grow; a dark farm also spawns mobs.
- Cobblestone ceiling about 10 blocks up, over the sapling squares only.
- Hopper minecart collection under the farm. The area stays chunk loaded.
- Home is the bottom-left corner path block. At turtle height: the **log chest
  directly behind** home and a **second chest directly to the left** (sticks,
  apples and so on go in; saplings come out).
- The left chest must offer the turtle only saplings: your sorting system takes
  out the sticks and apples the turtle puts there.
- **Keep free slots in the left chest** for those sticks, apples and surplus
  saplings. When it is full the turtle keeps what does not fit, carries on
  farming and shows "Left chest full: make room in it" (and the hub alert)
  until it has unloaded them; it tries at every visit home and every 30 s
  while waiting there. Only when its own inventory is almost full does it wait
  at home until there is room. Do not fill the chest to the top.
- Saplings: one full planting pass needs one per tree square, 2 x strips x
  length (112 for the default 4 x 14). The turtle carries at most 128 (slots 2
  and 3). It goes back for more at most once per planting pass; if they run out
  again, the remaining squares are planted in the next cycle.

## 2. GPS (4 host computers)

1. Craft 4 computers and 5 ender modems (4 hosts, 1 turtle).
2. Pick a spot outside the farm, all within one chunk that stays loaded, same
   dimension as the farm. Height does not matter with ender modems.
3. Place them **not all in one flat plane**, for example A = (X, Y, Z),
   B = (X+5, Y, Z), C = (X, Y, Z+5), D = (X, Y+5, Z) (a pillar above A).
4. Put an ender modem on each computer (hold the modem, sneak and right-click
   the computer).
5. For each: press F3, look at the **computer** (not the modem) and read
   "Targeted Block" x y z. Run `edit startup.lua`, enter one line with that
   computer's numbers, save, `reboot`:

       shell.run("gps", "host", 100, 80, -200)

6. Do not install the updater on the hosts (it would replace `startup.lua`).
7. Once the turtle has its ender modem (section 3, step 1), test on it with
   `gps locate`. It must match the turtle's own F3 Targeted Block. One wrong host
   coordinate gives wrong or no positions.

## 3. The turtle

1. Craft a turtle (normal or advanced). Put a **diamond pickaxe** in slot 1 and
   run `equip 1 left`; put the **ender modem** in slot 1 and run
   `equip 1 right`.
2. `label set treefarm`.
3. Place it on the home block **facing into the farm, up the first path**.
4. Slot 1: **64 oak logs** (its fuel). Slots 2 and 3: oak saplings or empty.
   Slots 4 to 16: empty.
5. Put saplings in the left chest.
6. Install the updater (main README), choose `tree_farm`. If there is no
   `basehub.cfg`, it offers to set up alerts: press Enter and type the same
   channel and key as on every other computer (section 4), or wait 20 s to
   skip (it asks again at the next boot; N never asks again).
7. Answer the farm's setup questions: number of strips, strip length
   (saplings in a row, not counting the end paths), then confirm the home
   position and facing it measured.

`tree_farm setup` forgets the farm and asks again (after moving the farm or
the home block, or changing its size).

## 4. Status hub alerts (optional; the farm runs without them)

- The hub (the NavHUD computer, `status_hub/README.md`) needs an **ender or
  wireless modem directly on one of its sides** and must stay loaded. A hub
  with only a wired modem cannot hear the turtle. Wireless works only within
  range.
- The turtle uses its equipped ender modem; nothing else to attach.
- `basehub.cfg` holds the channel and key; use the same on every computer.
  The updater offers to create it at boot (step 6). To change it: stop the farm
  (Ctrl+T), run `startup basehub` (Enter keeps a value, `-` empties the key),
  then reboot. By hand: `edit basehub.cfg`, for example
  `{ channel = 4210, key = "change-me" }`. A missing file means channel 4210
  and an empty key. A key that differs from the hub's is refused by the hub,
  which shows a "wrong key" warning naming this turtle's computer id.
- Alerts: Turtle blocked, the four chest problems, No GPS fix / GPS
  inconsistent, Out of fuel, Out of saplings (warning), Turtle outside farm
  (critical). After Q, Ctrl+T or any stop the hub shows `tree_farm: offline`
  after about 45 s; that is expected.
- **Out of saplings** is raised when a planting phase is skipped for lack of
  saplings, or runs short after its one restock. Saplings from harvesting do
  not clear it. It clears when a home visit takes saplings **from the left
  chest** and slots 2 and 3 then hold at least 16, or when a planting pass
  finishes without running short. Restocking the chest during a countdown
  clears it at the next home visit, not at once.

## 5. Running it

Positions on the screen and in alerts are farm coordinates: **u** = blocks to
the right of home, **v** = blocks forward into the farm, **h** = blocks above
home level. Home is u=0 v=0 h=0; alerts also give the world x y z.

- `tree_farm.cfg`: `plantDelay` (default 120) and `harvestDelay` (default 300),
  whole seconds 0-3600. A bad file is named on screen, sent as a critical alert,
  and the turtle does not move.
- **Q**: finishes the current tree or square, walks home, unloads and stops. In a
  wait (countdown, GPS, blocked, fuel, chest) it stops at once where it is and
  says whether that is home.
- **Ctrl+T**: stops at once. The next start (`tree_farm` or a reboot) carries on.
- Every problem it waits for is on screen with what to do and the retry
  countdown: something on a path (remove it; it never breaks it), no GPS,
  fuel (put oak logs in slot 1), a missing or full chest, or the turtle outside
  the farm (put it back at home).

## 6. Tests

    python tree_farm\tests\run.py            # all simulated criteria, LuaJIT and Lua 5.1 (a few minutes)
    python tree_farm\tests\run.py --quick    # LuaJIT only
    python tree_farm\tests\run.py -v C9 C13  # some criteria, every check printed

`tree_farm/tests/sim/tfsim.lua` simulates the turtle, its world (blocks,
replaceable blocks, chests, player-like obstacles), GPS, the status hub radio,
`parallel`, events and timers, and power cuts before or after any turtle
command or disk change (the disk comes from `updater/tests/sim/ccsim.lua`). Its
header lists what was checked against the CC:Tweaked source. Every run also
asserts that nothing but oak logs and leaves is broken or replaced and that the
turtle never leaves the legal positions (one block outside only while getting
its heading or getting back in). Not simulated: tree growth, item entities,
real trilateration. Check new behaviour on a real turtle too.
