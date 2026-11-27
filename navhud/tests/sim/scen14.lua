-- Scenario 14: !nav player <name> (Part 3). Fresh corridor graph; demo players
-- first (no detector), then real detector players.
local S, A = "Steve", "Alex"
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end
local function card()
  local t = {}
  for i = 1, 8 do local e = el("hud.card.l" .. i); if e then t[#t + 1] = e.text end end
  return table.concat(t, " | ")
end
local function legSegs()
  local n = 0
  for id, e in pairs(MOCK.elements) do
    if id:find("^nav%.seg%.") and e.color % 0x1000000 == 0x55FFFF then n = n + 1 end
  end
  return n
end

function SCENARIO()
  -- corridor x = 0..40 at z = 0.5 (a node every 4 blocks)
  wear(S, 0.5, 64, 0.5, 270)
  tick()
  say(S, "!nav record"); tick()
  for x = 1, 40 do wear(S, x + 0.5, 64, 0.5, 270); tick() end
  say(S, "!nav stop"); tick(2)
  check("corridor recorded", toastHas("Recording stopped"), newestToast())
  say(S, "!dest player"); tick(2)
  check("'player' is reserved", toastHas("reserved"), newestToast())

  -- no detector, no demo
  say(S, "!nav player Bob"); tick(2)
  check("no detector: says so", toastHas("No player detector found"), newestToast())

  -- demo players work without a detector (solo testing)
  wear(S, 20.5, 64, 0.5, 270)
  say(S, "!base set 60"); tick(2)
  say(S, "!radar demo"); tick(2)
  say(S, "!nav player demof"); tick(2)
  check("follow a demo player by prefix", toastHas("Navigating to DemoFriend"), newestToast())
  check("card title", el("hud.card.l1") and el("hud.card.l1").text == "-> DemoFriend", card())
  check("name tag with distance", el("nav.dest.label") and el("nav.dest.label").text:find("^DemoFriend %- %d+m$"),
    el("nav.dest.label") and el("nav.dest.label").text)
  say(S, "!nav off"); tick(2)
  say(S, "!radar demo off"); tick(2)

  -- real players through the detector
  place("Bob", 45.5, 64, 0.5)
  MOCK.attachDetector()
  wait(3)
  wear(S, 0.5, 64, 0.5, 270)
  say(S, "!nav player zed"); tick(2)
  check("unknown player", toastHas("No online player called 'zed'"), newestToast())
  say(S, "!nav player steve"); tick(2)
  check("can't follow yourself", toastHas("That's you"), newestToast())
  say(S, "!nav player BO"); tick(2)
  check("case-insensitive prefix", toastHas("Navigating to Bob %(45 m away%)"), newestToast())
  check("route drawn", count("nav.seg.") >= 15, count("nav.seg."))
  check("first piece in route colour", el("nav.seg.1") and el("nav.seg.1").color % 0x1000000 == 0x00FF00)
  check("final leg in its own colour", legSegs() == 0) -- leg starts 40 m out: beyond the 30 m drawn
  check("tag 'Bob - 45m'", el("nav.dest.label") and el("nav.dest.label").text == "Bob - 45m",
    el("nav.dest.label") and el("nav.dest.label").text)
  check("card shows distance", card():find("^%-> Bob | 45 m | ^"), card())

  -- walk up the corridor: the final leg comes into view
  wear(S, 30.5, 64, 0.5, 270); tick(2)
  check("final leg drawn in leg colour", legSegs() >= 2, legSegs())
  -- Bob moves sideways: route updates
  place("Bob", 40.5, 64, 10.5); wait(2.5)
  check("tag follows Bob", el("nav.dest.label") and math.abs(el("nav.dest.label").pos[3] - 10.5) < 1e-6)
  check("distance updated", el("nav.dest.label").text == "Bob - 20m", el("nav.dest.label").text)

  -- Bob far from every reachable node: compass, no route lines
  place("Bob", 40.5, 64, 70.5); wait(2.5)
  check("compass: no route lines", count("nav.seg.") == 0, count("nav.seg."))
  check("compass card", card():find("m straight") and card():find("No graph route"), card())
  check("compass keeps the name tag", el("nav.dest.label") ~= nil)
  -- back near the graph: route again
  place("Bob", 38.5, 64, 4.5); wait(2.5)
  check("route back once near the graph", count("nav.seg.") > 0 and not card():find("No graph route"), card())

  -- goes offline, comes back
  unplace("Bob"); wait(2.5)
  check("offline: says so", toastHas("Bob went offline%. Waiting 30 s"), newestToast())
  check("offline: card", card():find("went offline") and card():find("waiting"), card())
  check("offline: no route lines", count("nav.seg.") == 0)
  place("Bob", 38.5, 64, 4.5); wait(2.5)
  check("back: says so", toastHas("Bob is back"), newestToast())
  -- changes dimension and stays away: stop after the wait
  place("Bob", 38.5, 64, 4.5, "minecraft:the_nether"); wait(2.5)
  check("other dimension: says so", toastHas("Bob is in nether"), newestToast())
  wait(31)
  check("stops after waiting", toastHas("Stopped navigating to Bob %(is in nether%)"), newestToast())
  check("card gone", el("hud.card.l1") == nil)

  -- ambiguity, then arrival
  place("Bob", 10.5, 64, 2.5); place("Bobby", 300, 64, 300); wait(2.5)
  say(S, "!nav player bo"); tick(2)
  check("ambiguous prefix lists players", toastHas("matches several players: Bob, Bobby"), newestToast())
  say(S, "!nav player bob"); tick(2)
  check("exact name wins", toastHas("Navigating to Bob"), newestToast())
  place("Bob", 31.5, 64, 1.5); wait(2.5) -- Steve stands at 30.5
  check("arrived within 3 blocks", toastHas("Arrived at Bob"), newestToast())
  check("navigation ended", el("hud.card.l1") == nil and el("nav.dest.label") == nil)

  -- untrusted players can't
  wear(A, 5.5, 64, 0.5, 0)
  say(A, "!nav player Steve"); tick(2)
  check("untrusted refused", toastHas("Only trusted players can navigate to players"), newestToast())
  -- detector gone and no demo: says so
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
