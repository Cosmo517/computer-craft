-- version: 1
-- sitelib: sites for NavHUD (pure logic, no peripheral calls).
--
-- A site is a radar base zone ({ name, x, z, r, dim }, see radarlib). A node
-- belongs to the zone that contains it (horizontal distance <= r, same
-- dimension when both are known); if several do, the one with the nearest
-- centre; otherwise it is unassigned. Nothing about sites is stored in the
-- graph: it is worked out from the zones every time, so adding, moving or
-- removing a zone never changes or loses a name. Destination names are unique
-- per site; when a name exists in several sites, the caller's current site
-- wins, and anything still ambiguous is answered with a list of choices.
--
-- Site keys: the lower-case zone name, or "" for unassigned nodes.

local nav = require "navlib"
local sitelib = {}

local function hdist(ax, az, bx, bz)
  local dx, dz = bx - ax, bz - az
  return math.sqrt(dx * dx + dz * dz)
end

-- The zone containing a point (nearest centre if several), or nil.
function sitelib.zoneAt(zones, x, z, dim)
  local best, bestD = nil, math.huge
  for _, zn in ipairs(zones or {}) do
    if nav.sameDim(zn.dim, dim) then
      local d = hdist(zn.x, zn.z, x, z)
      if d <= zn.r and d < bestD then best, bestD = zn, d end
    end
  end
  return best
end

function sitelib.key(zone) return zone and zone.name:lower() or "" end

-- Zone a node belongs to, or nil.
function sitelib.zoneOfNode(g, zones, id)
  local n = g.nodes[id]
  return n and sitelib.zoneAt(zones, n.x, n.z, n.dim)
end

-- siteOf[id] = zone name for every assigned node.
function sitelib.assign(g, zones)
  local siteOf = {}
  if not zones or #zones == 0 then return siteOf end
  for id, n in pairs(g.nodes) do
    local zn = sitelib.zoneAt(zones, n.x, n.z, n.dim)
    if zn then siteOf[id] = zn.name end
  end
  return siteOf
end

