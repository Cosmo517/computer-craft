-- version: 1
-- navlib: pure navigation logic for NavHUD (no peripheral calls).
--
-- Graph layout (this is also exactly what is saved to nav.db):
--   g.nodes[id] = { x = .., y = .., z = .., names = { "Storage", ... }, nbr = { [otherId] = true, ... },
--                   dim = "overworld" (optional: the dimension, when the detector knew it) }
--   g.nextId    = next free node id
--   g.version   = bumped on every change (lets the renderer know when to rebuild)
-- Edges are undirected (stored on both ends); weight = 3D distance between the nodes.
-- Positions: x/z are block centres (n + 0.5); y is the height the player stood
-- at (feet y = collision top of the floor), rounded to 1/8 block so slabs,
-- snow layers and carpets keep their real height. Graphs saved before this
-- used whole-number y; those load and work unchanged.

local navlib = {}

-- Words that are commands and therefore can't be destination names.
-- ("remove" is here because "!dest remove <name>" would make it ambiguous.)
navlib.RESERVED = { record = true, stop = true, off = true, list = true, help = true,
  status = true, edit = true, remove = true, check = true, player = true }

navlib.MAX_NAME_LEN = 24

---------------------------------------------------------------------------
-- Basic geometry
---------------------------------------------------------------------------

function navlib.dist(ax, ay, az, bx, by, bz)
  local dx, dy, dz = bx - ax, by - ay, bz - az
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function ndist(a, b) return navlib.dist(a.x, a.y, a.z, b.x, b.y, b.z) end
navlib.nodeDist = ndist

-- Dimensions: nil means "unknown" and matches any dimension.
local function sameDim(a, b) return a == nil or b == nil or a == b end
navlib.sameDim = sameDim

-- "minecraft:the_nether" -> "the_nether"; nil / "" -> nil.
function navlib.normDim(d)
  if type(d) ~= "string" or d == "" then return nil end
  return (d:lower():gsub("^minecraft:", ""))
end

-- Feet height rounded to the nearest 1/8 block (63.4999999 -> 63.5, 63.13 -> 63.125).
function navlib.snapY(y)
  return math.floor(y * 8 + 0.5) / 8
end

-- Snap a player's feet position to a node position.
function navlib.snap(x, y, z)
  return math.floor(x) + 0.5, navlib.snapY(y), math.floor(z) + 0.5
end

---------------------------------------------------------------------------
-- Graph basics
---------------------------------------------------------------------------

function navlib.new()
  return { nodes = {}, nextId = 1, version = 0 }
end

local function changed(g) g.version = (g.version or 0) + 1 end

function navlib.count(g)
  local n, e, d = 0, 0, 0
  for _, node in pairs(g.nodes) do
    n = n + 1
    d = d + #node.names
    for _ in pairs(node.nbr) do e = e + 1 end
  end
  return n, e / 2, d
end

-- Nearest node to a point within maxDist (nil = unlimited). excludeId is skipped.
-- dim (optional): nodes known to be in another dimension are skipped.
-- Returns id, distance (or nil).
function navlib.nearest(g, x, y, z, maxDist, excludeId, dim)
  local bestId, bestD = nil, math.huge
  for id, node in pairs(g.nodes) do
    if id ~= excludeId and sameDim(node.dim, dim) then
      local d = navlib.dist(x, y, z, node.x, node.y, node.z)
      if d < bestD then bestId, bestD = id, d end
    end
  end
  if bestId and (maxDist == nil or bestD <= maxDist) then return bestId, bestD end
  return nil
end

-- Add a node at a (raw, unsnapped) position. If a node already exists within
-- mergeRadius of the snapped position (and in the same dimension), that node
-- is reused instead. dim (optional) is stored on a new node.
-- Returns id, merged(bool).
function navlib.addNode(g, x, y, z, mergeRadius, dim)
  local sx, sy, sz = navlib.snap(x, y, z)
  local existing = navlib.nearest(g, sx, sy, sz, mergeRadius or 0, nil, dim)
  if existing then return existing, true end
  local id = g.nextId
  g.nextId = id + 1
  g.nodes[id] = { x = sx, y = sy, z = sz, names = {}, nbr = {}, dim = dim }
  changed(g)
  return id, false
end

