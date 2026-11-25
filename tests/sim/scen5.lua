-- Scenario 5: the real 17-node nav.db (copied into sim/), edit view only (no navigation).
-- Strict delete (throws on missing ids) and a chat refusal without the word "cooldown".
MOCK.strictDelete = true
MOCK.refuseText = "Please wait before sending another message"
local P = "GammerPro2000"
function SCENARIO()
  wear(P, 207.4, 64.0, -78.4, 0)
  tick()
  -- one chat message delivered twice: must count once (edit stays ON)
  say(P, "!nav edit")
  say(P, "!nav edit")
  tick(2)
  print("  elements: boxes " .. count("nav.edit.box.") .. ", labels " .. count("nav.edit.txt.") ..
    ", edges " .. count("nav.edit.edge.") .. ", EDIT text " .. tostring(el("hud.edit") ~= nil) .. ", updates " .. MOCK.updates)
  check("duplicate event ignored: edit is on", el("hud.edit") ~= nil)
  check("edit: boxes near node 4", count("nav.edit.box.") > 0)
  check("edit: labels", count("nav.edit.txt.") > 0)
  check("edit: edges", count("nav.edit.edge.") > 0)
  local u = MOCK.updates
  tick(3)
  check("edit: elements persist on later ticks", count("nav.edit.box.") > 0 and MOCK.updates > u)

  -- the buffer is emptied behind our back: edit view must come back
  for k in pairs(MOCK.elements) do MOCK.elements[k] = nil end
  tick(2)
  check("edit: rebuilt after buffer loss", count("nav.edit.box.") > 0 and el("hud.edit") ~= nil)

  wear(P, 173.4, 63.0, -47.4, 0)
  tick(2)
  check("edit: rebuilt after moving to the other end", el("nav.edit.txt.17") ~= nil)

  -- render error with ONLY edit mode on: must reach the edit user
  local mark = #MOCK.chat
  MOCK.failDraw = true
  for k in pairs(MOCK.elements) do MOCK.elements[k] = nil end -- force a rebuild, which draws lines
  tick(2)
  MOCK.failDraw = false
  tick(3)
  check("edit-only render error reported to edit user", chatHas(P, "NavHUD error: boom", mark))
  check("edit recovers after error", count("nav.edit.box.") > 0)

  -- explicit on/off; and edit + navigation together
  say(P, "!nav edit on")
  tick(2)
  check("edit on keeps it on", el("hud.edit") ~= nil)
  say(P, "!nav test2")
  tick(3)
  check("edit+nav: route drawn", count("nav.seg.") > 0 or chatHas(P, "already at"), lastChat(P))
  check("edit+nav: edit still drawn", count("nav.edit.box.") > 0)
  say(P, "!nav edit off")
  tick(4)
  check("edit off: cleared", count("nav.edit.") == 0 and el("hud.edit") == nil)
  check("replies delivered despite refusal wording", chatHas(P, "Edit view off"))
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
