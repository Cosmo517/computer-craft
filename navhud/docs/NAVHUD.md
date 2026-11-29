# NavHUD

NavHUD shows a route through your base in AR goggles. You build a graph of waypoints by walking around and typing chat commands. Then `!nav storage` draws a green line on the floor to "storage".

## Setup
1. Put an **AR Controller** and an **Advanced Peripherals Chat Box** next to the computer (or connect them with modems).
2. Link your goggles (right-click the controller while holding them) and wear them.
3. Optional, for the radar: attach an **Advanced Peripherals Player Detector** to the computer. NavHUD also picks it up if you attach it later.
4. On the computer, from its root folder, `navhud` starts the program. It prints the graph size and whether it found the chat box. Press Ctrl+T to stop.
5. Optional, for base alerts: an **ender modem** on a side, and an advanced monitor (4x3 or larger). See "Base alerts" below.

**Auto-start:** `startup.lua` (the base updater, which also keeps NavHUD up to date) starts NavHUD whenever the computer boots or its chunk reloads. If NavHUD crashes, it prints the error and restarts after 5 s. Ctrl+T stops it for good (also during the 5 s wait) until the next boot. To turn auto-start off, rename or delete `startup.lua`.

Files: `navhud.lua` (the program), `navlib.lua`, `radarlib.lua`, `sitelib.lua`, `hudcfg.lua` and `visitlib.lua` (logic), `navstore.lua` (file handling), `hubapp.lua`, `hubui.lua`, `hublib.lua`, `notify.lua` and `ButtonManager.lua` (base alerts), `startup.lua` (the updater: updates and auto-start), `nav.db` (the saved graph, rewritten after every change), `radar.db` (base zones and the trusted list), `hud.cfg` (HUD settings), `visits.db` (the visit log), `basehub.cfg` (alert channel and key) and `hub_state` (the alerts).

**Backups:** each time NavHUD starts with a good `nav.db`, it copies it to `nav.db.bak1`. The older copies move to `nav.db.bak2` and `nav.db.bak3`. If `nav.db` is ever unreadable, it is moved to `nav.db.bad`, and NavHUD loads the newest readable backup (or starts empty if there is none). If a save fails (for example a full disk), the old `nav.db` stays as it was and NavHUD tries again every 30 s. To go back to a backup by hand: stop NavHUD, then `delete nav.db` and `copy nav.db.bak1 nav.db`.