-- Link two nodes. Returns true if a new edge was made.
function navlib.link(g, a, b)
  local na, nb = g.nodes[a], g.nodes[b]
  if not na or not nb or a == b or na.nbr[b] then return false end
  na.nbr[b] = true
  nb.nbr[a] = true
  changed(g)
  return true
end

-- Remove the edge between two nodes. Returns true if there was one.
function navlib.unlink(g, a, b)
  local na, nb = g.nodes[a], g.nodes[b]
  if not na or not nb or not na.nbr[b] then return false end
  na.nbr[b] = nil
  nb.nbr[a] = nil
  changed(g)
  return true
end

-- Add (or merge) a node and link it to prevId (if given, different, and not
-- known to be in another dimension, e.g. after walking through a portal).
-- Returns id, merged.
function navlib.placeNode(g, x, y, z, prevId, mergeRadius, dim)
  local id, merged = navlib.addNode(g, x, y, z, mergeRadius, dim)
  local prev = prevId and g.nodes[prevId]
  if prev and prevId ~= id and sameDim(prev.dim, g.nodes[id].dim) then navlib.link(g, prevId, id) end
  return id, merged
end

function navlib.neighbours(g, id)
  local list = {}
  for other in pairs(g.nodes[id].nbr) do list[#list + 1] = other end
  table.sort(list)
  return list
end

-- Remove a node. If it had exactly two neighbours they are joined, so a
-- corridor stays connected. Returns true, joined(bool) or false if no such node.
function navlib.removeNode(g, id)
  local node = g.nodes[id]
  if not node then return false end
  local nb = navlib.neighbours(g, id)
  for _, other in ipairs(nb) do g.nodes[other].nbr[id] = nil end
  g.nodes[id] = nil
  local joined = false
  if #nb == 2 then joined = navlib.link(g, nb[1], nb[2]) end
  changed(g)
  return true, joined
end

---------------------------------------------------------------------------
-- Names (destinations). Matching is case-insensitive; display case is kept.
---------------------------------------------------------------------------

-- Trim and collapse whitespace. Returns the display form.
function navlib.cleanName(s)
  s = tostring(s or ""):gsub("%s+", " ")
  return (s:gsub("^ ", ""):gsub(" $", ""))
end

function navlib.nameKey(s) return navlib.cleanName(s):lower() end

-- Returns true, or false + reason.
function navlib.validName(s)
  local clean = navlib.cleanName(s)
  if clean == "" then return false, "Name is empty." end
  if #clean > navlib.MAX_NAME_LEN then return false, "Name is too long (max " .. navlib.MAX_NAME_LEN .. ")." end
  if clean:find(":", 1, true) or clean:sub(1, 1) == "#" then
    return false, "Names can't contain ':' or start with '#' (used for site:name and #id)."
  end
  if navlib.RESERVED[clean:lower()] then return false, "'" .. clean .. "' is a reserved word." end
  return true
end

-- Exact (case-insensitive) lookup. Returns id, displayName.
function navlib.findExact(g, name)
  local key = navlib.nameKey(name)
  for id, node in pairs(g.nodes) do
    for _, n in ipairs(node.names) do
      if n:lower() == key then return id, n end
    end
  end
  return nil
end

-- Exact match first, then a unique prefix match ("stor" -> "Storage").
-- Returns id, displayName  or  nil, reason ("none" / "ambiguous").
function navlib.findDest(g, name)
  local id, disp = navlib.findExact(g, name)
  if id then return id, disp end
  local key = navlib.nameKey(name)
  if key == "" then return nil, "none" end
  local hitId, hitName, hits = nil, nil, 0
  for nid, node in pairs(g.nodes) do
    for _, n in ipairs(node.names) do
      if n:lower():sub(1, #key) == key then
        hits = hits + 1
        hitId, hitName = nid, n
      end
    end
  end
  if hits == 1 then return hitId, hitName end
  return nil, hits == 0 and "none" or "ambiguous"
end

-- Nodes that have a name (case-insensitive), sorted.
function navlib.nodesNamed(g, name)
  local key, list = navlib.nameKey(name), {}
  for id, node in pairs(g.nodes) do
    for _, n in ipairs(node.names) do
      if n:lower() == key then list[#list + 1] = id; break end
    end
  end
  table.sort(list)
  return list
end

-- Display form of `name` on node id, or nil if the node doesn't have it.
function navlib.hasName(g, id, name)
  local node, key = g.nodes[id], navlib.nameKey(name)
  if not node then return nil end
  for _, n in ipairs(node.names) do if n:lower() == key then return n end end
  return nil
end

-- Add a name to a node. Names must be unique within a scope: sameScope(a, b)
-- says whether nodes a and b share one (default: the whole graph).
-- Returns true, or false + reason.
function navlib.addName(g, id, name, sameScope)
  local ok, why = navlib.validName(name)
  if not ok then return false, why end
  local clean = navlib.cleanName(name)
  if navlib.hasName(g, id, clean) then return false, "Node " .. id .. " already has that name." end
  local other
  for _, o in ipairs(navlib.nodesNamed(g, clean)) do
    if not sameScope or sameScope(id, o) then other = o; break end
  end
  if other then return false, "'" .. clean .. "' is already used at node " .. other .. "." end
  table.insert(g.nodes[id].names, clean)
  changed(g)
  return true
end

-- Remove a name from one node. Returns true if it had it.
function navlib.removeNameAt(g, id, name)
  local node, key = g.nodes[id], navlib.nameKey(name)
  if not node then return false end
  for i, n in ipairs(node.names) do
    if n:lower() == key then
      table.remove(node.names, i)
      changed(g)
      return true
    end
  end
  return false
end

-- Remove a name wherever it is (the first node that has it). Returns the node id, or nil.
function navlib.removeName(g, name)
  local key = navlib.nameKey(name)
  for id, node in pairs(g.nodes) do
    for i, n in ipairs(node.names) do
      if n:lower() == key then
        table.remove(node.names, i)
        changed(g)
        return id
      end
    end
  end
  return nil
end

-- Sorted list of all destination display names.
function navlib.listDests(g)
  local list = {}
  for _, node in pairs(g.nodes) do
    for _, n in ipairs(node.names) do list[#list + 1] = n end
  end
  table.sort(list, function(a, b) return a:lower() < b:lower() end)
  return list
end

---------------------------------------------------------------------------
-- Routing
---------------------------------------------------------------------------

-- Plain O(V^2) Dijkstra: fine for graphs of a few thousand nodes.
-- Returns path (list of ids, start..goal), total length  or nil if unreachable.
function navlib.dijkstra(g, start, goal)
  if not g.nodes[start] or not g.nodes[goal] then return nil end
  local dist, prev, done = { [start] = 0 }, {}, {}
  while true do
    local u, best = nil, math.huge
    for id, d in pairs(dist) do
      if not done[id] and d < best then u, best = id, d end
    end
    if not u then return nil end
    if u == goal then break end
    done[u] = true
    local nu = g.nodes[u]
    for v in pairs(nu.nbr) do
      if not done[v] and g.nodes[v] then
        local nd = best + ndist(nu, g.nodes[v])
        if dist[v] == nil or nd < dist[v] then
          dist[v] = nd
          prev[v] = u
        end
      end
    end
  end
  local path, cur = {}, goal
  while cur do
    table.insert(path, 1, cur)
    cur = prev[cur]
  end
  return path, dist[goal]
end

-- Single-source Dijkstra from the goal (edges are undirected, so this gives
-- every node's route length TO the goal). Returns
--   dist[id]    = route length from id to goal (missing = unreachable)
--   nextHop[id] = neighbour to step to from id towards the goal
function navlib.distancesTo(g, goal)
  local dist, nextHop, done = {}, {}, {}
  if not g.nodes[goal] then return dist, nextHop end
  dist[goal] = 0
  while true do
    local u, best = nil, math.huge
    for id, d in pairs(dist) do
      if not done[id] and d < best then u, best = id, d end
    end
    if not u then break end
    done[u] = true
    local nu = g.nodes[u]
    for v in pairs(nu.nbr) do
      if not done[v] and g.nodes[v] then
        local nd = best + ndist(nu, g.nodes[v])
        if dist[v] == nil or nd < dist[v] then
          dist[v] = nd
          nextHop[v] = u
        end
      end
    end
  end
  return dist, nextHop
end

-- Path start..goal by following nextHop.
function navlib.pathFrom(nextHop, start, goal)
  local path, cur = { start }, start
  while cur ~= goal do
    cur = nextHop[cur]
    if not cur then return nil end
    path[#path + 1] = cur
  end
  return path
end

-- How far the player has to go to reach candidate start nodes:
--   * the maxCand nearest nodes within (nearest distance + window): straight line;
--   * both ends of any link the player stands beside (within edgeWidth sideways,
--     between its ends): sideways distance + distance along the link to that end.
-- Returns approach[id] = distance, nearestId, nearestDist.
-- dim (optional): only nodes that may be in the player's dimension count.
function navlib.startCandidates(g, px, py, pz, window, maxCand, edgeWidth, dim)
  local all = {}
  for id, n in pairs(g.nodes) do
    if sameDim(n.dim, dim) then all[#all + 1] = { id = id, d = navlib.dist(px, py, pz, n.x, n.y, n.z) } end
  end
  if #all == 0 then return {}, nil, nil end
  table.sort(all, function(a, b) return a.d < b.d end)
  local approach = {}
  local limit = all[1].d + window
  for i = 1, math.min(maxCand, #all) do
    if all[i].d > limit then break end
    approach[all[i].id] = all[i].d
  end
  for a, na in pairs(g.nodes) do
    for b in pairs(na.nbr) do
      local nb = g.nodes[b]
      if a < b and nb and sameDim(na.dim, dim) and sameDim(nb.dim, dim) then
        local ex, ey, ez = nb.x - na.x, nb.y - na.y, nb.z - na.z
        local len2 = ex * ex + ey * ey + ez * ez
        if len2 > 0 then
          local t = ((px - na.x) * ex + (py - na.y) * ey + (pz - na.z) * ez) / len2
          if t >= 0 and t <= 1 then
            local side = navlib.dist(px, py, pz, na.x + ex * t, na.y + ey * t, na.z + ez * t)
            if side <= edgeWidth then
              local len = math.sqrt(len2)
              local toA, toB = side + t * len, side + (1 - t) * len
              if approach[a] == nil or toA < approach[a] then approach[a] = toA end
              if approach[b] == nil or toB < approach[b] then approach[b] = toB end
            end
          end
        end
      end
    end
  end
  return approach, all[1].id, all[1].d
end

-- Plan a route from the player to goal. The start node minimises
-- approach distance + route length to goal. Ties go to the closer node. If
-- prevStart (the start used last tick) is still a reachable candidate and is no more than
-- opts.hysteresis worse than the best, it is kept, so the route doesn't flip
-- between two near-equal choices.
-- opts: window, maxCand, edgeWidth, hysteresis, prevStart, dim (the player's).
-- Returns { path, start, cost, nearestDist }  or  nil, reason ("gone" / "empty" / "noroute").
function navlib.planRoute(g, px, py, pz, goal, opts)
  opts = opts or {}
  if not g.nodes[goal] then return nil, "gone" end
  local approach, nearestId, nearestDist = navlib.startCandidates(g, px, py, pz,
    opts.window or 10, opts.maxCand or 8, opts.edgeWidth or 3, opts.dim)
  if not nearestId then return nil, "empty" end
  local dist, nextHop = navlib.distancesTo(g, goal)
  local best, bestCost, bestApp = nil, math.huge, math.huge
  for id, app in pairs(approach) do
    if dist[id] then
      local cost = app + dist[id]
      if cost < bestCost - 1e-6 or (math.abs(cost - bestCost) <= 1e-6 and app < bestApp) then
        best, bestCost, bestApp = id, cost, app
      end
    end
  end
  if not best then return nil, "noroute" end
  local prev = opts.prevStart
  -- prev is only kept while it is still a candidate (near the player)
  if prev and prev ~= best and approach[prev] and dist[prev] then
    local cost = approach[prev] + dist[prev]
    if cost <= bestCost + (opts.hysteresis or 3) then best, bestCost = prev, cost end
  end
  return { path = navlib.pathFrom(nextHop, best, goal), start = best, cost = bestCost,
    nearestDist = nearestDist }
end

-- Turn a node path into a polyline that starts at the player's feet (floor y).
-- If the player is already past the first node, heading along the first edge,
-- that node is skipped so the line doesn't double back.
-- skipWidth: max sideways distance from the first edge to allow skipping.
-- Returns a list of points { x, y, z } (y = standing height, no lift).
function navlib.routePolyline(g, path, px, py, pz, skipWidth)
  local fx, fy, fz = px, navlib.snapY(py), pz
  local pts = { { x = fx, y = fy, z = fz } }
  local first = 1
  if #path >= 2 then
    local a, b = g.nodes[path[1]], g.nodes[path[2]]
    local ex, ey, ez = b.x - a.x, b.y - a.y, b.z - a.z
    local len2 = ex * ex + ey * ey + ez * ez
    if len2 > 0 then
      local t = ((fx - a.x) * ex + (fy - a.y) * ey + (fz - a.z) * ez) / len2
      if t > 0 and t < 1 then
        local cx, cy, cz = a.x + ex * t, a.y + ey * t, a.z + ez * t
        if navlib.dist(fx, fy, fz, cx, cy, cz) <= (skipWidth or 2) then first = 2 end
      end
    end
  end
  for i = first, #path do
    local n = g.nodes[path[i]]
    pts[#pts + 1] = { x = n.x, y = n.y, z = n.z }
  end
  return pts
end

function navlib.polylineLength(pts)
  local total = 0
  for i = 2, #pts do
    local a, b = pts[i - 1], pts[i]
    total = total + navlib.dist(a.x, a.y, a.z, b.x, b.y, b.z)
  end
  return total
end

-- Point at distance d along the polyline (clamped to its end). Returns x, y, z.
function navlib.pointAlong(pts, d)
  for i = 2, #pts do
    local a, b = pts[i - 1], pts[i]
    local len = navlib.dist(a.x, a.y, a.z, b.x, b.y, b.z)
    if d <= len and len > 0 then
      local t = d / len
      return a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t, a.z + (b.z - a.z) * t
    end
    d = d - len
  end
  local last = pts[#pts]
  return last.x, last.y, last.z
end

-- Cut the polyline to its first maxLen blocks and split it into pieces no
-- longer than step, each with an alpha fading linearly from aStart (at the
-- player) to aEnd (at maxLen). Returns a list of
-- { ax, ay, az, bx, by, bz, alpha, d0 } (standing-height y, no lift; d0 = distance
-- along the polyline where the piece starts). Pieces never span a polyline vertex.
function navlib.trimRoute(pts, maxLen, step, aStart, aEnd)
  local segs, travelled = {}, 0
  for i = 2, #pts do
    if travelled >= maxLen then break end
    local a, b = pts[i - 1], pts[i]
    local len = navlib.dist(a.x, a.y, a.z, b.x, b.y, b.z)
    if len > 0 then
      local useLen = math.min(len, maxLen - travelled)
      local pieces = math.max(1, math.ceil(useLen / step - 1e-9))
      for k = 0, pieces - 1 do
        local t0 = (useLen * k / pieces) / len
        local t1 = (useLen * (k + 1) / pieces) / len
        local d0 = travelled + useLen * k / pieces
        local alpha = math.floor(aStart + (aEnd - aStart) * (d0 / maxLen) + 0.5)
        segs[#segs + 1] = {
          a.x + (b.x - a.x) * t0, a.y + (b.y - a.y) * t0, a.z + (b.z - a.z) * t0,
          a.x + (b.x - a.x) * t1, a.y + (b.y - a.y) * t1, a.z + (b.z - a.z) * t1,
          alpha, d0 }
      end
      travelled = travelled + useLen
    end
  end
  return segs
end

---------------------------------------------------------------------------
-- Routing to a point that is not a node (a player)
---------------------------------------------------------------------------

-- Ids of every node connected to any key of `starts` (a set or map of ids).
function navlib.reachableFrom(g, starts)
  local seen, stack = {}, {}
  for id in pairs(starts) do
    if g.nodes[id] and not seen[id] then seen[id] = true; stack[#stack + 1] = id end
  end
  while #stack > 0 do
    local u = table.remove(stack)
    for v in pairs(g.nodes[u].nbr) do
      if g.nodes[v] and not seen[v] then seen[v] = true; stack[#stack + 1] = v end
    end
  end
  return seen
end

-- Plan from the player (px, py, pz) to a target point (tx, ty, tz): over the
-- graph to the node nearest the target among the nodes the player can reach,
-- then a straight final leg to the target.
-- opts: as planRoute, plus targetRange (the chosen node must be this close to
-- the target, default 15) and targetDim (the target's dimension).
-- Returns { pts, legFrom, remaining, start, goal, nearestDist }  (legFrom =
-- distance along pts where the final leg starts)  or  nil, reason:
--   "empty" (no graph) / "far" (target far from every reachable node).
function navlib.planToPoint(g, px, py, pz, tx, ty, tz, opts)
  opts = opts or {}
  local approach, nearestId, nearestDist = navlib.startCandidates(g, px, py, pz,
    opts.window or 10, opts.maxCand or 8, opts.edgeWidth or 3, opts.dim)
  if not nearestId then return nil, "empty" end
  local straight = navlib.dist(px, py, pz, tx, ty, tz)
  if straight <= nearestDist then
    -- the target is closer than the graph: walk straight at it
    local pts = { { x = px, y = navlib.snapY(py), z = pz }, { x = tx, y = navlib.snapY(ty), z = tz } }
    return { pts = pts, legFrom = 0, remaining = navlib.polylineLength(pts), nearestDist = nearestDist }
  end
  local reach = navlib.reachableFrom(g, approach)
  local goal, gd = nil, math.huge
  for id in pairs(reach) do
    local n = g.nodes[id]
    local d = navlib.dist(tx, ty, tz, n.x, n.y, n.z)
    if d < gd and sameDim(n.dim, opts.targetDim) then goal, gd = id, d end
  end
  if not goal or gd > (opts.targetRange or 15) then return nil, "far" end
  local plan = navlib.planRoute(g, px, py, pz, goal, opts)
  if not plan then return nil, "far" end
  local target = { x = tx, y = navlib.snapY(ty), z = tz }
  local pts
  if #plan.path == 1 then
    -- next to the only node on the way: walk straight at the target
    pts = { { x = px, y = navlib.snapY(py), z = pz } }
  else
    pts = navlib.routePolyline(g, plan.path, px, py, pz, opts.skipWidth)
  end
  local legFrom = navlib.polylineLength(pts)
  pts[#pts + 1] = target
  return { pts = pts, legFrom = legFrom, remaining = navlib.polylineLength(pts), start = plan.start,
    goal = goal, nearestDist = plan.nearestDist }
end

-- Exact (case-insensitive) or unique-prefix match of `query` against a list of
-- names. Returns name  or  nil, "none" / "ambiguous", matches.
function navlib.matchName(names, query)
  local key = navlib.nameKey(query)
  if key == "" then return nil, "none", {} end
  local hits = {}
  for _, n in ipairs(names) do
    if n:lower() == key then return n end
    if n:lower():sub(1, #key) == key then hits[#hits + 1] = n end
  end
  if #hits == 1 then return hits[1] end
  table.sort(hits, function(a, b) return a:lower() < b:lower() end)
  return nil, #hits == 0 and "none" or "ambiguous", hits
end

---------------------------------------------------------------------------
-- Direction cue
-- Minecraft yaw: 0 = south (+z), 90 = west (-x), 180 = north (-z), 270 = east (+x).
-- Facing yaw, the look vector is (-sin(yaw), cos(yaw)), and turning right
-- increases yaw (facing south, your right hand points west = yaw 90).
---------------------------------------------------------------------------

-- Yaw (0..360) of the horizontal direction (dx, dz).
function navlib.bearing(dx, dz)
  local atan2 = math.atan2 or math.atan -- (Lua 5.1 / Cobalt has atan2)
  return math.deg(atan2(-dx, dz)) % 360
end

-- Signed angle (-180..180] from yaw to bearing; positive = target is to the right.
function navlib.relAngle(yaw, bearing)
  local r = (bearing - yaw) % 360
  if r > 180 then r = r - 360 end
  return r
end

-- ASCII arrow for a relative angle.
function navlib.cueForAngle(rel)
  local a = math.abs(rel)
  if a <= 25 then return "^" end
  if a <= 70 then return rel > 0 and ">" or "<" end
  if a <= 135 then return rel > 0 and ">>" or "<<" end
  return "v"
end

-- Cue for a player at (px, pz) facing yaw, heading to (tx, tz).
-- Returns arrow, relative angle.
function navlib.dirCue(yaw, px, pz, tx, tz)
  local dx, dz = tx - px, tz - pz
  if dx * dx + dz * dz < 0.01 then return "^", 0 end -- standing on it
  local rel = navlib.relAngle(yaw % 360, navlib.bearing(dx, dz))
  return navlib.cueForAngle(rel), rel
end

---------------------------------------------------------------------------
-- Graph health (!nav check)
---------------------------------------------------------------------------

-- Connected pieces of the graph. Returns
--   comps     = list of { nodes = {ids, sorted}, dests = {names, sorted} }, biggest first
--   compOf[id] = index into comps
-- label(id, name) (optional) gives the text used for a destination in dests.
function navlib.components(g, label)
  local seen, comps = {}, {}
  local ids = {}
  for id in pairs(g.nodes) do ids[#ids + 1] = id end
  table.sort(ids)
  for _, start in ipairs(ids) do
    if not seen[start] then
      local comp, stack = { nodes = {}, dests = {} }, { start }
      seen[start] = true
      while #stack > 0 do
        local u = table.remove(stack)
        comp.nodes[#comp.nodes + 1] = u
        for _, nm in ipairs(g.nodes[u].names) do comp.dests[#comp.dests + 1] = label and label(u, nm) or nm end
        for v in pairs(g.nodes[u].nbr) do
          if g.nodes[v] and not seen[v] then seen[v] = true; stack[#stack + 1] = v end
        end
      end
      table.sort(comp.nodes)
      table.sort(comp.dests, function(a, b) return a:lower() < b:lower() end)
      comps[#comps + 1] = comp
    end
  end
  table.sort(comps, function(a, b)
    if #a.nodes ~= #b.nodes then return #a.nodes > #b.nodes end
    return a.nodes[1] < b.nodes[1]
  end)
  local compOf = {}
  for i, c in ipairs(comps) do for _, id in ipairs(c.nodes) do compOf[id] = i end end
  return comps, compOf
end

-- Health report. px/py/pz (optional) is the player's position, used for
-- "unreachable from where you are". opts (optional): dim = the player's
-- dimension, label(id, name) = destination text, siteOf[id] = site name
-- (pieces list the sites they touch). Returns {
--   comps, compOf,
--   isolated    = {ids with no links},
--   nearest     = player's nearest node id (or nil),
--   unreachable = {destination names not connected to nearest} (nil without a position),
--   suggestions = {{ a, b, d }} : unlinked node pairs in different pieces within
--                 linkRange, the closest pair per pair of pieces, closest first,
--                 at most maxSuggest }
function navlib.checkReport(g, px, py, pz, linkRange, maxSuggest, opts)
  linkRange, maxSuggest, opts = linkRange or 6, maxSuggest or 5, opts or {}
  local comps, compOf = navlib.components(g, opts.label)
  if opts.siteOf then
    for _, c in ipairs(comps) do
      local seen = {}
      c.sites = {}
      for _, id in ipairs(c.nodes) do
        local st = opts.siteOf[id]
        if st and not seen[st] then seen[st] = true; c.sites[#c.sites + 1] = st end
      end
      table.sort(c.sites, function(a, b) return a:lower() < b:lower() end)
    end
  end
  local r = { comps = comps, compOf = compOf, isolated = {}, suggestions = {} }
  for id, n in pairs(g.nodes) do
    if next(n.nbr) == nil then r.isolated[#r.isolated + 1] = id end
  end
  table.sort(r.isolated)
  if px then
    r.nearest = navlib.nearest(g, px, py, pz, nil, nil, opts.dim)
    if r.nearest then
      r.unreachable = {}
      for i, c in ipairs(comps) do
        if i ~= compOf[r.nearest] then
          for _, nm in ipairs(c.dests) do r.unreachable[#r.unreachable + 1] = nm end
        end
      end
      table.sort(r.unreachable, function(a, b) return a:lower() < b:lower() end)
    end
  end
  -- closest unlinked pair for each pair of pieces
  local best = {}
  for a, na in pairs(g.nodes) do
    for b, nb in pairs(g.nodes) do
      if a < b and compOf[a] ~= compOf[b] and sameDim(na.dim, nb.dim) then
        local d = ndist(na, nb)
        if d <= linkRange then
          local ca, cb = math.min(compOf[a], compOf[b]), math.max(compOf[a], compOf[b])
          local key = ca .. "-" .. cb
          local cur = best[key]
          if not cur or d < cur.d or (d == cur.d and (a < cur.a or (a == cur.a and b < cur.b))) then
            best[key] = { a = a, b = b, d = d }
          end
        end
      end
    end
  end
  for _, s in pairs(best) do r.suggestions[#r.suggestions + 1] = s end
  table.sort(r.suggestions, function(x, y)
    if x.d ~= y.d then return x.d < y.d end
    if x.a ~= y.a then return x.a < y.a end
    return x.b < y.b
  end)
  while #r.suggestions > maxSuggest do table.remove(r.suggestions) end
  return r
end

-- Text for a report: toast (<= 3 short lines), one chat line, full terminal lines.
function navlib.checkText(g, r)
  local n, e, d = navlib.count(g)
  local term = { ("Graph: %d nodes, %d links, %d destinations, %d piece(s)"):format(n, e, d, #r.comps) }
  for i, c in ipairs(r.comps) do
    term[#term + 1] = ("  piece %d: %d node(s)%s%s"):format(i, #c.nodes,
      (c.sites and #c.sites > 0) and (", sites: " .. table.concat(c.sites, ", ")) or "",
      #c.dests > 0 and (", dests: " .. table.concat(c.dests, ", ")) or "")
  end
  if #r.isolated > 0 then
    local t = {}
    for _, id in ipairs(r.isolated) do t[#t + 1] = "#" .. id end
    term[#term + 1] = "Isolated nodes: " .. table.concat(t, " ")
  end
  if r.unreachable == nil then
    term[#term + 1] = "Reachability: wear goggles to check from where you stand"
  elseif #r.unreachable > 0 then
    term[#term + 1] = "Unreachable from you: " .. table.concat(r.unreachable, ", ")
  else
    term[#term + 1] = "All destinations reachable from you"
  end
  if #r.suggestions > 0 then
    local t = {}
    for _, s in ipairs(r.suggestions) do t[#t + 1] = ("#%d-#%d (%.1f m)"):format(s.a, s.b, s.d) end
    term[#term + 1] = "!link candidates: " .. table.concat(t, ", ")
  end

  local health
  if #r.comps <= 1 and #r.isolated == 0 then health = "OK" else health = "needs links" end
  local toast = { ("Graph %s: %d nodes, %d piece(s), %d isolated"):format(health, n, #r.comps, #r.isolated) }
  if r.unreachable and #r.unreachable > 0 then
    toast[#toast + 1] = "Unreachable: " .. table.concat(r.unreachable, ", ")
  end
  if #r.suggestions > 0 then
    local s = r.suggestions[1]
    toast[#toast + 1] = ("Try !link at #%d-#%d (%.1f m)%s"):format(s.a, s.b, s.d,
      #r.suggestions > 1 and (" +" .. (#r.suggestions - 1) .. " more") or "")
  end
  local chat = toast[1]
  if r.unreachable and #r.unreachable > 0 then chat = chat .. ". Unreachable: " .. table.concat(r.unreachable, ", ") end
  if #r.suggestions > 0 then chat = chat .. ". Details on the computer." end
  return toast, chat, term
end

---------------------------------------------------------------------------
-- Save / load (string form; the caller does the file I/O)
---------------------------------------------------------------------------

function navlib.serialize(g)
  return textutils.serialize({ nodes = g.nodes, nextId = g.nextId, version = g.version })
end

-- Returns graph  or  nil, error. Repairs one-sided edges and edges to missing nodes.
function navlib.deserialize(s)
  local t = textutils.unserialize(s or "")
  if type(t) ~= "table" or type(t.nodes) ~= "table" then return nil, "not a NavHUD graph" end
  local g = navlib.new()
  local maxId = 0
  for id, n in pairs(t.nodes) do
    if type(id) ~= "number" or type(n) ~= "table" or type(n.x) ~= "number"
      or type(n.y) ~= "number" or type(n.z) ~= "number" then
      return nil, "bad node " .. tostring(id)
    end
    local names = {}
    if type(n.names) == "table" then
      for _, nm in ipairs(n.names) do
        if type(nm) == "string" then names[#names + 1] = nm end
      end
    end
    g.nodes[id] = { x = n.x, y = n.y, z = n.z, names = names, nbr = {}, dim = navlib.normDim(n.dim) }
    if id > maxId then maxId = id end
  end
  for id, n in pairs(t.nodes) do
    if type(n.nbr) == "table" then
      for other in pairs(n.nbr) do
        if g.nodes[other] and other ~= id then
          g.nodes[id].nbr[other] = true
          g.nodes[other].nbr[id] = true
        end
      end
    end
  end
  g.nextId = math.max(tonumber(t.nextId) or 1, maxId + 1)
  g.version = tonumber(t.version) or 0
  return g
end

return navlib
