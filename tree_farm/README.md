# Tree farm turtle (`tree_farm`)

One CC:Tweaked turtle harvests and replants an oak farm or a small (1x1)
spruce farm, in a cycle: harvest, wait `plantDelay`, plant, wait
`harvestDelay`, harvest again. Each farm has its own turtle running the same
program; the farm type (oak or spruce) is chosen once, at setup. It finds its
position by GPS at every start, so a reboot, a server restart or Ctrl+T at any
moment is safe. It breaks only the logs and leaves of its own species, nothing
else. Specs: `docs/features/tree-farm-oak.md`, `docs/features/tree-farm-spruce.md`.
Sections 1 to 6 describe the oak farm; section 7 what differs for spruce.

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
7. Answer the farm's setup questions: farm type (`1` oak, `2` spruce; Enter
   takes the one in brackets: the kind of sapling the turtle holds, else oak),
   number of strips, strip length (saplings in a row, not counting the end
   paths), then confirm the home position, facing and farm type it shows
   (`Oak farm.`; `Oak farm (I hold no sapling).` when it holds none; a `Note:`
   line if the saplings held are of the other kind). A set-up turtle is never
   asked again.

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
- The oak turtle sends as source `tree_farm`, a spruce turtle as
  `spruce_farm` (so the goggles tell the farms apart). A turtle set up as the
  wrong type and then set up again leaves its old source on the hub: forget it
  there (`!alerts forget tree_farm#<computer id>`).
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
  fuel (put logs of its species in slot 1), a missing or full chest, or the turtle outside
  the farm (put it back at home).

## 6. Tests

    python tree_farm\tests\run.py            # all simulated criteria, LuaJIT and Lua 5.1 (a few minutes)
    python tree_farm\tests\run.py --quick    # LuaJIT only
    python tree_farm\tests\run.py -v C9 C13  # some criteria, every check printed
    python tree_farm\tests\run.py S4 S9      # spruce criteria (spruce_test.lua)

`tree_farm_test.lua` holds the oak criteria (C, P), `spruce_test.lua` the
spruce ones (S). S2 and S3 run the oak program as of commit 4b9e7a2
(`tests/fixtures/tree_farm_4b9e7a2.lua`) against the current one: an oak
turtle must behave identically apart from the setup question, and survive an
update at any moment. Keep that fixture unchanged.

`tree_farm/tests/sim/tfsim.lua` simulates the turtle, its world (blocks,
replaceable blocks, chests, player-like obstacles), GPS, the status hub radio,
`parallel`, events and timers, and power cuts before or after any turtle
command or disk change (the disk comes from `updater/tests/sim/ccsim.lua`). Its
header lists what was checked against the CC:Tweaked source. Every run also
asserts that nothing but the farm's own species' logs and leaves is broken or replaced and that the
turtle never leaves the legal positions (one block outside only while getting
its heading or getting back in). Not simulated: tree growth, item entities,
real trilateration. Check new behaviour on a real turtle too.

## 7. The spruce farm (second farm, own turtle)

Same program, its own turtle, its own farm. Only what differs from the oak farm
is listed; everything else is as above.

**Layout.** Same 4 x 14 build (13 wide x 16 deep), but the right-hand square of
every second row of each strip is never planted (u % 3 = 2, v even): a 2x2 of
spruce saplings never grows as small trees. 84 trees instead of 112.

```
 x x x x x x x      x = path
 x s . x s . x      s = spruce sapling
 x s s x s s x      . = never planted
 x s . x s . x
 x s s x s s x      (the row next to home is planted in full)
 H x x x x x x      H = home
```

Do not plant the `.` squares by hand. A sapling found there is left alone and
shown as `Skipped (u,v): minecraft:spruce_sapling`: remove it. A tree there is
felled as usual.

**Build.**

1. **Spacing:** at least 5 empty blocks between the nearest path blocks of the
   two farms (more if the oak ceiling is much higher than 10). Each farm's
   chests sit just outside its own edge, never touching the other farm.
2. Build like the oak farm: dirt in all strip squares, lights as path floor
   blocks, hopper below, chunk loaded.
3. **Ceiling and clearance:** at least 10 empty blocks above the dirt, then
   cobblestone, over the strips only. **From 2 blocks above turtle height up to
   the ceiling, put nothing solid over the paths or within 1 block outside
   them** (walls, pipes above the chests, hanging lamps). A spruce next to such
   a block never grows, and nothing reports it.
4. Chests at turtle height: its own log chest behind home, its own left chest
   on the left. The left chest offers **spruce saplings only**; your sorting
   system removes sticks and surplus items and leaves free slots. Oak saplings
   it offers are put back (`Left chest gave minecraft:oak_sapling`).
5. GPS: the same four hosts.

**Turtle.**

1. Pickaxe and ender modem as in section 3, `label set sprucefarm`, place it on
   home facing into the farm.
2. Saplings: start with **16 or more** spruce saplings in the turtle (slot 2)
   or the left chest (84 fill the farm); with fewer, carry extra fuel. A spruce
   sapling in the turtle makes spruce the default farm type in setup.
3. Fuel: it burns and delivers **spruce logs only**; oak logs in it go to the
   left chest. With spruce logs, leave 64 in slot 1. With **only oak logs**: put
   64 oak logs in slot 1 and run `refuel 64` (960 fuel, about 7 runs without
   trees). The number must not exceed the logs in slot 1, or it goes on into
   later slots (saplings included). For more, put another 64 in slot 1 and run
   it again. **Never `refuel all`**: it burns all 16 slots.
4. Install from the branch that holds this feature: with `<branch>` replaced
   in both places, run
   `wget https://raw.githubusercontent.com/Cosmo517/computer-craft/<branch>/updater/startup.lua startup.lua`
   then `startup <branch>` (do not reboot in between), choose `tree_farm`, and
   set up alerts with the base's channel and key.
5. Setup: farm type **2** (or Enter when it shows `[2]`), strips, length.
   **Before `y`, check it says `Spruce farm.`**; if not, answer `n` and type 2.
   **A spruce farm set up as oak by mistake** says `Put oak saplings in the
   left chest.` or `Left chest gave minecraft:spruce_sapling first: remove it.`
   Do not remove the spruce saplings or supply oak ones. Press Q, put your
   spruce logs back in slot 1 (an oak turtle moves them to the left chest) and
   a spruce sapling in slot 2, check the tank has fuel (`refuel 64` with logs in
   slot 1 if low, then add logs again), run `tree_farm setup` and choose 2.
   Then forget its leftover `tree_farm` source on the hub.

**Low fuel before the first spruce logs:** Ctrl+T, put 64 oak logs in slot 1,
run `refuel 64`, run `tree_farm`.

The screen title is `Spruce farm v1`; messages say "spruce" (`Put spruce
saplings in the left chest.`, `put spruce logs in slot 1`). It never digs oak
logs or leaves: on a path they block it (it waits, naming the block), in a
square they are skipped, above a trunk they end the climb.

**Rollback:** code from before this feature ignores the setup's
`species = "spruce"` and runs the turtle as oak. Stop the spruce turtle
(Ctrl+T) before rolling back, and never point it at a branch without this
feature.
