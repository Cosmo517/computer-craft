-- version: 1
-- radarlib: pure logic for the NavHUD player radar (no peripheral calls).
--
-- A "player" here is a normalized table { name, x, y, z, dim, yaw } built from
-- whatever the Advanced Peripherals player detector returns (see normalize).
-- A zone is { name, x, y, z, r, dim }: inside = horizontal distance <= r and
-- the same dimension (a zone or player with an unknown dimension matches any).
-- The radar database (radar.db) is { zones = { zone, ... }, trusted = { [lowerName] = displayName } }.

local nav = require "navlib"
local radarlib = {}

---------------------------------------------------------------------------
-- Detector data
---------------------------------------------------------------------------

-- "minecraft:overworld" and "overworld" are the same dimension.
function radarlib.normDim(d)
  if type(d) ~= "string" or d == "" then return nil end
  d = d:lower()
  return (d:gsub("^minecraft:", ""))
end

local function num(v) return type(v) == "number" and v or tonumber(v) end

-- Build a player from a raw getPlayerPos result. The exact shape is
-- unverified, so accept a few likely field names. Returns nil if there is no
-- usable position (e.g. the call returned nil or an error string).
function radarlib.normalize(name, t)
  if type(t) ~= "table" then return nil end
  local x = num(t.x or t.X or (t.pos and t.pos.x))
  local y = num(t.y or t.Y or (t.pos and t.pos.y))
  local z = num(t.z or t.Z or (t.pos and t.pos.z))
  if not (x and y and z) then return nil end
  return {
    name = tostring(t.name or name),
    x = x, y = y, z = z,
    dim = radarlib.normDim(t.dimension or t.dim or t.world),
    yaw = num(t.yaw or t.rotation),
  }
end

local function sameDim(a, b) return a == nil or b == nil or a == b end
radarlib.sameDim = sameDim

local function hdist(ax, az, bx, bz)
  local dx, dz = bx - ax, bz - az
  return math.sqrt(dx * dx + dz * dz)
end
radarlib.hdist = hdist

---------------------------------------------------------------------------
-- Zones
---------------------------------------------------------------------------

function radarlib.findZone(db, name)
  local key = tostring(name):lower()
  for i, z in ipairs(db.zones) do
    if z.name:lower() == key then return z, i end
  end
  return nil
end

