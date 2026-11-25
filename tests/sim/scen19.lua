-- Scenario 19: visit log (Part 6). radar.db: zone "base" r50 around
-- (208.15, -108.68), GammerPro2000 trusted (see run_all.py). Detector attached.
MOCK.detector = true
local G = "GammerPro2000"
local CX, CZ = 208.15, -108.68
local VISIT = {}
local TERM = {}
local realPrint = print
print = function(...)
  local line = table.concat({ ... }, " ")
  TERM[#TERM + 1] = line
  if line:find("^VISIT: ") then VISIT[#VISIT + 1] = line end
  return realPrint(...)
end
local function visitCount(pat) local n = 0 for _, l in ipairs(VISIT) do if l:find(pat) then n = n + 1 end end return n end
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end

place("Early", CX - 10, 64, CZ) -- already inside when NavHUD starts: not logged as entering
function SCENARIO()
  wear(G, CX + 5, 64, CZ, 0)
  place("Bob", CX + 100, 64, CZ)
  wait(3)
  check("players inside at start are not logged", #VISIT == 0, table.concat(VISIT, " / "))

  place("Bob", CX + 45, 64, CZ); wait(2.5)
  check("Bob entered (stranger)", visitCount("Bob %(stranger%) entered base") == 1, table.concat(VISIT, " / "))
  check("saved to visits.db", (readFile("visits.db") or ""):find("Bob") ~= nil)
  for i = 1, 6 do place("Bob", CX + (i % 2 == 0 and 49 or 52), 64, CZ); wait(2.5) end
  check("border walking: no repeats", visitCount("Bob") == 1, table.concat(VISIT, " / "))
  place("Bob", CX + 60, 64, CZ); wait(2.5)
  check("Bob left", visitCount("Bob %(stranger%) left base") == 1, table.concat(VISIT, " / "))

  say(G, "!trust Alice"); tick(2)
  place("Alice", CX + 10, 64, CZ + 10); wait(2.5)
  check("Alice entered (trusted)", visitCount("Alice %(trusted%) entered base") == 1, table.concat(VISIT, " / "))
  unplace("Early"); wait(2.5)
  check("logging off inside is a leave", visitCount("Early %(stranger%) logged off in base") == 1, table.concat(VISIT, " / "))

  -- the radar viewer is never logged
  wear(G, CX + 200, 64, CZ, 0); wait(2.5)
  wear(G, CX + 5, 64, CZ, 0); wait(2.5)
  check("viewer not logged", visitCount("GammerPro2000") == 0, table.concat(VISIT, " / "))

  -- !log
  say(G, "!log"); tick(2)
  check("!log: newest on screen", toastHas("Alice %(trusted%) entered base") and toastHas("logged off"), newestToast())
  check("!log: date/time", toastHas("^%d%d%-%d%d %d%d:%d%d "), newestToast())
  check("!log: more printed on the computer", (function()
    for _, l in ipairs(TERM) do if l:find("Bob %(stranger%) entered base") and not l:find("^VISIT") then return true end end
    return false end)())
  check("!log: one chat line", chatHas(G, "; .*; "), lastChat(G))
  say(G, "!log strangers"); tick(2)
  check("!log strangers: no trusted", not toastHas("Alice") and toastHas("Bob") and toastHas("Early"), newestToast())

  -- demo players appear, marked, but are never saved
  say(G, "!radar demo"); wait(10)
  check("demo stranger logged, marked demo", visitCount("DemoStranger %(stranger, demo%) entered base") == 1, table.concat(VISIT, " / "))
  say(G, "!log"); tick(2)
  check("!log shows demo entries", toastHas("demo%) entered"), newestToast())
  say(G, "!radar demo off"); wait(3)
  check("demo off: no leave entries", visitCount("Demo%a+ %b() left") == 0 and visitCount("Demo%a+ %b() logged off") == 0, table.concat(VISIT, " / "))
  wait(3)
  check("demo never in visits.db", not (readFile("visits.db") or ""):find("Demo"))

  -- untrusted can't read it; clear
  wear("Bob", CX + 60, 64, CZ, 0)
  say("Bob", "!log"); tick(2)
  check("untrusted refused", toastHas("Only trusted players can see the visit log"), newestToast())
  unwear("Bob")
  say(G, "!log clear"); tick(2)
  check("cleared", toastHas("Visit log cleared"), newestToast())
  check("visits.db emptied", (readFile("visits.db") or "x"):find("^{%s*}$") ~= nil, readFile("visits.db"))
  say(G, "!log"); tick(2)
  check("empty log", toastHas("No visits logged yet"), newestToast())
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
