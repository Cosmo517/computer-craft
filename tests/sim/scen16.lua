-- Scenario 16: the user's current nav.db and radar.db (copies) load unchanged
-- with the new code, and using them read-only never rewrites them.
MOCK.detector = true
local G = "GammerPro2000"
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end
local navBefore, radarBefore

function SCENARIO()
  navBefore, radarBefore = readFile("nav.db"), readFile("radar.db")
  wear(G, 214.5, 63, -110.5, 0)
  wait(2)
  say(G, "!nav status"); tick(2)
  check("graph loaded: 35 nodes", toastHas("^35 nodes"), newestToast())
  say(G, "!nav list"); tick(2)
  check("dests listed by site", toastHas("Destinations: base: "), newestToast())
  say(G, "!base list"); tick(2)
  check("zone loaded", toastHas("Zones: base r50"), newestToast())
  say(G, "!trust list"); tick(2)
  check("trusted loaded", toastHas("Trusted: GammerPro2000"), newestToast())
  say(G, "!nav storage"); tick(4)
  check("navigation works", toastHas("Navigating to storage") or toastHas("already at storage"), newestToast())
  say(G, "!nav off"); tick(2)
  say(G, "!nav check"); tick(2)
  say(G, "!hud"); tick(2)
  say(G, "!log"); tick(2)
  wait(5)
  check("nav.db not rewritten", readFile("nav.db") == navBefore)
  check("radar.db not rewritten", readFile("radar.db") == radarBefore)
  check("bak1 = the loaded nav.db", readFile("nav.db.bak1") == navBefore)
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