-- Add or replace a zone. Returns true or false + reason.
function radarlib.setZone(db, name, x, y, z, r, dim, minR, maxR)
  r = tonumber(r)
  if not r then return false, "Radius must be a number." end
  if r < (minR or 5) or r > (maxR or 500) then
    return false, ("Radius must be %d..%d."):format(minR or 5, maxR or 500)
  end
  name = nav.cleanName(name or "base")
  if name == "" or #name > 24 or name:find(":", 1, true) then return false, "Bad zone name (max 24 characters, no ':')." end
  local zone = { name = name, x = x, y = y, z = z, r = r, dim = dim }
  local _, i = radarlib.findZone(db, name)
  if i then db.zones[i] = zone else db.zones[#db.zones + 1] = zone end
  return true, zone
end

function radarlib.removeZone(db, name)
  local _, i = radarlib.findZone(db, name or "base")
  if not i then return false end
  table.remove(db.zones, i)
  return true
end

-- Zone a player is in: the first zone (in list order) that contains them.
-- extra (optional) widens every zone by that many blocks (hysteresis / "near").
function radarlib.zoneOf(zones, p, extra)
  for _, z in ipairs(zones) do
    if sameDim(z.dim, p.dim) and hdist(z.x, z.z, p.x, p.z) <= z.r + (extra or 0) then return z end
  end
  return nil
end

---------------------------------------------------------------------------
-- Trust
---------------------------------------------------------------------------

function radarlib.isTrusted(db, name)
  return db.trusted[tostring(name):lower()] ~= nil
end

-- Trusted for display purposes: real trust, or a demo player marked trusted
-- (demo trust is never written to the trusted list, so it can't run commands).
local function trustedP(db, p)
  return p.demoTrusted == true or radarlib.isTrusted(db, p.name)
end
radarlib.trustedP = trustedP

function radarlib.trustedCount(db)
  local n = 0
  for _ in pairs(db.trusted) do n = n + 1 end
  return n
end

-- May `name` run admin commands (!trust, !untrust, !base set/remove, !esp)?
-- Returns true, or "bootstrap" (list empty and they wear goggles: add them),
-- or false + reason.
function radarlib.canAdmin(db, name, wearing)
  if radarlib.isTrusted(db, name) then return true end
  if radarlib.trustedCount(db) == 0 then
    if wearing then return "bootstrap" end
    return false, "Wear linked goggles to become the first trusted player."
  end
  return false, "Only trusted players can do that."
end

function radarlib.trust(db, name)
  local key = tostring(name):lower()
  if db.trusted[key] then return false, name .. " is already trusted." end
  db.trusted[key] = tostring(name)
  return true
end

-- Never removes the last trusted player.
function radarlib.untrust(db, name)
  local key = tostring(name):lower()
  if not db.trusted[key] then return false, name .. " is not trusted." end
  if radarlib.trustedCount(db) <= 1 then return false, "Can't remove the last trusted player." end
  db.trusted[key] = nil
  return true
end

function radarlib.trustedList(db)
  local list = {}
  for _, disp in pairs(db.trusted) do list[#list + 1] = disp end
  table.sort(list, function(a, b) return a:lower() < b:lower() end)
  return list
end

---------------------------------------------------------------------------
-- Panel: everyone inside a zone except the viewer
---------------------------------------------------------------------------

-- viewer: { name, x, y, z, yaw, dim } or nil; players: list of normalized players.
-- Returns { header = text, lines = { { text, untrusted = bool } }, count, strangers }.
function radarlib.panel(db, viewer, players, maxLines)
  maxLines = maxLines or 6
  local vkey = viewer and viewer.name:lower()
  local rows = {}
  for _, p in ipairs(players) do
    if p.name:lower() ~= vkey then
      local zone = radarlib.zoneOf(db.zones, p)
      if zone then
        local row = { p = p, zone = zone, untrusted = not trustedP(db, p) }
        if viewer and sameDim(viewer.dim, p.dim) then
          row.d = nav.dist(viewer.x, viewer.y, viewer.z, p.x, p.y, p.z)
          row.cue = nav.dirCue(viewer.yaw or 0, viewer.x, viewer.z, p.x, p.z)
        end
        rows[#rows + 1] = row
      end
    end
  end
  table.sort(rows, function(a, b)
    if a.untrusted ~= b.untrusted then return a.untrusted end
    if (a.d ~= nil) ~= (b.d ~= nil) then return a.d ~= nil end -- with a distance first
    if a.d and b.d and a.d ~= b.d then return a.d < b.d end
    return a.p.name:lower() < b.p.name:lower()
  end)
  local strangers = 0
  for _, r in ipairs(rows) do if r.untrusted then strangers = strangers + 1 end end
  local header
  if #rows == 0 then header = "Base: clear"
  else
    header = ("Base: %d player%s"):format(#rows, #rows == 1 and "" or "s")
    if strangers > 0 then header = header .. (", %d stranger%s"):format(strangers, strangers == 1 and "" or "s") end
  end
  local lines = {}
  for i, r in ipairs(rows) do
    if i > maxLines then break end
    local where = r.d and ("%dm %s"):format(math.floor(r.d + 0.5), r.cue) or ("@" .. r.zone.name)
    lines[#lines + 1] = { text = r.p.name .. "  " .. where, untrusted = r.untrusted }
  end
  if #rows > maxLines then
    lines[#lines + 1] = { text = "+" .. (#rows - maxLines) .. " more", untrusted = false }
  end
  return { header = header, lines = lines, count = #rows, strangers = strangers }
end

---------------------------------------------------------------------------
-- Intruder alerts
---------------------------------------------------------------------------

function radarlib.newAlertState() return { started = false, inside = {}, lastAlert = {} } end

-- Feed one detector snapshot. A player counts as entering when they are
-- inside a zone (distance <= r) and were not inside before; they only count as
-- having left once they are farther than r + hyst (so walking along the edge
-- doesn't flap). An alert for the same player is not repeated within cooldown
-- seconds. The first snapshot gives at most one "summary" event instead.
-- Returns a list of events: { kind = "enter", name, zone } / { kind = "summary", names = {...} }.
function radarlib.alertUpdate(st, db, players, now, hyst, cooldown)
  hyst, cooldown = hyst or 3, cooldown or 60
  local events, seen = {}, {}
  local summary = {}
  for _, p in ipairs(players) do
    local key = p.name:lower()
    seen[key] = true
    local was = st.inside[key]
    local zone
    if was then
      zone = radarlib.zoneOf(db.zones, p, hyst) -- still inside unless clearly out
    else
      zone = radarlib.zoneOf(db.zones, p)
    end
    st.inside[key] = zone and zone.name or nil
    if zone and not was and not trustedP(db, p) then
      if not st.started then
        summary[#summary + 1] = p.name
        st.lastAlert[key] = now
      elseif not st.lastAlert[key] or now - st.lastAlert[key] >= cooldown then
        st.lastAlert[key] = now
        events[#events + 1] = { kind = "enter", name = p.name, zone = zone.name }
      end
    end
  end
  for key in pairs(st.inside) do -- logged off: no longer inside
    if not seen[key] then st.inside[key] = nil end
  end
  if not st.started then
    st.started = true
    if #summary > 0 then
      table.sort(summary, function(a, b) return a:lower() < b:lower() end)
      events[#events + 1] = { kind = "summary", names = summary }
    end
  end
  return events
end

---------------------------------------------------------------------------
-- ESP targets
---------------------------------------------------------------------------

-- Players to draw for a viewer. Only works near a base: the viewer must be in
-- a zone or within nearEdge blocks of it; then players inside those zones, same
-- dimension, within range, never the viewer, nearest maxN.
-- Returns list of { p, d, trusted }  or  nil, reason.
function radarlib.espTargets(db, viewer, players, nearEdge, range, maxN)
  if not viewer then return nil, "no viewer" end
  local near = {}
  for _, z in ipairs(db.zones) do
    if sameDim(z.dim, viewer.dim) and hdist(z.x, z.z, viewer.x, viewer.z) <= z.r + (nearEdge or 20) then
      near[#near + 1] = z
    end
  end
  if #near == 0 then return nil, "not near a base" end
  local vkey = viewer.name:lower()
  local list = {}
  for _, p in ipairs(players) do
    if p.name:lower() ~= vkey and sameDim(viewer.dim, p.dim) and radarlib.zoneOf(near, p) then
      local d = nav.dist(viewer.x, viewer.y, viewer.z, p.x, p.y, p.z)
      if d <= (range or 100) then
        list[#list + 1] = { p = p, d = d, trusted = trustedP(db, p) }
      end
    end
  end
  table.sort(list, function(a, b) return a.d < b.d end)
  while #list > (maxN or 8) do table.remove(list) end
  return list
end

---------------------------------------------------------------------------
-- Demo mode: fake players, positions as a pure function of time
---------------------------------------------------------------------------
radarlib.DEMO = { speed = 2, inside = 12, outside = 11, stay = 20, period = 75, friend = 10 }
radarlib.DEMO_NAMES = { "DemoStranger", "DemoFriend", "DemoHidden" }

local function insideAny(zones, x, z, dim)
  return radarlib.zoneOf(zones, { name = "?", x = x, y = 0, z = z, dim = dim }) ~= nil
end

-- Set up a demo around the speaker (sx, sy, sz, dim) standing in `zone`.
-- DemoStranger walks along the line through the zone edge nearest the
-- speaker: from `outside` blocks outside to `inside` blocks inside and back.
-- Returns a demo table (fixed points + start time).
function radarlib.newDemo(zones, zone, sx, sy, sz, dim, now)
  local D = radarlib.DEMO
  local ux, uz = sx - zone.x, sz - zone.z
  local len = math.sqrt(ux * ux + uz * uz)
  if len < 0.5 then ux, uz, len = 1, 0, 1 end -- standing on the centre: use +x
  ux, uz = ux / len, uz / len
  local ex, ez = zone.x + ux * zone.r, zone.z + uz * zone.r -- nearest edge point
  local inside = math.min(D.inside, zone.r * 0.8)
  local demo = {
    start = now, y = sy, dim = dim, zone = zone.name,
    outX = ex + ux * D.outside, outZ = ez + uz * D.outside,
    inX = ex - ux * inside, inZ = ez - uz * inside,
  }
  -- friend: ~10 blocks from the speaker, inside the zone
  demo.friendX, demo.friendZ = sx, sz
  for i = 0, 7 do
    local a = i * math.pi / 4
    local fx, fz = sx + math.cos(a) * D.friend, sz + math.sin(a) * D.friend
    if radarlib.hdist(zone.x, zone.z, fx, fz) <= zone.r - 1 then demo.friendX, demo.friendZ = fx, fz; break end
  end
  -- hidden: outside every zone (same dimension), well past the stranger
  for k = 1, 200 do
    local hx, hz = zone.x + ux * (zone.r + 30 * k), zone.z + uz * (zone.r + 30 * k)
    if not insideAny(zones, hx, hz, dim) then demo.hiddenX, demo.hiddenZ = hx, hz; break end
  end
  demo.hiddenX = demo.hiddenX or (zone.x + 100000)
  demo.hiddenZ = demo.hiddenZ or zone.z
  return demo
end

-- 0..1 along the stranger's path (0 = outside point, 1 = inside point) at time t.
-- One period: walk in, stay inside, walk out, wait outside.
function radarlib.demoStrangerT(demo, t)
  local D = radarlib.DEMO
  local L = math.sqrt((demo.inX - demo.outX) ^ 2 + (demo.inZ - demo.outZ) ^ 2)
  local walk = L / D.speed
  local s = (t - demo.start) % D.period
  if s < walk then return s / walk end
  if s < walk + D.stay then return 1 end
  if s < 2 * walk + D.stay then return 1 - (s - walk - D.stay) / walk end
  return 0
end

-- The demo players at time t (same normalized form as detector players).
function radarlib.demoPlayers(demo, t)
  local f = radarlib.demoStrangerT(demo, t)
  return {
    { name = "DemoStranger", x = demo.outX + (demo.inX - demo.outX) * f, y = demo.y,
      z = demo.outZ + (demo.inZ - demo.outZ) * f, dim = demo.dim, yaw = 0, demo = true },
    { name = "DemoFriend", x = demo.friendX, y = demo.y, z = demo.friendZ, dim = demo.dim, yaw = 0,
      demo = true, demoTrusted = true },
    { name = "DemoHidden", x = demo.hiddenX, y = demo.y, z = demo.hiddenZ, dim = demo.dim, yaw = 0, demo = true },
  }
end

-- Real players plus demo players; a real player with a demo name wins.
function radarlib.mergeDemo(real, demoList)
  local out, have = {}, {}
  for _, p in ipairs(real) do out[#out + 1] = p; have[p.name:lower()] = true end
  for _, p in ipairs(demoList or {}) do
    if not have[p.name:lower()] then out[#out + 1] = p end
  end
  return out
end

-- Forget demo players in an alert state (when the demo is switched off/on).
function radarlib.clearDemoAlerts(st)
  for _, n in ipairs(radarlib.DEMO_NAMES) do
    st.inside[n:lower()] = nil
    st.lastAlert[n:lower()] = nil
  end
end

---------------------------------------------------------------------------
-- Save / load
---------------------------------------------------------------------------

function radarlib.new() return { zones = {}, trusted = {} } end

function radarlib.serialize(db)
  return textutils.serialize({ zones = db.zones, trusted = db.trusted })
end

-- Returns db  or  nil, error. Drops malformed zones / names.
function radarlib.deserialize(s)
  local t = textutils.unserialize(s or "")
  if type(t) ~= "table" then return nil, "not a radar database" end
  local db = radarlib.new()
  for _, z in ipairs(type(t.zones) == "table" and t.zones or {}) do
    if type(z) == "table" and type(z.name) == "string" and tonumber(z.x) and tonumber(z.z) and tonumber(z.r) then
      db.zones[#db.zones + 1] = { name = z.name, x = tonumber(z.x), y = tonumber(z.y) or 0, z = tonumber(z.z),
        r = tonumber(z.r), dim = radarlib.normDim(z.dim) }
    end
  end
  for k, v in pairs(type(t.trusted) == "table" and t.trusted or {}) do
    if type(k) == "string" and type(v) == "string" then db.trusted[k:lower()] = v end
  end
  return db
end

return radarlib
