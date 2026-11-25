-- Headless checks for radarlib. Run in CC:  radartest
local R = require "radarlib"

local pass, fail = 0, 0
local function check(name, cond, detail)
  if cond then pass = pass + 1; print("PASS " .. name)
  else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end
local function P(name, x, z, dim, y, yaw)
  return { name = name, x = x, y = y or 64, z = z, dim = dim or "overworld", yaw = yaw }
end

---------------------------------------------------------------------------
-- normalize
---------------------------------------------------------------------------
do
  local p = R.normalize("Bob", { x = 10, y = 64, z = -5, dimension = "minecraft:the_nether", yaw = 90 })
  check("normalize: fields", p and p.x == 10 and p.z == -5 and p.dim == "the_nether" and p.yaw == 90 and p.name == "Bob")
  check("normalize: uppercase X/Y/Z", R.normalize("a", { X = 1, Y = 2, Z = 3 }) ~= nil)
  check("normalize: nil / error string", R.normalize("a", nil) == nil and R.normalize("a", "offline") == nil)
  check("normalize: missing z", R.normalize("a", { x = 1, y = 2 }) == nil)
  check("normalize: numeric strings", R.normalize("a", { x = "1.5", y = "2", z = "3" }).x == 1.5)
  check("normDim", R.normDim("minecraft:overworld") == "overworld" and R.normDim("Overworld") == "overworld" and R.normDim(nil) == nil)
end