-- Every destination: list of { id, name, site (zone name or nil), key (site key) },
-- sorted by site, then name, then id.
function sitelib.entries(g, zones, siteOf)
  siteOf = siteOf or sitelib.assign(g, zones)
  local list = {}
  for id, n in pairs(g.nodes) do
    for _, nm in ipairs(n.names) do
      local st = siteOf[id]
      list[#list + 1] = { id = id, name = nm, site = st, key = st and st:lower() or "" }
    end
  end
  table.sort(list, function(a, b)
    if a.key ~= b.key then
      if a.key == "" or b.key == "" then return b.key == "" end -- unassigned last
      return a.key < b.key
    end
    if a.name:lower() ~= b.name:lower() then return a.name:lower() < b.name:lower() end
    return a.id < b.id
  end)
  return list
end

-- How to name an entry so it can be typed back: "site:name" in a site,
-- "name" if unassigned, "#id:name" if that would still be ambiguous.
function sitelib.label(e, all)
  local base = e.site and (e.site .. ":" .. e.name) or e.name
  for _, o in ipairs(all or {}) do
    if o ~= e and o.key == e.key and o.name:lower() == e.name:lower() then return "#" .. e.id .. ":" .. e.name end
  end
  return base
end

-- Pick from matching entries: one -> it; several -> the one in the current
-- site (hereKey) if exactly one is; else ambiguous.
local function choose(list, hereKey)
  if #list == 1 then return list[1] end
  if #list == 0 then return nil, "none" end
  local here = {}
  for _, e in ipairs(list) do if e.key == hereKey then here[#here + 1] = e end end
  if #here == 1 then return here[1] end
  return nil, "ambiguous", list
end

-- Exact (case-insensitive) matches, else prefix matches, then choose().
local function pick(pool, query, hereKey)
  local key = nav.nameKey(query)
  if key == "" then return nil, "none" end
  local exact, prefix = {}, {}
  for _, e in ipairs(pool) do
    local n = e.name:lower()
    if n == key then exact[#exact + 1] = e
    elseif n:sub(1, #key) == key then prefix[#prefix + 1] = e end
  end
  if #exact > 0 then return choose(exact, hereKey) end
  return choose(prefix, hereKey)
end

-- Find the destination a player means.
--   query   "storage", "stor", "north:storage", "#12:storage" or "#12"
--   hereKey the player's current site key (nil = unknown)
-- Returns entry  or  nil, reason, choices:
--   "none", "ambiguous" (choices = matching entries), "nosite" (unknown site
--   before the colon), "nonode" (#id that doesn't exist).
function sitelib.resolve(g, zones, query, hereKey, all)
  all = all or sitelib.entries(g, zones)
  query = nav.cleanName(query)
  local id = query:match("^#(%d+)$")
  if id then
    id = tonumber(id)
    local n = g.nodes[id]
    if not n then return nil, "nonode" end
    for _, e in ipairs(all) do if e.id == id then return e end end
    local zn = sitelib.zoneOfNode(g, zones, id)
    return { id = id, name = "#" .. id, site = zn and zn.name, key = sitelib.key(zn) }
  end
  -- the whole query as a name first (names made before sites may contain ':')
  local hit, why, choices = pick(all, query, hereKey)
  local qual, rest = query:match("^([^:]+):(.+)$")
  if not qual then return hit, why, choices end
  if (hit and hit.name:lower() == query:lower()) or
    (why == "ambiguous" and choices[1].name:lower() == query:lower()) then
    return hit, why, choices
  end
  qual, rest = nav.cleanName(qual), nav.cleanName(rest)
  local pool, qwhy = {}, nil
  local nid = qual:match("^#(%d+)$")
  if nid then
    nid = tonumber(nid)
    if not g.nodes[nid] then qwhy = "nonode" end
    for _, e in ipairs(all) do if e.id == nid then pool[#pool + 1] = e end end
  else
    local names = {}
    for _, zn in ipairs(zones or {}) do names[#names + 1] = zn.name end
    local site = nav.matchName(names, qual)
    if not site then qwhy = "nosite" end
    for _, e in ipairs(all) do if site and e.key == site:lower() then pool[#pool + 1] = e end end
  end
  if not qwhy then
    local q, w2, ch2 = pick(pool, rest, nil)
    if q or w2 == "ambiguous" then return q, w2, ch2 end
    qwhy = w2
  end
  if hit or why == "ambiguous" then return hit, why, choices end -- e.g. a prefix of an old 'a:b' name
  return nil, qwhy
end

-- Is `name` free in the site with key siteKey? Returns true, or false + the
-- node id that has it there. exceptId is ignored (the node being named).
function sitelib.nameFree(g, zones, name, siteKey, exceptId)
  for _, id in ipairs(nav.nodesNamed(g, name)) do
    if id ~= exceptId and sitelib.key(sitelib.zoneOfNode(g, zones, id)) == siteKey then return false, id end
  end
  return true
end

-- Names used more than once within one site: list of labels like "base:storage".
function sitelib.duplicates(all)
  local seen, dups, done = {}, {}, {}
  for _, e in ipairs(all) do
    local k = e.key .. "\0" .. e.name:lower()
    if seen[k] and not done[k] then
      done[k] = true
      dups[#dups + 1] = e.site and (e.site .. ":" .. e.name) or e.name
    end
    seen[k] = true
  end
  return dups
end

-- "!nav list" text. Without zones: "a, b, c" (as before sites existed).
-- With zones: "base: a, b; north: c; no site: d".
function sitelib.listText(all, haveZones)
  if not haveZones then
    local t = {}
    for _, e in ipairs(all) do t[#t + 1] = e.name end
    table.sort(t, function(a, b)
      if a:lower() ~= b:lower() then return a:lower() < b:lower() end
      return a < b
    end)
    return table.concat(t, ", ")
  end
  local groups, order = {}, {}
  for _, e in ipairs(all) do
    local g = e.site or "no site"
    if not groups[g] then groups[g] = {}; order[#order + 1] = g end
    groups[g][#groups[g] + 1] = e.name
  end
  local parts = {}
  for _, g in ipairs(order) do parts[#parts + 1] = g .. ": " .. table.concat(groups[g], ", ") end
  return table.concat(parts, "; ")
end

return sitelib
