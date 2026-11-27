-- Scenario 12: !radar demo, solo, no detector at first. sim/radar.db mirrors the
-- user's: zone r50 around (208.15, -108.68), GammerPro2000 trusted.
MOCK.mainThread = true
MOCK.detDelay = 0.1
MOCK.chatInterval = 2.5
local G, A = "GammerPro2000", "Alex"
local RADAR = {}
local realPrint = print
print = function(...)
  local line = table.concat({ ... }, " ")
  if line:find("^RADAR: ") then RADAR[#RADAR + 1] = line end
  return realPrint(...)
end
local function radarCount(pat) local n = 0 for _, l in ipairs(RADAR) do if l:find(pat) then n = n + 1 end end return n end
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end
local function panel()
  local t = {}
  for i = 1, 12 do local e = el("hud.radar.l" .. i); if e then t[#t + 1] = e.text end end
  return table.concat(t, " | ")
end
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end

function SCENARIO()
  local dbBefore = readFile("radar.db")
  wear(G, 300, 64, -100, 0)                    -- outside the zone
  wear(A, 230, 64, -100, 0)                    -- Alex wears goggles too, but isn't trusted
  tick(2)
  say(A, "!radar demo"); tick(2)
  check("untrusted can't start the demo", toastHas("Only trusted players"), newestToast())
  say(G, "!radar demo"); tick(2)
  check("must stand inside a zone", toastHas("Stand inside a base zone first"), newestToast())
  unwear(A)
  wear(G, 220, 64, -100, 0)                    -- inside, ~15 from the centre
  local t0 = os.clock()
  say(G, "!radar demo"); wait(0.5)
  check("demo starts without a detector", toastHas("Demo on"), newestToast())
  check("panel marked [DEMO], friend shown at once", panel():find("^%[DEMO%] Base: 1 player") and panel():find("DemoFriend"), panel())

  -- first intruder alert within ~10 s
  local firstAt
  MOCK.trackGaps = true; MOCK.maxUpdateGap = 0
  for i = 1, 40 do
    wait(0.25)
    if not firstAt and radarCount("Intruder: DemoStranger entered base") > 0 then firstAt = os.clock() - t0 end
  end
  check("first alert within 10 s", firstAt and firstAt <= 10, firstAt)
  check("alert on screen + chat", chatHas(G, "Intruder: DemoStranger entered base"))
  check("stranger listed first in red", el("hud.radar.l2") and el("hud.radar.l2").text:find("^DemoStranger") and
    el("hud.radar.l2").color == 0xFFFF5555, panel())

  say(G, "!esp on"); wait(0.5)
  check("ESP works with only demo players", count("nav.esp.line.") == 2, count("nav.esp.line."))

  -- run to ~90 s: second alert ~75 s after the first; DemoHidden never shown
  local hiddenSeen = false
  while os.clock() - t0 < 90 do
    wait(0.5)
    if panel():find("DemoHidden") then hiddenSeen = true end
    for i = 1, 8 do local e = el("nav.esp.txt." .. i); if e and e.text:find("DemoHidden") then hiddenSeen = true end end
  end
  local gap = math.max(MOCK.maxUpdateGap or 0, os.clock() - MOCK.lastUpdateAt)
  MOCK.trackGaps = false
  check("second alert ~75 s after the first", radarCount("Intruder: DemoStranger") == 2, table.concat(RADAR, " / "))
  check("DemoHidden never appears", not hiddenSeen)
  check("panel redrawn every tick while the demo runs", gap <= 0.5 + 1e-9, gap)
  check("DemoFriend never alerts", radarCount("DemoFriend") == 0)

  -- off: everything demo disappears at once
  say(G, "!radar demo off"); wait(0.3)
  check("demo off: no [DEMO] and no demo names", not panel():find("DEMO") and not panel():find("Demo"), panel())
  check("demo off: ESP elements gone", count("nav.esp.") == 0, count("nav.esp."))
  -- alert state was cleared: a new demo alerts again right away (no cooldown left over)
  local before = radarCount("Intruder: DemoStranger")
  local t1 = os.clock()
  say(G, "!radar demo"); wait(9)
  check("restarted demo alerts again within 10 s", radarCount("Intruder: DemoStranger") == before + 1)
  say(G, "!radar demo off"); wait(0.5)

  -- a real player named DemoFriend (standing outside) is not overwritten by the fake one
  place("DemoFriend", 900, 64, 900)
  MOCK.attachDetector()
  wait(3)
  say(G, "!radar demo"); wait(2)
  check("real DemoFriend (outside) wins: not listed", not panel():find("DemoFriend"), panel())
  say(G, "!radar demo off"); wait(0.5)

  check("radar.db untouched by the demo", readFile("radar.db") == dbBefore)
  check("trust list unchanged (DemoFriend not trusted)", not (readFile("radar.db") or ""):lower():find("demo"))
end
function POST()
  check("Ctrl+T: buffer cleared", next(MOCK.elements) == nil)
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