---------------------------------------------------------------------------
-- zones
---------------------------------------------------------------------------
do
  local db = R.new()
  check("setZone ok", R.setZone(db, "home", 0, 64, 0, 20, "overworld") == true)
  check("setZone radius too small", R.setZone(db, "x", 0, 64, 0, 4, "overworld") == false)
  check("setZone radius too big", R.setZone(db, "x", 0, 64, 0, 501, "overworld") == false)
  check("setZone radius not a number", R.setZone(db, "x", 0, 64, 0, "abc", "overworld") == false)
  check("setZone default name", R.setZone(db, nil, 1000, 64, 0, 10, "overworld") == true and R.findZone(db, "base"))
  R.setZone(db, "HOME", 5, 64, 5, 30, "overworld")
  check("setZone replaces (case-insensitive)", #db.zones == 2 and R.findZone(db, "home").r == 30)
  check("zoneOf inside", R.zoneOf(db.zones, P("a", 20, 20)) ~= nil)       -- 21.2 from (5,5)
  check("zoneOf horizontal only", R.zoneOf(db.zones, P("a", 5, 5, "overworld", 200)) ~= nil)
  check("zoneOf outside", R.zoneOf(db.zones, P("a", 40, 40)) == nil)
  check("zoneOf other dimension", R.zoneOf(db.zones, P("a", 5, 5, "the_nether")) == nil)
  check("zoneOf unknown dimension matches", R.zoneOf(db.zones, { name = "a", x = 5, y = 64, z = 5 }) ~= nil)
  check("zoneOf with extra", R.zoneOf(db.zones, P("a", 5, 37)) == nil and R.zoneOf(db.zones, P("a", 5, 37), 3) ~= nil)
  check("removeZone", R.removeZone(db, "base") and #db.zones == 1 and not R.removeZone(db, "nope"))
end

---------------------------------------------------------------------------
-- trust
---------------------------------------------------------------------------
do
  local db = R.new()
  check("bootstrap when empty and wearing", R.canAdmin(db, "Steve", true) == "bootstrap")
  local ok, why = R.canAdmin(db, "Steve", false)
  check("no bootstrap without goggles", ok == false and why:find("goggles"))
  R.trust(db, "Steve")
  check("trusted can admin", R.canAdmin(db, "steve", false) == true)
  check("untrusted cannot admin once list non-empty", R.canAdmin(db, "Alex", true) == false)
  check("trust is case-insensitive", R.isTrusted(db, "STEVE"))
  check("trust twice refused", R.trust(db, "steve") == false)
  check("can't remove the last trusted", R.untrust(db, "Steve") == false)
  R.trust(db, "Alex")
  check("untrust works with two", R.untrust(db, "alex") == true and not R.isTrusted(db, "Alex"))
  check("untrust unknown", R.untrust(db, "Nobody") == false)
  R.trust(db, "bob")
  local l = R.trustedList(db)
  check("trustedList sorted, display case", #l == 2 and l[1] == "bob" and l[2] == "Steve", table.concat(l, ","))
end

---------------------------------------------------------------------------
-- panel
---------------------------------------------------------------------------
do
  local db = R.new()
  R.setZone(db, "home", 0, 64, 0, 50, "overworld")
  R.setZone(db, "farm", 0, 64, 0, 50, "the_nether")
  R.trust(db, "Me"); R.trust(db, "Friend")
  local viewer = P("Me", 0, 0, "overworld", 64, 0) -- facing south (+z)
  local players = {
    P("Me", 0, 0),
    P("Friend", 0, 10),             -- 10 m ahead
    P("Thief", 20, 0),              -- 20 m, east = left when facing south
    P("Spy", 0, -5),                -- 5 m behind
    P("Far", 300, 300),             -- outside
    P("Nether", 1, 1, "the_nether"),-- in farm, other dimension
  }
  local pn = R.panel(db, viewer, players, 6)
  check("panel header", pn.header == "Base: 4 players, 3 strangers", pn.header)
  check("panel: strangers first, nearest first", pn.lines[1].text:find("^Spy") and pn.lines[2].text:find("^Thief"),
    pn.lines[1].text .. " / " .. pn.lines[2].text)
  check("panel: stranger flagged", pn.lines[1].untrusted and pn.lines[2].untrusted)
  check("panel: distance + cue", pn.lines[1].text == "Spy  5m v" and pn.lines[2].text == "Thief  20m <<", pn.lines[2].text)
  check("panel: other dimension shows the zone name, after those with a distance",
    pn.lines[3].text == "Nether  @farm" and pn.lines[3].untrusted, pn.lines[3].text)
  check("panel: then trusted", pn.lines[4].text == "Friend  10m ^" and not pn.lines[4].untrusted, pn.lines[4].text)
  check("panel: viewer and outsiders not listed", #pn.lines == 4)
  local many = {}
  for i = 1, 9 do many[i] = P("p" .. i, i, 0) end
  local pm = R.panel(db, viewer, many, 6)
  check("panel: 6 lines then +N more", #pm.lines == 7 and pm.lines[7].text == "+3 more", pm.lines[7] and pm.lines[7].text)
  check("panel: empty", R.panel(db, viewer, { P("Me", 0, 0) }, 6).header == "Base: clear")
  check("panel: no viewer still lists (no distances)", R.panel(db, nil, players, 6).count == 5)
end

---------------------------------------------------------------------------
-- alerts
---------------------------------------------------------------------------
do
  local db = R.new()
  R.setZone(db, "home", 0, 64, 0, 20, "overworld")
  R.trust(db, "Me")
  local st = R.newAlertState()
  local ev = R.alertUpdate(st, db, { P("Me", 0, 0), P("Early", 5, 5) }, 0)
  check("first snapshot: one summary, no enter", #ev == 1 and ev[1].kind == "summary" and ev[1].names[1] == "Early")
  ev = R.alertUpdate(st, db, { P("Me", 0, 0), P("Early", 5, 5) }, 1)
  check("staying inside: no alert", #ev == 0)
  ev = R.alertUpdate(st, db, { P("Thief", 25, 0) }, 2)
  check("outside: no alert", #ev == 0)
  ev = R.alertUpdate(st, db, { P("Thief", 19, 0) }, 3)
  check("enter: alert", #ev == 1 and ev[1].kind == "enter" and ev[1].name == "Thief" and ev[1].zone == "home")
  ev = R.alertUpdate(st, db, { P("Thief", 21, 0) }, 4)      -- just over the edge: still "inside" (hysteresis)
  ev = R.alertUpdate(st, db, { P("Thief", 19.5, 0) }, 5)
  check("border flapping: no repeat", #ev == 0)
  R.alertUpdate(st, db, { P("Thief", 40, 0) }, 6)           -- clearly out
  ev = R.alertUpdate(st, db, { P("Thief", 10, 0) }, 7)
  check("re-entry within cooldown: no repeat", #ev == 0)
  R.alertUpdate(st, db, { P("Thief", 40, 0) }, 8)
  ev = R.alertUpdate(st, db, { P("Thief", 10, 0) }, 100)
  check("re-entry after cooldown: alert", #ev == 1)
  ev = R.alertUpdate(st, db, { P("Me", 0, 0), P("Thief", 10, 0) }, 200)
  check("trusted never alerts", #ev == 0)
  R.alertUpdate(st, db, {}, 201)                           -- everyone logged off
  ev = R.alertUpdate(st, db, { P("Thief", 10, 0) }, 300)
  check("log off and back on inside: alert (after cooldown)", #ev == 1)
  local st2 = R.newAlertState()
  check("first snapshot with nobody inside: no events", #R.alertUpdate(st2, db, { P("Me", 0, 0) }, 0) == 0)
end

---------------------------------------------------------------------------
-- ESP
---------------------------------------------------------------------------
do
  local db = R.new()
  R.setZone(db, "home", 0, 64, 0, 50, "overworld")
  R.trust(db, "Me"); R.trust(db, "Friend")
  local players = { P("Me", 0, 0), P("Friend", 3, 0), P("Thief", 10, 0), P("Nether", 1, 0, "the_nether"),
    P("Outside", 200, 0) }
  for i = 1, 10 do players[#players + 1] = P("p" .. i, 20 + i, 0) end
  local t = R.espTargets(db, P("Me", 0, 0), players, 20, 100, 8)
  check("esp: nearest 8", t and #t == 8, t and #t)
  check("esp: sorted, viewer excluded", t[1].p.name == "Friend" and t[2].p.name == "Thief")
  check("esp: trusted flag", t[1].trusted == true and t[2].trusted == false)
  for _, x in ipairs(t) do
    if x.p.name == "Nether" or x.p.name == "Outside" or x.p.name == "Me" then check("esp: excluded " .. x.p.name, false) end
  end
  local t2, why = R.espTargets(db, P("Me", 120, 0), players, 20, 100, 8)
  check("esp: not near a base", t2 == nil and why == "not near a base")
  local t3 = R.espTargets(db, P("Me", 65, 0), players, 20, 100, 8)
  check("esp: within 20 of the edge works", t3 ~= nil)
  local t4 = R.espTargets(db, P("Me", 0, 0, "the_nether"), players, 20, 100, 8)
  check("esp: other dimension = not near", t4 == nil)
  local t5 = R.espTargets(db, P("Me", -40, 0), { P("Far", 45, 0) }, 20, 100, 8)
  check("esp: 100 block range", t5 and #t5 == 1)
  local t6 = R.espTargets(db, P("Me", -49, 0), { P("Far", 49, 60) }, 20, 100, 8)
  check("esp: outside the zone not drawn", t6 and #t6 == 0)
end

---------------------------------------------------------------------------
-- demo mode
---------------------------------------------------------------------------
do
  -- the user's real zone: centre (208.15, -108.68), r 50, overworld
  local db = R.new()
  R.setZone(db, "base", 208.15, 64, -108.68, 50, "overworld")
  R.setZone(db, "farm", 400, 64, -108.68, 40, "overworld") -- a second zone in the way
  R.trust(db, "GammerPro2000")
  local zone = db.zones[1]
  local sx, sz = 220, -100 -- the speaker, inside
  local demo = R.newDemo(db.zones, zone, sx, 64, sz, "overworld", 1000)
  local function at(t) local l = R.demoPlayers(demo, t); return l[1], l[2], l[3] end

  local s0, f0, h0 = at(1000)
  check("demo: three players, same dim and y", s0.dim == "overworld" and f0.y == 64 and h0.dim == "overworld")
  check("demo: stranger starts outside the zone", R.zoneOf(db.zones, s0) == nil, R.hdist(zone.x, zone.z, s0.x, s0.z))
  check("demo: friend inside, ~10 from speaker, trusted for display only",
    R.zoneOf(db.zones, f0) and math.abs(R.hdist(sx, sz, f0.x, f0.z) - 10) < 0.01 and f0.demoTrusted
    and not R.isTrusted(db, "DemoFriend"))
  check("demo: hidden outside every zone", R.zoneOf(db.zones, h0) == nil)

  -- walking speed and the path (the edge nearest the speaker)
  local maxStep, minD, maxD = 0, math.huge, 0
  local prev = s0
  local hiddenIn = false
  for t = 1000.25, 1000 + 150, 0.25 do
    local s, _, h = at(t)
    maxStep = math.max(maxStep, R.hdist(prev.x, prev.z, s.x, s.z) / 0.25)
    local d = R.hdist(zone.x, zone.z, s.x, s.z)
    minD, maxD = math.min(minD, d), math.max(maxD, d)
    prev = s
    if R.zoneOf(db.zones, h) then hiddenIn = true end
  end
  check("demo: hidden never inside over time", not hiddenIn)
  check("demo: walks at about 2 blocks/s", maxStep <= 2.01 and maxStep >= 1.9, maxStep)
  check("demo: path from 12 inside to 11 outside", math.abs(minD - 38) < 0.1 and math.abs(maxD - 61) < 0.1, minD .. ".." .. maxD)
  -- the path crosses the edge nearest the speaker: speaker 14.6 from centre -> edge 35.4 away
  check("demo: crosses the edge nearest the speaker", R.hdist(sx, sz, demo.inX, demo.inZ) < 40 and
    math.abs(R.hdist(sx, sz, demo.outX, demo.outZ) - (50 - R.hdist(sx, sz, zone.x, zone.z) + 11)) < 0.01)

  -- alerts over 150 s, sampled every 0.25 s: entry ~5.5 s, again ~75 s later
  local st = R.newAlertState()
  R.alertUpdate(st, db, { { name = "GammerPro2000", x = sx, y = 64, z = sz, dim = "overworld" } }, 999) -- already started
  local alerts = {}
  for t = 1000, 1150, 0.25 do
    for _, e in ipairs(R.alertUpdate(st, db, R.mergeDemo({}, R.demoPlayers(demo, t)), t, 3, 60)) do
      alerts[#alerts + 1] = { t = t - 1000, e = e }
    end
  end
  check("demo: two intruder alerts in 150 s", #alerts == 2, #alerts)
  check("demo: first alert within 10 s", alerts[1] and alerts[1].t <= 10 and alerts[1].e.name == "DemoStranger",
    alerts[1] and alerts[1].t)
  check("demo: second alert about 75 s later", alerts[2] and math.abs(alerts[2].t - alerts[1].t - 75) < 1,
    alerts[2] and alerts[2].t)
  check("demo: only the stranger alerts", alerts[1] and alerts[1].e.name == "DemoStranger" and
    alerts[2] and alerts[2].e.name == "DemoStranger")

  -- panel: stranger red when inside, friend white, hidden never listed
  local viewer = { name = "GammerPro2000", x = sx, y = 64, z = sz, dim = "overworld", yaw = 0 }
  local pn = R.panel(db, viewer, R.mergeDemo({}, R.demoPlayers(demo, 1020)), 6)
  local txt = {}
  for _, l in ipairs(pn.lines) do txt[#txt + 1] = l.text end
  txt = table.concat(txt, " | ")
  check("demo panel: stranger (red, first) and friend (white)", pn.lines[1] and pn.lines[1].text:find("^DemoStranger") and
    pn.lines[1].untrusted and pn.lines[2] and pn.lines[2].text:find("^DemoFriend") and not pn.lines[2].untrusted, txt)
  check("demo panel: hidden never listed", not txt:find("DemoHidden"))
  local esp = R.espTargets(db, viewer, R.mergeDemo({}, R.demoPlayers(demo, 1020)), 20, 100, 8)
  local friendTrusted = false
  for _, e in ipairs(esp or {}) do if e.p.name == "DemoFriend" then friendTrusted = e.trusted end end
  check("demo esp: stranger + friend (friend drawn as trusted)", esp and #esp == 2 and friendTrusted)

  -- a real player with a demo name is not overwritten
  local real = { { name = "demofriend", x = 0, y = 0, z = 0, dim = "overworld" } }
  local m = R.mergeDemo(real, R.demoPlayers(demo, 1020))
  local n, realKept = 0, false
  for _, p in ipairs(m) do if p.name:lower() == "demofriend" then n = n + 1; realKept = not p.demo end end
  check("merge: real player with a demo name wins, no duplicate", n == 1 and realKept and #m == 3)
  R.clearDemoAlerts(st)
  check("clearDemoAlerts", st.inside.demostranger == nil and st.lastAlert.demostranger == nil)

  -- speaker on the centre of a tiny zone
  local db2 = R.new()
  R.setZone(db2, "tiny", 0, 64, 0, 5, "overworld")
  local d2 = R.newDemo(db2.zones, db2.zones[1], 0, 64, 0, "overworld", 0)
  local l0, l30 = R.demoPlayers(d2, 0), R.demoPlayers(d2, 20)
  check("demo tiny zone: stranger gets inside, friend inside, hidden outside",
    R.zoneOf(db2.zones, l30[1]) ~= nil and R.zoneOf(db2.zones, l0[2]) ~= nil and R.zoneOf(db2.zones, l0[3]) == nil)
end

---------------------------------------------------------------------------
-- persistence
---------------------------------------------------------------------------
do
  local db = R.new()
  R.setZone(db, "home", 1.5, 64, -2.5, 40, "overworld")
  R.setZone(db, "farm", 100, 70, 100, 15, nil)
  R.trust(db, "Steve")
  local db2 = R.deserialize(R.serialize(db))
  check("roundtrip zones", db2 and #db2.zones == 2 and db2.zones[1].x == 1.5 and db2.zones[1].dim == "overworld"
    and db2.zones[2].dim == nil and db2.zones[2].r == 15)
  check("roundtrip trusted", db2 and db2.trusted.steve == "Steve")
  check("corrupt -> nil", R.deserialize("{{ nope") == nil and R.deserialize("") == nil)
  local db3 = R.deserialize("{ zones = { { name = 'ok', x = 1, z = 2, r = 10 }, { name = 'bad' }, 5 }, trusted = { 7, Bob = 'Bob' } }")
  check("malformed entries dropped", db3 and #db3.zones == 1 and db3.trusted.bob == "Bob")
end

print(("%d passed, %d failed"):format(pass, fail))
if fail == 0 then print("ALL TESTS PASSED") else print("SOME TESTS FAILED") end
return fail == 0
