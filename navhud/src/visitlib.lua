-- version: 1
-- visitlib: the visit log for NavHUD (pure logic, no peripheral calls).
--
-- Records when players enter and leave base zones. Hysteresis as for the
-- intruder alerts: a player enters a zone at distance <= r and only counts as
-- having left once farther than r + hyst (or when they go offline).
-- A zone seen for the first time (NavHUD start, new or moved zone) is taken
-- as it is: players already inside are not logged as entering.
--
-- Entry: { t = epoch seconds, name, zone, kind = "enter"/"leave", trusted = bool,
--          demo = true (demo players: shown, never saved), offline = true (left by logging off) }
-- visits.db holds the newest MAX real entries, oldest first.

local nav = require "navlib"
local visitlib = {}
visitlib.MAX = 200

local function hdist(ax, az, bx, bz)
  local dx, dz = bx - ax, bz - az
  return math.sqrt(dx * dx + dz * dz)
end

local function zoneKey(z)
  return ("%s|%s|%s|%s|%s"):format(z.name:lower(), z.x, z.z, z.r, tostring(z.dim))
end

function visitlib.newState() return { zones = {} } end

-- Feed one snapshot of players (normalized: name, x, z, dim, demo).
-- exclude: lower-case name that is tracked but never logged (the radar viewer).
-- Returns events { kind, name, zone, demo, offline }.
function visitlib.update(st, zones, players, hyst, exclude)
  hyst = hyst or 3
  local events, live = {}, {}
  for _, z in ipairs(zones) do
    local key = zoneKey(z)
    live[key] = true
    local zs = st.zones[key]
    local baseline = zs == nil
    if baseline then zs = { inside = {} }; st.zones[key] = zs end
    local seen = {}
    for _, p in ipairs(players) do
      local k = p.name:lower()
      seen[k] = true
      local was = zs.inside[k] ~= nil
      local inside = false
      if nav.sameDim(z.dim, p.dim) then
        local d = hdist(z.x, z.z, p.x, p.z)
        inside = d <= z.r or (was and d <= z.r + hyst)
      end
      if inside and not was then
        zs.inside[k] = p.name
        if not baseline and k ~= exclude then
          events[#events + 1] = { kind = "enter", name = p.name, zone = z.name, demo = p.demo or nil, p = p }
        end
      elseif was and not inside then
        zs.inside[k] = nil
        if k ~= exclude then events[#events + 1] = { kind = "leave", name = p.name, zone = z.name, demo = p.demo or nil, p = p } end
      end
    end
    for k, disp in pairs(zs.inside) do
      if not seen[k] then -- went offline while inside
        zs.inside[k] = nil
        if k ~= exclude then events[#events + 1] = { kind = "leave", name = disp, zone = z.name, offline = true } end
      end
    end
  end
  for key in pairs(st.zones) do if not live[key] then st.zones[key] = nil end end
  return events
end

-- Forget players without logging anything (demo switched off).
function visitlib.forget(st, names)
  for _, zs in pairs(st.zones) do
    for _, n in ipairs(names) do zs.inside[n:lower()] = nil end
  end
end

-- Append an entry (keeps the newest MAX). Returns it.
function visitlib.add(log, ev, t, trusted)
  local e = { t = t, name = ev.name, zone = ev.zone, kind = ev.kind, trusted = trusted and true or false,
    demo = ev.demo or nil, offline = ev.offline or nil }
  log[#log + 1] = e
  while #log > visitlib.MAX do table.remove(log, 1) end
  return e
end

-- "11-25 18:03 Bob (stranger) entered base"
function visitlib.format(e)
  local who = e.trusted and "trusted" or "stranger"
  if e.demo then who = who .. ", demo" end
  local what = e.kind == "enter" and "entered" or (e.offline and "logged off in" or "left")
  return ("%s %s (%s) %s %s"):format(os.date("%m-%d %H:%M", e.t), e.name, who, what, e.zone)
end

-- Newest first, optionally strangers only; at most n.
function visitlib.latest(log, n, strangersOnly)
  local out = {}
  for i = #log, 1, -1 do
    local e = log[i]
    if not strangersOnly or not e.trusted then out[#out + 1] = e end
    if #out >= n then break end
  end
  return out
end

function visitlib.serialize(log)
  local real = {}
  for _, e in ipairs(log) do
    if not e.demo then
      real[#real + 1] = { t = e.t, name = e.name, zone = e.zone, kind = e.kind, trusted = e.trusted, offline = e.offline }
    end
  end
  while #real > visitlib.MAX do table.remove(real, 1) end
  return textutils.serialize(real)
end

-- Returns log  or  nil, error. Drops malformed entries.
function visitlib.deserialize(s)
  local t = textutils.unserialize(s or "")
  if type(t) ~= "table" then return nil, "not a visit log" end
  local log = {}
  for _, e in ipairs(t) do
    if type(e) == "table" and type(e.t) == "number" and type(e.name) == "string" and type(e.zone) == "string"
      and (e.kind == "enter" or e.kind == "leave") then
      log[#log + 1] = { t = e.t, name = e.name, zone = e.zone, kind = e.kind, trusted = e.trusted == true,
        offline = e.offline == true or nil }
    end
  end
  while #log > visitlib.MAX do table.remove(log, 1) end
  return log
end

return visitlib
