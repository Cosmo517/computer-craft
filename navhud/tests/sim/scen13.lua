-- Scenario 13: graph editing is for trusted players only (Part 2).
-- Copy of the real graph, no radar.db (nobody trusted yet).
local S, A = "Steve", "Alex"
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end

function SCENARIO()
  wear(A, 214.5, 63, -110.5, 0)
  tick(2)
  -- open commands work for anyone and don't make anyone trusted
  for _, c in ipairs({ "!nav list", "!nav status", "!nav help", "!nav check" }) do
    say(A, c); tick(2)
    check("open: " .. c, not toastHas("trusted"), newestToast())
  end
  check("nobody trusted after open commands", not (readFile("radar.db") or ""):lower():find("alex"))

  -- first wearer using a restricted command becomes trusted
  wear(S, 400.5, 63, 400.5, 0)
  say(S, "!wp"); tick(2)
  check("bootstrap on first restricted command", toastHas("first trusted player"), newestToast())
  check("and the command ran", toastHas("Node %d+ placed"), newestToast())
  tick(4)
  local db = readFile("nav.db")

  -- every graph-changing command is refused for Alex, graph unchanged
  local refused = { "!wp", "!wp remove", "!wp undo", "!dest Foo", "!dest remove storage", "!link", "!link #1 #2",
    "!unlink", "!unlink #1 #2", "!undo", "!redo", "!nav record", "!nav stop", "!nav edit", "!nav edit on" }
  for _, c in ipairs(refused) do
    say(A, c); tick(2)
    check("refused: " .. c, toastHas("Only trusted players can"), newestToast())
  end
  tick(4)
  check("graph unchanged by refused commands", readFile("nav.db") == db)
  check("edit view stayed off", el("hud.edit") == nil)
  check("refusal says what", toastHas("Only trusted players can edit the graph") or toastHas("Only trusted players can use the edit view"), newestToast())

  -- navigation stays open
  say(A, "!nav storage"); tick(2)
  check("untrusted can navigate", toastHas("Navigating to storage") or toastHas("already at"), newestToast())
  say(A, "!nav off"); tick(2)

  -- Alex trusted, records, then gets untrusted mid-recording: recording stops
  say(S, "!trust Alex"); tick(2)
  wear(A, 500.5, 63, 500.5, 270)
  say(A, "!nav record"); tick(2)
  check("trusted Alex records", toastHas("Recording from node"), newestToast())
  for x = 1, 8 do wear(A, 500.5 + x, 63, 500.5, 270); tick() end
  check("REC shown", el("hud.rec") ~= nil)
  say(S, "!untrust Alex"); tick(2)
  check("recording stopped on untrust", toastHas("Recording stopped: you are no longer trusted"), newestToast())
  check("REC gone", el("hud.rec") == nil)
  tick(4)
  local after = readFile("nav.db")
  for x = 9, 30 do wear(A, 500.5 + x, 63, 500.5, 270); tick() end
  tick(4)
  check("no more nodes after untrust", readFile("nav.db") == after)
  say(A, "!nav stop"); tick(2)
  check("stop refused too", toastHas("Only trusted players can record trails"), newestToast())
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