## Commands (type them in chat)
| Command | What it does |
|---|---|
| `!nav <place>` (or `!navigate <place>`) | Navigate there. Names are case-insensitive, and an unambiguous start works (`!nav stor`). With several bases, `!nav <site>:<place>` picks the base (see "Sites"); `!nav #12` goes to node 12. |
| `!nav player <name>` | Navigate to a player (trusted only; needs the player detector, or `!radar demo` for its fake players). Case-insensitive, an unambiguous start works. See "Navigating to a player" below. |
| `!nav off` | Stop navigating. |
| `!nav list` | List destinations (grouped by site once there are base zones). |
| `!nav status` | Graph size, who is navigating or recording, and your last node. |
| `!nav help` | Sends the commands to your chat, one message per command. Only you get them. |
| `!nav record` / `!nav stop` | Start/stop recording a trail. While recording, a node is dropped every 4 blocks you walk, linked to the previous one. |
| `!wp` | Drop a node where you stand, linked to your last node. |
| `!wp remove` | Remove the nearest node within 4 blocks. If it was in the middle of a corridor (exactly 2 links), its neighbours are joined. |
| `!dest <name>` | Name the node you are standing at (a node is created if there is none within 2.5 blocks). Names must be unique within a site. |
| `!dest remove <name>` | Remove a name (same rules as `!nav <place>` for which one; `!dest remove south:storage` is explicit). |
| `!link` | Link your last node to the nearest other node within 4 blocks. Use it for junctions and loops. |
| `!link #4 #9` | Link two nodes by id, from anywhere (ids are shown in edit view and by `!nav check`). |
| `!unlink` / `!unlink #4 #9` | Remove the link between your last node and the nearest of its neighbours within 4 blocks, or between two nodes by id. |
| `!nav check` | Graph health check. The screen shows a 3-line summary and chat gets one line; the full report is on the computer. It reports how many separate pieces the graph has, their sizes, the sites they touch and their destinations (labelled `site:name` once there are zones), destinations you can't reach from where you stand, nodes with no links, and up to 5 `!link` suggestions (closest pairs of nodes in different pieces, within 6 blocks). |
| `!undo` (or `!wp undo`) | Undo the last change to the graph (anyone's). |
| `!redo` | Redo what `!undo` just undid. A new change clears the redo list. |
| `!nav edit` (or `!nav edit on` / `!nav edit off`) | Toggle edit view: node boxes (yellow, or cyan for destinations), node ids, and all links within 40 blocks. Each time the view is built, the computer prints a line like `edit: 15 nodes in range, 209 elements drawn, viewer at x,y,z`. |

**Who can do what:** anyone can use `!nav <place>`, `!nav off`, `!nav list`, `!nav status`, `!nav help` and `!nav check`. Everything that changes the graph (`!nav record` / `!nav stop`, `!wp`, `!wp remove`, `!dest`, `!dest remove`, `!link`, `!unlink`, `!undo`, `!redo`) and the edit view are for **trusted players** only (the radar's trusted list, see `!trust` below). While nobody is trusted, the first player wearing linked goggles who uses one of these commands becomes trusted. Anyone else gets "Only trusted players can ...". If a player is untrusted while recording, their recording stops (the trail so far is kept).

Reserved words that can't be destination names: record, stop, off, list, help, status, edit, remove, check, player. New names can't contain `:` or start with `#`.

**About undo:**
- The last 20 changes can be undone. They are shared by everyone, so `!undo` undoes the most recent change, whoever made it, and the reply says whose change it was.
- A whole recording, from `!nav record` to `!nav stop`, is one step.
- `!undo` while you are recording ends the recording and removes the trail so far.
- The undo history is kept only while NavHUD runs; restarting clears it. For older states, use the backups.
- After an undo, any "last node" that no longer exists is forgotten. If you were navigating to a destination the undo removed, navigation stops with a message.

"Your last node" is the node you most recently placed, recorded, named or linked to. Each player has their own.

## Recording a graph
1. Stand at a starting point, such as your base entrance, and type `!nav record`.
2. Walk the corridors at a normal pace. Walking near an existing node (within 2.5 blocks) reuses it, so crossings and revisits become junctions automatically.
3. Type `!nav stop` at the end.
4. Stand at each place you want to find again and type `!dest <name>`, for example `!dest storage`.
5. Use `!nav edit` to check the result. Fix gaps with `!wp` and `!link`, and remove wrong links with `!unlink` or `!wp remove`.

Tips:
- To connect a new trail to the graph, start or end it close to an existing node. If your last node is within 8 blocks, `!nav record` links the new trail to it.
- Each node stores the height you were standing at (to 1/8 block), so slabs, stairs, carpets and snow layers work. Record while walking on the ground: jumping or flying still puts nodes in the air.
- Lines float about 0.2 blocks above where you stood while recording, which keeps them visible above snow and carpets.
- A graph recorded before this version keeps whole-number heights. It still works, but on slabs or snow its lines can be hidden. Re-record those spots, or remove the nodes with `!wp remove` and drop new ones with `!wp`.
- Nodes in two parallel corridors less than 2.5 blocks apart can merge through the wall. Check with `!nav edit` and `!unlink` where needed.

## While navigating
- The green line starts at your feet and shows the next 30 blocks of the route, fading out with distance. It reroutes from your current nearest node all the time.
- The top-right card shows the destination, the distance along the route, and a direction cue: `^` ahead, `<` / `>` left/right, `<<` / `>>` hard left/right, `v` behind. If you are more than 15 blocks from the graph, it says "Far from the graph".
- When the destination is within 100 blocks, a green pole and a label ("Storage - 34m") mark it.
- Within 3 blocks of the destination you get "Arrived" in chat, and the route disappears.
- If the graph has no path from where you are (the destination is at another base, in a piece that isn't linked, or in another dimension), no lines are drawn. The card shows the destination, its site, the straight-line distance and a direction arrow, plus "No graph route" (or "Different dimension: nether"). As soon as there is a path from where you stand, the normal route comes back by itself ("Route to X found" on screen). You still get "Arrived" within 3 blocks.

## Sites (several bases)
A **site** is a radar base zone (`!base set <radius> <name>`, see Radar below): set each base up once. A node belongs to the zone it is in (by horizontal distance; if zones overlap, the one with the nearest centre). Nodes outside every zone have no site. Nothing about sites is saved in `nav.db`: it is worked out from the zones, so adding, moving or removing a zone never changes or loses a name.
- Destination names only have to be unique within a site: each base can have its own `storage`.
- `!nav storage` picks the `storage` in your current site: the zone you stand in, otherwise the site of your nearest node. If there is none there but exactly one elsewhere, it uses that. Otherwise it lists the choices, for example `north:storage, south:storage`.
- `!nav south:storage` (or `!nav sou:stor`) names the site explicitly. Choices that are still ambiguous (two `storage` without a site, after a zone was removed) are shown as `#12:storage`, which also works as a command. NavHUD mentions such shared names when you change zones.
- `!dest remove`, `!nav list` (grouped by site) and `!nav check` (labelled by site) follow the same rules.
- Between bases that aren't linked by the graph you get the direction card (see "While navigating").

## Navigating to a player
`!nav player Alex` follows Alex using the player detector (updated about once a second).
- The green route goes over the graph to the node nearest Alex that you can reach, then a straight **aqua** line goes from that node to Alex. A name tag "Alex - 23m" floats above them (within 100 blocks). It updates as they move.
- If Alex is closer to you than the graph is, the line goes straight at them.
- If no node you can reach is within 15 blocks of Alex (they are off the graph, or in a part of it you can't get to from where you are), there are no lines: the card shows the straight-line distance, a direction arrow and "No graph route". The route comes back by itself when there is one.
- Within 3 blocks: "Arrived at Alex", and navigation stops.
- If Alex goes offline or into another dimension, NavHUD says so and waits 30 s. If they come back it carries on ("Alex is back"); otherwise it stops.
- Without a player detector it replies "No player detector found." (`!radar demo` players work without one, for testing alone.)

## HUD settings (`!hud`, trusted only)
| Command | What it does |
|---|---|
| `!hud` | Show the settings. |
| `!hud <element> on` / `off` | Show or hide an element: `status` (the "NavHUD REC EDIT" line), `card` (navigation card), `alerts` (the base alerts panel, alias `alert`), `radar` (radar panel), `messages` (the reply lines). Hiding the card keeps the route lines; hiding the radar panel keeps ESP; hiding the alerts panel keeps `!alerts`. |
| `!hud move <element> <corner>` | `topleft`, `topright`, `bottomleft`, `bottomright`, or `bottom` (bottom centre, where the messages are by default). Elements in the same corner stack without overlapping (in the order status, card, alerts, radar, messages). The bottom positions stay above the hotbar, hearts and food bar. |
| `!hud color <route\|trusted\|stranger> <colour>` | A colour name (`red`, `dark_red`, `gold`, `aqua`, `light_purple`, ... the Minecraft chat colours, plus `orange`, `pink`, `cyan`, `lime`) or `RRGGBB` hex, or `default`. `route` colours the route lines and the destination pole; `trusted` and `stranger` colour the radar panel names and ESP. |
| `!hud reset` | Back to the defaults. |

`!hud` shows the settings on screen in three short lines (corners shortened to `tl`, `tr`, `bl`, `br`, `bottom`) and in full in chat.

Settings are saved in `hud.cfg` (written safely like the other files). An older `hud.cfg` without `alerts` gets the default (on, top right). If it is missing or broken, NavHUD uses the defaults (it says so on the computer) and rewrites it at the next `!hud` change. The defaults look exactly like NavHUD before HUD settings existed.

## Base alerts
NavHUD is also the **base status hub**: the other base programs (smelter, wool farm, player info, tree farm) send alerts over an ender modem, and NavHUD shows them. Details, the monitor screen and moving from an old hub computer: `status_hub/README.md` in the repo.

- **Goggles:** an `ALERTS (n)` panel (below the card, top right) lists the unacknowledged warnings (orange) and critical alerts (red), crit first, then newest, at most 3 lines and `+N more (!alerts)`. It is only there while something needs attention. Each line starts with the alert's number, e.g. `#42 smelter: Out of fuel`.
- **Chat** (trusted players only; lists go only to you):

| Command | What it does |
|---|---|
| `!alerts` | The active alerts: `5 active, 3 unacked`, then up to 6 lines like `#42 CRIT smelter: Out of fuel (5m)`. |
| `!alerts <n>` | Everything about alert #n. |
| `!ack <n>` | Acknowledge it: it leaves the panel. A condition (e.g. "Out of fuel") stays listed until fixed. |
| `!ack all` | Acknowledge every active alert, except ones less than 5 s old (so you never dismiss one you haven't seen). |
| `!alerts sources` | Every computer that sends alerts, with online / offline and when it was last heard. |
| `!alerts forget <source>` | Remove a retired computer (`tree_farm#5` if two share a name). |
| `!alerts help` | These commands. |

- **Monitor** (optional): an advanced monitor, 4x3 or larger, shows Active / History / Sources with Ack buttons.
- **Setup:** an ender modem on a side of this computer and the same `basehub.cfg` (`{ channel = 4210, key = "..." }`) here and on every sender. The updater asks for it once; `startup basehub` changes it. The terminal shows `Alerts: channel 4210, key set; modem back (wireless); monitor ...` at start. Keep this computer chunk loaded, or no alerts arrive.
- **NavHUD's own alerts:** a failed save (`Save failed: nav.db`), an unreadable file at start (`Unreadable file: hub_state` means the old alerts were lost), `No modem for alerts` (10 s without a modem), `Wrong key: computer <id>` (a sender with another key), intruders (History only), and a crash. A computer that stops reporting shows as `<name>: offline`.
- Without the alert files NavHUD works as before and prints `Alerts off: <reason>`.

## Limits (v1)
- **Everyone sees the same picture.** All goggles linked to this controller show one route: the route of the player who last typed `!nav <place>`. Per-player views need a future mod feature.
- Lines and labels are hidden by walls and terrain, and the renderer shows nothing beyond about 100 blocks.
- One graph per computer. Nodes made while a player detector is attached remember their dimension, so a nether node is never merged with, routed from, or linked by walking to an overworld node at the same coordinates. Older nodes (and nodes made without a detector) match any dimension.
- **Replies appear on screen first.** Every answer shows at once at the bottom centre of the goggles view for about 6 s, newest 3 lines. Everyone wearing goggles sees these lines, so each one starts with the player's name when more than one person wears goggles.
- **Chat replies are best effort.** The Chat Box only sends about one message every 2-3 s. NavHUD keeps only your newest reply and drops any reply it couldn't send within 4 s, so chat never shows stale answers but can skip some. The screen always has the latest reply.
- Sending chat and reading the player detector each make the computer wait for a server tick. They run separately from the display and command handling, so neither slows the HUD or loses commands. If the display ever stalled anyway, it recovers on its own and the computer prints `(no tick for X s, recovered)`.
- Intruder alerts stay in the chat queue even when a newer reply comes in, but they too are dropped if they can't be sent within 4 s. They always appear on screen.
- Where the route takes a straight shortcut between two nodes at different heights, the line can dip into a raised block or snow between them and be hidden there for a moment.

## Radar (player detector)
With an Advanced Peripherals Player Detector attached, NavHUD watches your base zones. On this server the detector has unlimited range across dimensions, so one detector is enough.

| Command | What it does | Who |
|---|---|---|
| `!base set <radius> [name]` | Make a zone (default name "base") centred on you, in your dimension. Radius 5-500 blocks, measured horizontally. Setting an existing name moves or resizes it. You can have several zones. | trusted |
| `!base remove [name]` | Remove a zone. | trusted |
| `!base list` | List zones. | anyone |
| `!trust <name>` / `!untrust <name>` | Add or remove a trusted player (case-insensitive). The last trusted player can't be removed. | trusted |
| `!trust list` | List trusted players. | anyone |
| `!radar on` / `!radar off` | Show or hide the radar panel (on by default once a zone exists; not saved). | anyone |
| `!radar` | Radar status. | anyone |
| `!radar debug` | Print the detector's raw data on the computer, to check what it returns. | anyone |
| `!radar help` | Sends the radar commands to your chat, one per message. | anyone |
| `!radar demo` / `!radar demo off` | Demo mode with fake players, for testing alone (see below). | trusted |
| `!log` / `!log strangers` / `!log clear` | Visit log (see below). | trusted |
| `!esp on` / `!esp off` / `!esp` | Player outlines near your base. Off at every start; plain `!esp` toggles. | trusted |

**First trusted player:** while nobody is trusted, the first player who wears linked goggles and uses a trusted-only command becomes trusted automatically, and NavHUD says so. Zones and the trusted list are saved in `radar.db`.

**Panel** (top left, under the status line): `Base: 3 players, 1 stranger`, then one line per player inside any zone. You are never listed. Strangers (not trusted) are red and listed first, trusted players are white, nearest first, with distance and a direction arrow relative to where you look. Players in another dimension show `@zone` instead. It shows at most 6 players, then `+N more`.

**Intruder alerts:** when a stranger enters a zone, a message appears on screen and goes to chat (best effort). It doesn't repeat while they stay inside or walk along the edge: they must go more than 3 blocks outside before they count as having left. The same player alerts again at most once a minute. When NavHUD starts, or a zone is created, players already inside get one summary line instead ("Already inside: ...").

**ESP** (`!esp on`): only near a base, meaning you are inside a zone or within 20 blocks of its edge. It draws up to 8 of the nearest players inside that zone, within 100 blocks and in your dimension, never you. Each gets a line from about 1.5 blocks in front of you to their body, and a name tag with the distance. Strangers are red and trusted players green. Walls hide the lines. Away from a base, the panel says "ESP: not near a base".

**Visit log** (`!log`, trusted only): NavHUD records when players enter and leave base zones, with the real date and time, the name, trusted or stranger, and the zone. It uses the same edge rule as the alerts (more than 3 blocks outside counts as leaving), so walking along the edge doesn't fill the log. Logging off inside a zone counts as leaving. The radar viewer (see "Whose view") is never logged. Players already inside when NavHUD starts (or when a zone is made or moved) aren't logged as entering.
- `!log` shows the newest 3 entries on screen (and in one chat line) and prints the newest 20 on the computer, for example `11-25 18:03 Bob (stranger) entered base`.
- `!log strangers`: the same, strangers only.
- `!log clear`: empty the log.
- The log is saved in `visits.db` (the newest 200 entries). Demo players show up in the log marked `demo` but are never saved.

**Whose view:** the frame is shared, so the radar panel, distances and ESP are drawn for one "viewer": the player who last used a `!radar` or `!esp` command, if they are wearing goggles, otherwise the first wearer.

**Without a detector:** navigation works as before; `!radar` and `!esp` reply "No player detector found." Zones and the trusted list can still be managed, but a zone made without the detector has no dimension and matches every dimension.

**Demo mode** (`!radar demo`, trusted players only): to try the radar alone, stand inside a base zone while wearing goggles and type `!radar demo`. Three fake players join whatever the detector sees (the demo also works without a detector):
- **DemoStranger** (a stranger, shown red) walks at about 2 blocks/s along the zone edge nearest you. It starts 11 blocks outside, walks to 12 blocks inside, waits there for 20 s, walks back out and stays out. It repeats every 75 s, so the intruder alert comes about 6 s after you start and again every 75 s.
- **DemoFriend** (shown as trusted) stands about 10 blocks from you. It is only treated as trusted for display: it is never added to the trusted list and can't run commands.
- **DemoHidden** stands outside every zone and should never appear. If it does, something is wrong.

The panel header starts with `[DEMO]`. `!esp on` shows lines and name tags for DemoStranger (red) and DemoFriend (green). `!radar demo off` removes all three at once, with their panel lines, ESP elements and alert history. The demo is never saved and is off after a restart. A real player with one of these names always takes precedence over the fake one.

**Unverified:** the exact data the detector returns (field names, whole-number or fractional coordinates, dimension names). NavHUD accepts several forms. If the radar looks wrong, run `!radar debug` and check the computer's screen.
