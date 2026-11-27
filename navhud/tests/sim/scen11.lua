-- Scenario 11: player radar. Detector + chat are main-thread (block their
-- coroutine); detector calls are slow (0.1 s each, 10 players -> ~1.1 s/poll);
-- chat box: 1 msg / 2.5 s, sends block 0.3 s. Real graph copy for navigation.
MOCK.mainThread = true
MOCK.detDelay = 0.1
MOCK.chatInterval = 2.5
MOCK.blockSecs = 0.3
local S, A = "Steve", "Alex"
-- count the alerts NavHUD raised (its "RADAR: ..." terminal lines)
local RADAR = {}
local realPrint = print
print = function(...)
  local line = table.concat({ ... }, " ")
  if line:find("^RADAR: ") then RADAR[#RADAR + 1] = line end
  return realPrint(...)
end
local function radarCount(pat) local n = 0 for _, l in ipairs(RADAR) do if l:find(pat) then n = n + 1 end end return n end
local CX, CZ = 173.4, -47.4 -- zone centre (chain end, node 17 "test2")
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end
local function panelText()
  local t = {}
  for i = 1, 12 do local e = el("hud.radar.l" .. i); if e then t[#t + 1] = e.text end end
  return table.concat(t, " | ")
end
local function readFile(p) local f = fs.open(p, "r"); if not f then return nil end local s = f.readAll(); f.close(); return s end

function SCENARIO()
  wear(S, CX, 63, CZ, 0)
  tick(2)
  -- no detector: radar says so, navigation unaffected
  say(S, "!radar"); tick(2)
  check("no detector: radar says so", toastHas("No player detector found"), newestToast())
  say(S, "!nav storage"); tick(2)
  check("no detector: !nav replies normally", toastHas("No route to storage") or toastHas("Navigating"), newestToast())
  say(S, "!nav off"); tick(2)

  -- 10 online players; detector attached later
  place("Early", CX + 5, 63, CZ + 5)            -- stranger, already inside
  place("Friend", CX - 8, 63, CZ)                -- will be trusted, inside
  place("Far1", CX + 300, 63, CZ)                -- outside
  place("Nether", CX, 63, CZ, "minecraft:the_nether")
  for i = 1, 5 do place("Out" .. i, CX + 60 + i, 63, CZ) end
  MOCK.attachDetector()
  wait(3)
  say(S, "!radar"); tick(2)
  check("detector picked up after attach", not toastHas("No player detector"), newestToast())

  -- trust bootstrap + zone
  say(A, "!base set 30 home"); tick(2)          -- Alex isn't wearing goggles
  check("bootstrap needs goggles", toastHas("Wear linked goggles to become"), newestToast())
  say(S, "!base set 30 home"); tick(2)
  check("first wearer becomes trusted", toastHas("first trusted player"), newestToast())
  check("zone set with dimension", toastHas("Zone 'home' set: radius 30 around you in overworld"), newestToast())
  check("radar.db written", (readFile("radar.db") or ""):find("home") ~= nil)
  say(A, "!trust Alex"); tick(2)
  check("untrusted can't trust", toastHas("Only trusted players"), newestToast())
  say(S, "!trust Friend"); tick(2)
  say(S, "!untrust Friend"); tick(2)
  say(S, "!untrust Steve"); tick(2)
  check("last trusted can't be removed", toastHas("Can't remove the last trusted player"), newestToast())
  say(S, "!trust Friend"); tick(2)
  say(S, "!trust list"); tick(2)
  check("trust list", toastHas("Trusted: Friend, Steve"), newestToast())

  -- first snapshot with a zone: one summary for those already inside
  wait(3)
  check("one summary for players already inside (Friend not trusted yet then)", radarCount("Already inside:") == 1 and radarCount("Already inside: Early, Friend$") == 1, table.concat(RADAR, " / "))
  check("no intruder alert for Early", radarCount("Intruder: Early") == 0)

  -- panel
  check("panel header", el("hud.radar.l1") and el("hud.radar.l1").text == "Base: 2 players, 1 stranger", panelText())
  check("stranger listed first, red", el("hud.radar.l2") and el("hud.radar.l2").text:find("^Early") and
    el("hud.radar.l2").color == 0xFFFF5555, panelText())
  check("trusted white", el("hud.radar.l3") and el("hud.radar.l3").text:find("^Friend") and
    el("hud.radar.l3").color == 0xFFFFFFFF, panelText())
  check("viewer not listed", not panelText():find("Steve"))

  -- intruder enters while we keep typing commands; frames and replies keep coming
  MOCK.trackGaps = true
  MOCK.maxUpdateGap = 0
  place("Thief", CX + 50, 63, CZ)
  wait(2)
  place("Thief", CX + 20, 63, CZ)               -- enters
  local okCmds = 0
  for i = 1, 8 do
    say(S, "!nav status"); wait(0.5)
    if toastHas("nodes") then okCmds = okCmds + 1 end
    place("Thief", CX + 20 + (i % 2) * 11, 63, CZ) -- walks along the edge (19.?..31): no flapping
    wait(1)
  end
  local gap = math.max(MOCK.maxUpdateGap or 0, os.clock() - MOCK.lastUpdateAt)
  MOCK.trackGaps = false
  print(("  detector calls %d, blocking calls %d, max frame gap %.2f s"):format(MOCK.detCalls or 0, MOCK.blockedCalls or 0, gap))
  check("frames every tick while the detector is slow", gap <= 0.5 + 1e-9, gap)
  check("commands answered on screen within 0.5 s", okCmds == 8, okCmds)
  local alerts = 0
  for _, m in ipairs(MOCK.chat) do if m.msg:find("Intruder: Thief") then alerts = alerts + 1 end end
  check("intruder alert raised once (no border flapping)", radarCount("Intruder: Thief entered home") == 1, table.concat(RADAR, " / "))
  check("intruder alert reached chat despite later replies", alerts == 1, alerts)
  check("panel shows the intruder", panelText():find("Thief"), panelText())

  -- ESP
  say(A, "!esp on"); tick(2)
  check("untrusted can't use ESP", toastHas("Only trusted players"), newestToast())
  say(S, "!esp"); tick(3)                         -- bare !esp toggles on
  check("ESP on", toastHas("ESP on"), newestToast())
  local n = count("nav.esp.line.")
  check("ESP draws inside players (Early, Friend, Thief)", n == 3, n)
  local lab = el("nav.esp.txt.1")
  check("ESP label billboard with distance", lab and lab.billboard and lab.text:find("%dm$"), lab and lab.text)
  local ln = el("nav.esp.line.1")
  check("ESP line starts ~1.5 from viewer at body height", ln and math.abs(ln.a[2] - 64) < 0.6 and
    math.abs(math.sqrt((ln.a[1] - CX) ^ 2 + (ln.a[3] - CZ) ^ 2) - 1.5) < 0.6)
  wear(S, CX + 200, 63, CZ, 0)                    -- far from any zone
  wait(2.5)
  check("ESP far from base: nothing drawn", count("nav.esp.") == 0)
  check("ESP far from base: panel says so", panelText():find("ESP: not near a base"), panelText())
  wear(S, CX, 63, CZ, 0); wait(2.5)
  say(S, "!esp off"); tick(2)
  check("ESP off clears", count("nav.esp.") == 0)

  -- panel on/off, debug
  say(S, "!radar off"); tick(2)
  check("radar off hides the panel", el("hud.radar.l1") == nil)
  say(S, "!radar on"); tick(2)
  check("radar on shows it", el("hud.radar.l1") ~= nil)
  say(S, "!radar debug"); tick(2)
  check("radar debug reply", toastHas("Raw detector data printed"), newestToast())
  say(S, "!radar help"); wait(15)
  check("radar help arrives as separate chat messages",
    chatHas(S, "^!radar %- radar status") and chatHas(S, "^!radar on %- show"))
  check("radar help is not on the HUD", not toastHas("!radar on"), newestToast())

  -- navigation alongside the radar
  wear(S, 207.4, 64.0, -78.4, 0)
  say(S, "!nav test2"); wait(1)
  check("navigation works with the radar running", count("nav.seg.") > 0, newestToast())

  -- zones: list / remove
  say(S, "!base list"); tick(2)
  check("base list", toastHas("Zones: home r30"), newestToast())
  say(A, "!base remove home"); tick(2)
  check("untrusted can't remove zones", toastHas("Only trusted"), newestToast())
  say(S, "!base remove home"); tick(2)
  check("zone removed", toastHas("Zone 'home' removed"), newestToast())
  wait(2)
  check("no zones: no panel", el("hud.radar.l1") == nil)
end
function POST()
  check("Ctrl+T: buffer cleared", next(MOCK.elements) == nil)
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
