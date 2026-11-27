-- Scenario 10: !nav check, !undo/!redo (recording = one step), !link #a #b, backups, full disk.
-- Runs on a copy of the real graph (sim/nav.db), with an old bak1 present.
local P = "GammerPro2000"
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local function nodeCount(p)
  local s = readFile(p); if not s then return -1 end
  local n = 0
  for _ in s:gmatch("x = ") do n = n + 1 end
  return n
end
function SCENARIO()
  tick()
  -- backups: bak1 is now a copy of the loaded nav.db, the old bak1 moved to bak2
  check("backup bak1 = nav.db at start", readFile("nav.db.bak1") == readFile("nav.db"))
  check("backup rotated (old bak1 -> bak2)", readFile("nav.db.bak2") == "OLD BACKUP")
  local startNodes = nodeCount("nav.db")
  print("  real graph copy has " .. startNodes .. " nodes")

  -- !nav check from the chain end
  wear(P, 173.4, 63.0, -47.4, 0)
  say(P, "!nav check")
  tick(2)
  check("check: toast lines shown", newestToast() ~= nil and el("hud.msg.1") ~= nil, newestToast())
  check("check: one chat line", chatHas(P, "^Graph "), lastChat(P))
  check("check: unreachable from the chain (V is a separate site)", chatHas(P, "Unreachable: .*storage"), lastChat(P))

  -- undo a single !wp
  local mark = #MOCK.chat
  wear(P, 300.5, 63, 300.5, 0)
  say(P, "!wp"); tick(2)
  check("wp placed far node", chatHas(P, "placed", mark))
  check("nav.db saved with +1 node", nodeCount("nav.db") == startNodes + 1, nodeCount("nav.db"))
  say(P, "!undo"); tick(2)
  check("undo reply", chatHas(P, "Undid " .. P .. "'s !wp", mark), lastChat(P))
  check("undo restored nav.db", nodeCount("nav.db") == startNodes, nodeCount("nav.db"))
  say(P, "!nav status"); tick(2)
  check("last node cleared after undo", lastChat(P):find("nodes") and not lastChat(P):find("Your last node"), lastChat(P))
  say(P, "!redo"); tick(2)
  check("redo brings it back", nodeCount("nav.db") == startNodes + 1 and chatHas(P, "Redid"), lastChat(P))
  say(P, "!wp undo"); tick(2)
  check("!wp undo alias", nodeCount("nav.db") == startNodes, nodeCount("nav.db"))

  -- a whole recording is one undo step
  wear(P, 400.5, 63, 400.5, 0)
  say(P, "!nav record"); tick(2)
  for x = 1, 20 do wear(P, 400.5 + x, 63, 400.5, 270); tick() end
  say(P, "!nav stop"); tick(2)
  local recorded = nodeCount("nav.db") - startNodes
  check("recording added several nodes", recorded >= 5, recorded)
  say(P, "!undo"); tick(2)
  check("one undo removes the whole recording", nodeCount("nav.db") == startNodes, nodeCount("nav.db"))

  -- undo while recording: ends the recording and removes the trail so far
  say(P, "!nav record"); tick(2)
  for x = 1, 10 do wear(P, 400.5 + x, 63, 400.5, 270); tick() end
  say(P, "!undo"); tick(2)
  check("undo while recording ends it", chatHas(P, "Recording ended"), lastChat(P))
  check("undo while recording removes the trail", nodeCount("nav.db") == startNodes, nodeCount("nav.db"))
  for x = 11, 20 do wear(P, 400.5 + x, 63, 400.5, 270); tick() end
  check("no more nodes dropped after that undo", nodeCount("nav.db") == startNodes, nodeCount("nav.db"))
  check("REC gone", el("hud.rec") == nil)

  -- undo while navigating to a destination that the undo removes
  wear(P, 173.4, 63.0, -47.4, 0)
  say(P, "!dest temp"); tick(2)  -- merges into node 17 (test2 is there)
  wear(P, 207.4, 64.0, -78.4, 0)
  say(P, "!nav temp"); tick(2)
  check("navigating to temp", count("nav.seg.") > 0, lastChat(P))
  say(P, "!undo"); tick(3)
  check("undo removed the destination: nav stops cleanly", count("nav.seg.") == 0 and chatHas(P, "no longer exists"), lastChat(P))

  -- !link by ids, then check says one site fewer
  say(P, "!link #3 #4"); tick(2)
  check("link by ids", chatHas(P, "Linked 3%-4"), lastChat(P))
  say(P, "!nav check"); tick(2)
  check("after linking V to chain: storage reachable", not chatHas(P, "Unreachable: .*storage", #MOCK.chat - 1), lastChat(P))
  say(P, "!undo"); tick(2)
  check("undo the link", chatHas(P, "Undid .*!link #3 #4"), lastChat(P))
  say(P, "!undo"); tick(2) -- undo the !dest temp
  say(P, "!undo"); tick(2) -- nothing left? (the earlier steps were undone/redone)
  -- undo stack is bounded
  for i = 1, 25 do wear(P, 500.5 + i * 10, 63, 500.5, 0); say(P, "!wp"); tick(2) end
  local undone = 0
  for i = 1, 30 do
    local before = #MOCK.chat
    say(P, "!undo"); tick(2)
    if chatHas(P, "Undid", before) then undone = undone + 1 end
  end
  check("undo stack keeps 20 steps", undone == 20, undone)

  -- full disk: nav.db keeps its last good content
  local good = readFile("nav.db")
  MOCK.diskFull = true
  wear(P, 600.5, 63, 600.5, 0)
  say(P, "!wp"); tick(2)
  check("full disk: nav.db untouched", readFile("nav.db") == good)
  check("full disk: no temp file left", not fs.exists("nav.db.tmp"))
  MOCK.diskFull = false
  wait(31)
  check("save retried after the disk recovered", readFile("nav.db") ~= good)
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
