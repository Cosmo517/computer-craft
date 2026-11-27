-- Scenario 1: fresh graph, record, navigate, edit, editing commands, errors.
function SCENARIO()
  wear("Steve", 0.3, 64, 0.3, 270)
  tick()
  check("label set", MOCK.label == "NavHUD")
  check("status line drawn", el("hud.status") and el("hud.status").text == "NavHUD")
  local upd = MOCK.updates
  tick(3)
  check("idle: no updates", MOCK.updates == upd, MOCK.updates - upd)

  say("Bob", "hello there") -- not a command
  say("Steve", "!nav help")
  tick(60)
  check("help: first command is its own message", chatHas("Steve", "^!nav <place> %- go to a place"))
  check("help: last line arrives too", chatHas("Steve", "^!hud help %- "))
  check("help never names a README", not chatHas("Steve", "NAVHUD%.md") and not chatHas("Steve", "README"))

  -- record an L-shaped corridor
  say("Steve", "!nav record")
  tick()
  check("record reply", chatHas("Steve", "Recording from node 1"))
  check("REC shown", el("hud.rec") and el("hud.rec").text == "REC")
  for x = 1, 20 do wear("Steve", x + 0.3, 64, 0.3, 270); tick() end
  for z = 1, 12 do wear("Steve", 20.3, 64, z + 0.3, 0); tick() end
  say("Steve", "!nav stop")
  tick(2)
  check("stop reply", chatHas("Steve", "Recording stopped. Graph has 9 nodes"), lastChat("Steve"))
  check("REC gone", el("hud.rec") == nil)
  check("nav.db written", fs.exists("nav.db"))

  say("Steve", "!dest Storage")
  tick(2)
  check("dest on existing node 9", chatHas("Steve", "'Storage' set at node 9%."), lastChat("Steve"))
  say("Steve", "!dest record")
  tick(2)
  check("reserved name refused", chatHas("Steve", "reserved"), lastChat("Steve"))
  say("Steve", "!dest storage")
  tick(2)
  check("duplicate name refused", chatHas("Steve", "already used"), lastChat("Steve"))

  -- navigate from the start, facing east (+x, yaw 270): route goes +x first
  wear("Steve", 0.3, 64, 0.3, 270)
  local mark = #MOCK.chat
  say("Steve", "!nav storage")
  tick(2)
  check("nav reply", chatHas("Steve", "Navigating to Storage %(32 m%)", mark), lastChat("Steve"))
  check("route drawn", count("nav.seg.") >= 15, count("nav.seg."))
  local s1 = el("nav.seg.1")
  check("first seg alpha FF, green", s1 and s1.color == 0xFF00FF00, s1 and string.format("%X", s1.color))
  check("route lifted 0.2 above floor", s1 and math.abs(s1.a[2] - 64.2) < 1e-9, s1 and s1.a[2])
  local lastSeg = el("nav.seg." .. count("nav.seg."))
  check("last seg faded", lastSeg and lastSeg.color < 0x60000000, lastSeg and string.format("%X", lastSeg.color))
  check("card title", el("hud.card.l1") and el("hud.card.l1").text == "-> Storage")
  check("card distance", el("hud.card.l2") and el("hud.card.l2").text == "32 m", el("hud.card.l2") and el("hud.card.l2").text)
  check("cue ahead when facing east", el("hud.card.l3") and el("hud.card.l3").text:sub(1, 1) == "^", el("hud.card.l3") and el("hud.card.l3").text)
  check("card anchored top-right", el("hud.card.bg").anchor[1] == 1 and el("hud.card.bg").anchor[2] == 0)
  check("card text on top of panel", el("hud.card.l1").layer == 1 and el("hud.card.bg").layer == 0)
  check("no far warning", el("hud.card.l4") == nil)
  local lab = el("nav.dest.label")
  check("dest label billboard", lab and lab.billboard == true and lab.text == "Storage - 32m", lab and lab.text)
  check("dest label 2.2 up", lab and math.abs(lab.pos[2] - 66.2) < 1e-9)
  local pole = el("nav.dest.pole")
  check("dest pole 4 tall", pole and math.abs(pole.b[2] - 68) < 1e-9)

  wear("Steve", 0.3, 64, 0.3, 0) -- facing south: route east is hard left
  tick()
  check("cue hard left facing south", el("hud.card.l3").text:sub(1, 2) == "<<", el("hud.card.l3").text)
  wear("Steve", 0.3, 64, 0.3, 90) -- facing west: behind
  tick()
  check("cue behind facing west", el("hud.card.l3").text:sub(1, 1) == "v", el("hud.card.l3").text)

  -- walk along: segment count shrinks near the end, no stale ids
  wear("Steve", 20.3, 64, 4.3, 0)
  tick()
  local n = count("nav.seg.")
  local maxIdx = 0
  for id in pairs(MOCK.elements) do
    local k = tonumber(id:match("^nav%.seg%.(%d+)$")); if k and k > maxIdx then maxIdx = k end
  end
  check("stale segs deleted", maxIdx == n, maxIdx .. " vs " .. n)
  check("cue ahead facing south on 2nd leg", el("hud.card.l3").text:sub(1, 1) == "^", el("hud.card.l3").text)

  -- navigator offline: keep state, draw nothing
  unwear("Steve")
  tick()
  check("offline: route hidden", count("nav.") == 0 and count("hud.card") == 0)
  wear("Steve", 20.3, 64, 4.3, 0)
  tick()
  check("back online: route resumes", count("nav.seg.") > 0)

  -- arrive
  mark = #MOCK.chat
  wear("Steve", 20.3, 64, 10.3, 0)
  tick(2)
  check("arrived message", chatHas("Steve", "Arrived at Storage", mark), lastChat("Steve"))
  check("route cleared on arrival", count("nav.") == 0 and count("hud.card") == 0)

  -- edit view
  say("Steve", "!nav edit")
  tick(2)
  check("edit boxes drawn", count("nav.edit.box.") == 9 * 12, count("nav.edit.box."))
  check("edit edges drawn", count("nav.edit.edge.") == 8, count("nav.edit.edge."))
  check("edit labels billboard", el("nav.edit.txt.9") and el("nav.edit.txt.9").billboard and el("nav.edit.txt.9").text == "#9 Storage")
  check("dest node cyan", el("nav.edit.box.9.1").color == 0xFF00FFFF)
  check("EDIT shown", el("hud.edit") ~= nil)
  say("Steve", "!nav edit")
  tick(2)
  check("edit cleared", count("nav.edit") == 0 and el("hud.edit") == nil)

  -- untrusted (Steve became the first trusted player); then trusted but not wearing goggles
  say("Alex", "!wp")
  tick(2)
  check("untrusted !wp refused", chatHas("Alex", "Only trusted players can edit the graph"), lastChat("Alex"))
  say("Steve", "!trust Alex")
  tick(2)
  say("Alex", "!wp")
  tick(2)
  check("no goggles reply", chatHas("Alex", "Wear linked goggles first."))

  -- remove a corridor node: neighbours joined
  wear("Steve", 12.3, 64, 0.3, 0)
  say("Steve", "!wp remove")
  tick(2)
  check("wp remove joins", chatHas("Steve", "Removed node 4, joined 3%-5"), lastChat("Steve"))
  -- link last (9) to nearest other node (3 at 8.5)
  say("Steve", "!link")
  tick(2)
  check("link", chatHas("Steve", "Linked 9%-3"), lastChat("Steve"))
  wear("Steve", 16.3, 64, 0.3, 0)
  say("Steve", "!unlink")
  tick(2)
  check("unlink", chatHas("Steve", "Unlinked 3%-5"), lastChat("Steve"))
  say("Steve", "!wp")
  tick(2)
  check("wp merges into node 5 and links to 3", chatHas("Steve", "Using node 5, linked to 3"), lastChat("Steve"))

  -- disconnected island
  wear("Alex", 500.3, 64, 500.3, 0)
  say("Alex", "!dest Island")
  tick(2)
  check("island dest created", chatHas("Alex", "'Island' set at node 10 %(new, not linked%)"), lastChat("Alex"))
  wear("Steve", 0.3, 64, 0.3, 270)
  say("Steve", "!nav island")
  tick(2)
  -- Part 4: no route -> compass (was: "No route ..." and stop)
  check("no route: compass reply", chatHas("Steve", "Navigating to Island: no graph route from here"), lastChat("Steve"))
  check("no route: no route lines", count("nav.seg.") == 0)
  check("no route: compass card", el("hud.card.l2") and el("hud.card.l2").text == "707 m straight" and
    el("hud.card.l4") and el("hud.card.l4").text == "No graph route", el("hud.card.l2") and el("hud.card.l2").text)

  -- far from graph
  wear("Steve", 0.3, 64, 40.3, 180)
  say("Steve", "!navigate stor")
  tick(2)
  check("prefix + !navigate works", chatHas("Steve", "Navigating to Storage"), lastChat("Steve"))
  check("far warning", el("hud.card.l4") and el("hud.card.l4").text:find("Far from the graph %(%d+ blocks%)"),
    el("hud.card.l4") and el("hud.card.l4").text)

  -- destination farther than 100: no marker
  wear("Steve", 0.3, 64, 150.3, 180)
  tick()
  check("no marker beyond 100", el("nav.dest.label") == nil and el("nav.dest.pole") == nil)
  check("route still drawn when far", count("nav.seg.") > 0)

  -- render error: reported, loop keeps going
  MOCK.failDraw = true
  mark = #MOCK.chat
  tick(2)
  MOCK.failDraw = false
  tick(2)
  check("render error reported", chatHas("Steve", "NavHUD error: boom", mark))
  check("loop survives render error", count("nav.seg.") > 0)

  say("Steve", "!nav off")
  tick(2)
  check("nav off clears", count("nav.") == 0 and count("hud.card") == 0)
  local upd2 = MOCK.updates
  tick(3)
  check("idle again: no updates", MOCK.updates == upd2)

  say("Steve", "!nav list")
  tick(2)
  check("list", chatHas("Steve", "Destinations: Island, Storage"), lastChat("Steve"))
  say("Steve", "!dest remove ISLAND")
  tick(2)
  check("dest remove", chatHas("Steve", "Removed destination 'ISLAND' from node 10"), lastChat("Steve"))
  say("Steve", "!nav status")
  tick(2)
  check("status", chatHas("Steve", "9 nodes, 8 links, 1 dests"), lastChat("Steve"))
  say("Steve", "!nav stop")
  tick(2)
  check("stop when not recording", chatHas("Steve", "Not recording"), lastChat("Steve"))
  say("Steve", "!nav narnia")
  tick(2)
  check("unknown dest", chatHas("Steve", "Unknown destination 'narnia'"), lastChat("Steve"))
  print("chat calls " .. MOCK.chatCalls .. ", delivered " .. #MOCK.chat)
end

function POST()
  check("terminate clears AR buffer", next(MOCK.elements) == nil)
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
