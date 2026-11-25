-- Headless checks for navlib. Run in CC:  navtest
-- Prints PASS/FAIL per check and a summary. No peripherals needed.

local nav = require "navlib"

local pass, fail = 0, 0
local function check(name, cond, detail)
  if cond then
    pass = pass + 1
    print("PASS " .. name)
  else
    fail = fail + 1
    print("FAIL " .. name .. (detail and ("  (" .. tostring(detail) .. ")") or ""))
  end
end
local function near(a, b, eps) return math.abs(a - b) <= (eps or 1e-6) end

---------------------------------------------------------------------------
-- Snap / add / merge
---------------------------------------------------------------------------
do
  local x, y, z = nav.snap(10.2, 64.0, -3.7)
  check("snap x/z to block centre", x == 10.5 and z == -3.5, x .. "," .. z)
  check("snap y on a full block", y == 64, y)
  local _, y2 = nav.snap(0, 63.9999999, 0)
  check("snap y tolerates float noise", y2 == 64, y2)
  local _, y3 = nav.snap(0, 63.5, 0)
  check("snap y keeps slab height", y3 == 63.5, y3)
  local _, y4 = nav.snap(0, 63.4999997, 0)
  check("snap y slab with float noise", y4 == 63.5, y4)
  local _, y5 = nav.snap(0, 63.125, 0)
  check("snap y keeps snow layer 2 height", y5 == 63.125, y5)
  local _, y6 = nav.snap(0, 63.875, 0)
  check("snap y keeps snow layer 8 height", y6 == 63.875, y6)
  local _, y7 = nav.snap(0, 63.0625, 0) -- carpet (1/16) rounds to the nearest 1/8
  check("snap y carpet rounds to 1/8", y7 == 63 or y7 == 63.125, y7)
  -- the route start point uses the same rounding
  local gs = nav.new()
  local s1 = nav.addNode(gs, 0.5, 63.5, 0.5, 0.1)
  local sp = nav.routePolyline(gs, { s1 }, 3.2, 63.4999997, 0.5, 2)
  check("route start keeps the player's slab height", sp[1].y == 63.5, sp[1].y)
  -- lines drawn at node y + 0.2 (navhud's ROUTE_LIFT) clear each surface's visual top
  for _, c in ipairs({ { 63.125, 63.25 }, { 63.875, 64.0 }, { 63.5, 63.5 }, { 63.0, 63.125 } }) do
    local _, ny = nav.snap(0, c[1], 0)
    check(("line above surface (feet %.3f, visual top %.3f)"):format(c[1], c[2]), ny + 0.2 > c[2], ny + 0.2)
  end
  -- fractional heights merge and measure sanely
  local gm = nav.new()
  local m1 = nav.addNode(gm, 0.5, 63.125, 0.5, 2.5)
  local m2, merged = nav.addNode(gm, 1.5, 63.875, 0.5, 2.5)
  check("merge across a snow-height difference", m2 == m1 and merged)
  local id8, d8 = nav.nearest(gm, 0.5, 63.5, 0.5)
  check("nearest with fractional y", id8 == m1 and near(d8, 0.375), d8)

  local g = nav.new()
  local a, m1 = nav.addNode(g, 0.3, 64, 0.3, 2.5)
  check("addNode creates first node", a == 1 and m1 == false)
  local b, m2 = nav.addNode(g, 1.9, 64, 1.2, 2.5)
  check("addNode within merge radius reuses node", b == a and m2 == true)
  local c, m3 = nav.addNode(g, 4.0, 64, 0.0, 2.5)
  check("addNode outside merge radius creates node", c == 2 and m3 == false)
  local n, e = nav.count(g)
  check("count after adds", n == 2 and e == 0, n .. " nodes " .. e .. " edges")
end

---------------------------------------------------------------------------
-- Link / unlink / placeNode
---------------------------------------------------------------------------
do
  local g = nav.new()
  local a = nav.placeNode(g, 0, 64, 0, nil, 2.5)
  local b = nav.placeNode(g, 4, 64, 0, a, 2.5)
  check("placeNode links to previous", g.nodes[a].nbr[b] and g.nodes[b].nbr[a])
  check("link refuses duplicate", nav.link(g, a, b) == false)
  check("link refuses self", nav.link(g, a, a) == false)
  -- walking back to a: merges into a, no self-edge, and a "loop back" links b->a (exists)
  local a2, merged = nav.placeNode(g, 0.8, 64, 0.4, b, 2.5)
  check("revisit merges into existing node", a2 == a and merged)
  local _, e = nav.count(g)
  check("revisit adds no duplicate edge", e == 1, e)
  check("unlink removes edge", nav.unlink(g, a, b) and not g.nodes[a].nbr[b] and not g.nodes[b].nbr[a])
  check("unlink missing edge returns false", nav.unlink(g, a, b) == false)
  local v = g.version
  nav.link(g, a, b)
  check("version bumps on change", g.version > v)
end

---------------------------------------------------------------------------
-- Remove with join
---------------------------------------------------------------------------
do
  local g = nav.new()
  local a = nav.placeNode(g, 0, 64, 0, nil, 2.5)
  local b = nav.placeNode(g, 4, 64, 0, a, 2.5)
  local c = nav.placeNode(g, 8, 64, 0, b, 2.5)
  local ok, joined = nav.removeNode(g, b)
  check("remove middle node of corridor", ok and g.nodes[b] == nil)
  check("remove joins its two neighbours", joined and g.nodes[a].nbr[c] and g.nodes[c].nbr[a])
  check("no dangling edges after remove", g.nodes[a].nbr[b] == nil and g.nodes[c].nbr[b] == nil)

  -- junction with three neighbours: no join
  local g2 = nav.new()
  local h = nav.placeNode(g2, 0, 64, 0, nil, 2.5)
  local p = nav.placeNode(g2, 4, 64, 0, h, 2.5)
  local q = nav.placeNode(g2, 0, 64, 4, h, 2.5)
  local r = nav.placeNode(g2, -4, 64, 0, h, 2.5)
  local ok2, joined2 = nav.removeNode(g2, h)
  local _, e2 = nav.count(g2)
  check("remove junction (3 nbrs) does not join", ok2 and not joined2 and e2 == 0, e2)
  check("remove unknown node returns false", nav.removeNode(g2, 999) == false)
  check("nearest ignores removed", nav.nearest(g2, 0, 64, 0) ~= h)
  local id, d = nav.nearest(g2, 4, 64, 1)
  check("nearest finds closest", id == p and near(d, math.sqrt(0.5)),tostring(id) .. " " .. tostring(d))
  check("nearest respects maxDist", nav.nearest(g2, 100, 64, 100, 4) == nil)
  check("nearest respects exclude", nav.nearest(g2, 4.5, 64, 0.5, nil, p) ~= p)
  local _ = q and r
end

---------------------------------------------------------------------------
-- Dijkstra
---------------------------------------------------------------------------
do
  -- Square loop 1-2-3-4-1 with a long side, plus a separate island 5-6.
  local g = nav.new()
  local function add(x, z) local id = nav.addNode(g, x, 64, z, 0.1); return id end
  local n1, n2, n3, n4 = add(0, 0), add(10, 0), add(10, 10), add(0, 30)
  nav.link(g, n1, n2); nav.link(g, n2, n3); nav.link(g, n3, n4); nav.link(g, n4, n1)
  local path, len = nav.dijkstra(g, n1, n3)
  check("dijkstra picks shorter side of loop", path and #path == 3 and path[2] == n2,
    path and table.concat(path, ","))
  check("dijkstra length", len and near(len, 20), len)
  local p2 = nav.dijkstra(g, n1, n1)
  check("dijkstra start == goal", p2 and #p2 == 1 and p2[1] == n1)
  local n5, n6 = add(100, 100), add(110, 100)
  nav.link(g, n5, n6)
  check("dijkstra disconnected returns nil", nav.dijkstra(g, n1, n6) == nil)
  check("dijkstra missing node returns nil", nav.dijkstra(g, n1, 999) == nil)
  -- break the short side: must go the long way round
  nav.unlink(g, n2, n3)
  local p3 = nav.dijkstra(g, n1, n3)
  check("dijkstra reroutes after unlink", p3 and #p3 == 3 and p3[2] == n4, p3 and table.concat(p3, ","))
end

---------------------------------------------------------------------------
-- Route polyline and trimming
---------------------------------------------------------------------------
do
  local g = nav.new()
  local ids = {}
  for i = 0, 15 do -- straight corridor along +x, nodes 4 apart: 60 blocks long
    ids[#ids + 1] = nav.placeNode(g, i * 4, 64, 0, ids[#ids], 2.5)
  end
  local path = nav.dijkstra(g, ids[1], ids[#ids])
  -- player standing at the first node
  local pts = nav.routePolyline(g, path, 0.5, 64, 0.5, 2)
  check("polyline starts at player feet", pts[1].x == 0.5 and pts[1].y == 64)
  check("polyline then visits nodes", #pts == #path + 1, #pts)
  check("polyline length", near(nav.polylineLength(pts), 60), nav.polylineLength(pts))

  -- player 2 blocks past node 1 along the corridor: node 1 is skipped
  local pts2 = nav.routePolyline(g, path, 2.5, 64.0, 0.5, 2)
  check("polyline skips node behind player", #pts2 == #path and pts2[2].x == 4.5, pts2[2].x)
  -- player beside node 1 but off to the side: not skipped
  local pts3 = nav.routePolyline(g, path, 2.5, 64, 5.5, 2)
  check("polyline keeps node when off the edge", #pts3 == #path + 1)

  local segs = nav.trimRoute(pts, 30, 2, 0xFF, 0x40)
  local total = 0
  for _, s in ipairs(segs) do total = total + nav.dist(s[1], s[2], s[3], s[4], s[5], s[6]) end
  check("trim to ~30 blocks", near(total, 30, 1e-6), total)
  local maxPiece = 0
  for _, s in ipairs(segs) do maxPiece = math.max(maxPiece, nav.dist(s[1], s[2], s[3], s[4], s[5], s[6])) end
  check("pieces no longer than step", maxPiece <= 2 + 1e-6, maxPiece)
  check("trim piece count", #segs == 15, #segs)
  check("first alpha is FF", segs[1][7] == 0xFF, segs[1][7])
  local last = segs[#segs][7]
  check("last alpha near 0x40", last >= 0x40 and last <= 0x50, string.format("%X", last))
  local mono = true
  for i = 2, #segs do if segs[i][7] > segs[i - 1][7] then mono = false end end
  check("alpha fades monotonically", mono)
  local endX = segs[#segs][4]
  check("trim ends 30 blocks along", near(endX, 30.5), endX)

  -- short route: shorter than maxLen is drawn completely
  local short = { { x = 0, y = 64, z = 0 }, { x = 3, y = 64, z = 4 } }
  local s2 = nav.trimRoute(short, 30, 2, 0xFF, 0x40)
  check("short route not cut", #s2 == 3 and near(s2[3][4], 3) and near(s2[3][6], 4))
  check("zero-length route gives no segments", #nav.trimRoute({ { x = 1, y = 1, z = 1 } }, 30, 2, 255, 64) == 0)

  local x, _, z = nav.pointAlong(pts, 5)
  check("pointAlong 5 blocks", near(x, 5.5) and near(z, 0.5), x .. "," .. z)
  local ex = nav.pointAlong(pts, 1000)
  check("pointAlong clamps to end", near(ex, 60.5), ex)
end

---------------------------------------------------------------------------
-- Start-node choice (planRoute)
---------------------------------------------------------------------------
do
  local function has(path, id)
    for _, p in ipairs(path) do if p == id then return true end end
    return false
  end
  local function opts(prev)
    return { window = 10, maxCand = 8, edgeWidth = 3, hysteresis = 3, prevStart = prev }
  end
  -- The playtest "V": apex 1 linked to 2 (storage) and 3 (test); 2 and 3 are
  -- only 15 blocks apart but not linked to each other.
  local g = nav.new()
  local n1 = nav.addNode(g, 214.5, 63, -110.5, 0.1)
  local n2 = nav.addNode(g, 226.5, 63, -101.5, 0.1)
  local n3 = nav.addNode(g, 226.5, 63, -86.5, 0.1)
  nav.link(g, n1, n2); nav.link(g, n1, n3)

  local r = nav.planRoute(g, 226.5, 63, -94, n3, opts())
  check("V: midway -> test goes straight to node3", r and r.start == n3 and #r.path == 1,
    r and table.concat(r.path, ","))
  check("V: midway route does not touch storage", r and not has(r.path, n2))
  local r2 = nav.planRoute(g, 226.5, 63, -98, n3, opts())
  check("V: nearer storage -> test still skips storage", r2 and r2.start == n3 and not has(r2.path, n2),
    r2 and table.concat(r2.path, ","))
  check("V: nearestDist is the nearest node (storage)", r2 and near(r2.nearestDist, 3.5), r2 and r2.nearestDist)
  local r3 = nav.planRoute(g, 226.5, 63, -101.5, n3, opts())
  check("V: at storage -> test goes 2->1->3", r3 and table.concat(r3.path, ",") == n2 .. "," .. n1 .. "," .. n3,
    r3 and table.concat(r3.path, ","))
  local r4 = nav.planRoute(g, 226.5, 63, -101.5, n2, opts())
  check("V: at storage -> storage is a 1-node path", r4 and #r4.path == 1 and r4.path[1] == n2)
  local r5 = nav.planRoute(g, 226.5, 63, -101.5, n3, opts(n3))
  check("hysteresis: previous start dropped once it is no longer a candidate",
    r5 and r5.start == n2, r5 and r5.start)

  -- Hysteresis: A and B both lead to G, not linked to each other.
  local h = nav.new()
  local A = nav.addNode(h, 0.5, 64, 0.5, 0.1)
  local B = nav.addNode(h, 10.5, 64, 0.5, 0.1)
  local G = nav.addNode(h, 5.5, 64, 20.5, 0.1)
  nav.link(h, A, G); nav.link(h, B, G)
  local p = nav.planRoute(h, 4.5, 64, 0.5, G, opts())
  check("hysteresis: best start without history", p and p.start == A, p and p.start)
  local p2 = nav.planRoute(h, 4.5, 64, 0.5, G, opts(B))
  check("hysteresis: keeps previous start when within 3 blocks", p2 and p2.start == B, p2 and p2.start)
  local p3 = nav.planRoute(h, 1.5, 64, 0.5, G, opts(B))
  check("hysteresis: switches when clearly cheaper", p3 and p3.start ~= B, p3 and p3.start)
  local p4 = nav.planRoute(h, 4.5, 64, 0.5, G, opts(999))
  check("hysteresis: ignores a removed previous start", p4 and p4.start == A, p4 and p4.start)

  -- Standing on a long link whose ends are outside the candidate window:
  -- a nearby disconnected node D must not hide the link.
  local e = nav.new()
  local EA = nav.addNode(e, 0.5, 64, 0.5, 0.1)
  local EB = nav.addNode(e, 40.5, 64, 0.5, 0.1)
  local EG = nav.addNode(e, 60.5, 64, 0.5, 0.1)
  nav.addNode(e, 20.5, 64, 6.5, 0.1) -- D, an island
  nav.link(e, EA, EB); nav.link(e, EB, EG)
  local q = nav.planRoute(e, 20.5, 64, 1.5, EG, opts())
  check("edge start: route continues along the link", q and q.start == EB and #q.path == 2,
    q and table.concat(q.path, ","))
  local q2 = nav.planRoute(e, 20.5, 64, 1.5, EA, opts())
  check("edge start: picks the other end for the other goal", q2 and q2.start == EA, q2 and q2.start)

  local _, why1 = nav.planRoute(e, 20.5, 64, 6.5, 999, opts())
  check("planRoute: missing goal", why1 == "gone")
  local island = nav.new()
  nav.addNode(island, 0.5, 64, 0.5, 0.1)
  local i2 = nav.addNode(island, 100.5, 64, 0.5, 0.1)
  local _, why3 = nav.planRoute(island, 0.5, 64, 0.5, i2, opts())
  check("planRoute: disconnected", why3 == "noroute", why3)
end

---------------------------------------------------------------------------
-- Graph health: components / checkReport / checkText
---------------------------------------------------------------------------
do
  -- site A: 1-2-3 ("home" at 3); site B: 4-5 ("mine" at 5), 3 m from node 3;
  -- node 6 isolated far away; node 7 isolated 2 m from node 1.
  local g = nav.new()
  local function add(x, z) return (nav.addNode(g, x, 64, z, 0.1)) end
  local n1, n2, n3 = add(0.5, 0.5), add(4.5, 0.5), add(8.5, 0.5)
  local n4, n5 = add(8.5, 3.5), add(8.5, 7.5)
  local n6, n7 = add(100.5, 100.5), add(0.5, 2.5)
  nav.link(g, n1, n2); nav.link(g, n2, n3); nav.link(g, n4, n5)
  nav.addName(g, n3, "home"); nav.addName(g, n5, "mine")

  local comps, compOf = nav.components(g)
  check("components: 4 pieces", #comps == 4, #comps)
  check("components: biggest first", #comps[1].nodes == 3 and #comps[2].nodes == 2)
  check("components: dests per piece", comps[1].dests[1] == "home" and comps[2].dests[1] == "mine")
  check("components: compOf", compOf[n1] == compOf[n3] and compOf[n4] == compOf[n5] and compOf[n1] ~= compOf[n4])

  local r = nav.checkReport(g, 0.5, 64, 0.5, 6, 5)
  check("check: nearest is node 1", r.nearest == n1)
  check("check: isolated nodes", #r.isolated == 2 and r.isolated[1] == n6 and r.isolated[2] == n7)
  check("check: unreachable dests", r.unreachable and #r.unreachable == 1 and r.unreachable[1] == "mine")
  local s = r.suggestions
  check("check: two link suggestions", #s == 2, #s)
  check("check: closest first (#1-#7 2 m)", s[1] and s[1].a == n1 and s[1].b == n7 and near(s[1].d, 2))
  check("check: then #3-#4 (3 m)", s[2] and s[2].a == n3 and s[2].b == n4 and near(s[2].d, 3))
  check("check: far isolated node not suggested", not (s[3]))
  local toast, chat, term = nav.checkText(g, r)
  check("checkText: toast <= 3 lines", #toast <= 3 and #toast >= 1, #toast)
  check("checkText: toast summary", toast[1] == "Graph needs links: 7 nodes, 4 piece(s), 2 isolated", toast[1])
  check("checkText: toast suggestion", toast[3] and toast[3]:find("#1%-#7 %(2%.0 m%) %+1 more"), toast[3])
  check("checkText: chat one line mentions unreachable", not chat:find("\n") and chat:find("Unreachable: mine"), chat)
  local all = table.concat(term, "\n")
  check("checkText: terminal lists candidates", all:find("!link candidates: #1%-#7 %(2%.0 m%), #3%-#4 %(3%.0 m%)"), all)
  check("checkText: terminal lists pieces", all:find("piece 2: 2 node%(s%), dests: mine"))
  check("checkText: terminal lists isolated", all:find("Isolated nodes: #6 #7"))

  local r2 = nav.checkReport(g, nil, nil, nil, 6, 1)
  check("check: no position -> no reachability", r2.unreachable == nil and r2.nearest == nil)
  check("check: maxSuggest caps", #r2.suggestions == 1)
  local _, _, term2 = nav.checkText(g, r2)
  check("checkText: asks to wear goggles", table.concat(term2, "\n"):find("wear goggles"))

  -- after fixing: one piece, no isolated nodes
  nav.link(g, n1, n7); nav.link(g, n3, n4); nav.removeNode(g, n6)
  local r3 = nav.checkReport(g, 0.5, 64, 0.5, 6, 5)
  local t3 = nav.checkText(g, r3)
  check("check: healthy graph", #r3.comps == 1 and #r3.isolated == 0 and #r3.suggestions == 0 and #r3.unreachable == 0)
  check("checkText: OK", t3[1]:find("^Graph OK"), t3[1])
  check("check: empty graph", #nav.checkReport(nav.new(), 0, 64, 0).comps == 0)
end

---------------------------------------------------------------------------
-- Names
---------------------------------------------------------------------------
do
  local g = nav.new()
  local a = nav.addNode(g, 0, 64, 0, 2.5)
  local b = nav.addNode(g, 20, 64, 0, 2.5)
  check("addName ok", nav.addName(g, a, "  Storage   Room ") == true)
  check("name cleaned", g.nodes[a].names[1] == "Storage Room", g.nodes[a].names[1])
  check("find case-insensitive", nav.findExact(g, "storage room") == a)
  local ok, why = nav.addName(g, b, "STORAGE ROOM")
  check("duplicate name rejected", ok == false and why:find("already used"), why)
  for _, w in ipairs({ "record", "stop", "off", "list", "help", "status", "edit", "Edit", "remove", "check" }) do
    local ok2 = nav.addName(g, b, w)
    check("reserved word rejected: " .. w, ok2 == false)
  end
  check("empty name rejected", nav.addName(g, b, "   ") == false)
  check("long name rejected", nav.addName(g, b, string.rep("x", 30)) == false)
  nav.addName(g, b, "Farm")
  nav.addName(g, b, "Fields")
  check("second name on node", #g.nodes[b].names == 2)
  local id, disp = nav.findDest(g, "stor")
  check("unique prefix match", id == a and disp == "Storage Room")
  local id2, why2 = nav.findDest(g, "f")
  check("ambiguous prefix", id2 == nil and why2 == "ambiguous")
  local id3, why3 = nav.findDest(g, "nether")
  check("unknown dest", id3 == nil and why3 == "none")
  local list = nav.listDests(g)
  check("listDests sorted", #list == 3 and list[1] == "Farm" and list[3] == "Storage Room",
    table.concat(list, ","))
  check("removeName", nav.removeName(g, "farm") == b and nav.findExact(g, "Farm") == nil)
  check("removeName unknown", nav.removeName(g, "farm") == nil)
end

---------------------------------------------------------------------------
-- Serialize roundtrip
---------------------------------------------------------------------------
do
  local g = nav.new()
  local a = nav.placeNode(g, 0, 64, 0, nil, 2.5)
  local b = nav.placeNode(g, 4, 65, 0, a, 2.5)
  local c = nav.placeNode(g, 8, 66, -4, b, 2.5)
  nav.addName(g, c, "Mine")
  nav.removeNode(g, b) -- leaves a gap in ids and a joined edge
  local s = nav.serialize(g)
  local g2, err = nav.deserialize(s)
  check("deserialize ok", g2 ~= nil, err)
  if g2 then
    local n1, e1, d1 = nav.count(g)
    local n2, e2, d2 = nav.count(g2)
    check("roundtrip counts", n1 == n2 and e1 == e2 and d1 == d2)
    check("roundtrip positions", g2.nodes[c].x == 8.5 and g2.nodes[c].y == 66 and g2.nodes[c].z == -3.5)
    check("roundtrip edge", g2.nodes[a].nbr[c] == true and g2.nodes[c].nbr[a] == true)
    check("roundtrip name", nav.findExact(g2, "mine") == c)
    check("roundtrip nextId", g2.nextId == g.nextId, g2.nextId)
    local d = nav.placeNode(g2, 50, 64, 50, nil, 2.5)
    check("new ids don't collide after load", d == 4, d)
  end
  -- exactly how CC's textutils writes a small graph: node list as an array,
  -- and a neighbour set {[1]=true} written as { true }
  local real = nav.deserialize([[{
  nodes = {
    { y = 63, x = 214.5, z = -110.5, nbr = { [ 2 ] = true, }, names = {}, },
    { y = 63, x = 226.5, z = -101.5, nbr = { true, }, names = { "storage", }, },
  },
  nextId = 3,
  version = 7,
}]])
  check("deserialize CC-format file", real and real.nodes[2].nbr[1] == true and real.nodes[1].nbr[2] == true
    and nav.findExact(real, "storage") == 2 and real.version == 7)
  if real then
    local ids = nav.neighbours(real, 2)
    check("loaded ids are numbers", type(ids[1]) == "number" and ids[1] == 1, type(ids[1]))
  end
  check("deserialize garbage fails", nav.deserialize("{{{ not lua") == nil)
  check("deserialize wrong shape fails", nav.deserialize("{ foo = 1 }") == nil)
  check("deserialize empty fails", nav.deserialize("") == nil)
  local g3 = nav.deserialize("{ nodes = { [1] = { x = 0.5, y = 64, z = 0.5, names = {}, nbr = { [2] = true, [9] = true } }," ..
    " [2] = { x = 4.5, y = 64, z = 0.5, names = {}, nbr = {} } }, nextId = 1 }")
  check("deserialize repairs edges", g3 and g3.nodes[2].nbr[1] and g3.nodes[1].nbr[9] == nil)
  check("deserialize fixes nextId", g3 and g3.nextId == 3)
end

---------------------------------------------------------------------------
-- Bearing / direction cue  (yaw 0 = south +z, 90 = west -x, 180 = north, 270 = east +x)
---------------------------------------------------------------------------
do
  check("bearing south", near(nav.bearing(0, 1), 0))
  check("bearing west", near(nav.bearing(-1, 0), 90))
  check("bearing north", near(nav.bearing(0, -1), 180))
  check("bearing east", near(nav.bearing(1, 0), 270))
  check("relAngle wraps", near(nav.relAngle(350, 10), 20) and near(nav.relAngle(10, 350), -20))
  -- facing south (yaw 0), target due south: ahead
  check("cue ahead", nav.dirCue(0, 0, 0, 0, 10) == "^")
  -- facing south, right hand points west (-x)
  check("cue hard right (target west while facing south)", nav.dirCue(0, 0, 0, -10, 0) == ">>")
  check("cue hard left (target east while facing south)", nav.dirCue(0, 0, 0, 10, 0) == "<<")
  check("cue behind", nav.dirCue(0, 0, 0, 0, -10) == "v")
  -- facing north (180), target north-east: east is to the right when facing north
  check("cue right (NE while facing N)", nav.dirCue(180, 0, 0, 10, -10) == ">")
  check("cue left (NW while facing N)", nav.dirCue(180, 0, 0, -10, -10) == "<")
  -- facing east (270), target south: south is to the right when facing east
  check("cue hard right (S while facing E)", nav.dirCue(270, 0, 0, 0, 10) == ">>")
  -- unnormalised yaw from the game (e.g. -90 = 270 = east, 450 = 90 = west)
  check("cue with negative yaw", nav.dirCue(-90, 0, 0, 10, 0) == "^")
  check("cue with yaw > 360", nav.dirCue(450, 0, 0, -10, 0) == "^")
  check("cue standing on target", nav.dirCue(123, 5, 5, 5, 5) == "^")
end

---------------------------------------------------------------------------
-- Routing to a point (!nav player), name matching
---------------------------------------------------------------------------
do
  -- corridor 1-2-3 along +x (0..20), separate island 4 at x=100
  local g = nav.new()
  local a = nav.addNode(g, 0.5, 64, 0.5, 0.1)
  local b = nav.placeNode(g, 10.5, 64, 0.5, a, 0.1)
  local c = nav.placeNode(g, 20.5, 64, 0.5, b, 0.1)
  local d = nav.addNode(g, 100.5, 64, 0.5, 0.1)
  local reach = nav.reachableFrom(g, { [a] = true })
  check("reachableFrom: own piece only", reach[a] and reach[b] and reach[c] and not reach[d])
  -- target 5 blocks past the corridor end, player at the start
  local p = nav.planToPoint(g, 0.5, 64, 0.5, 25.5, 64, 0.5, { targetRange = 15 })
  check("planToPoint: routes to the node nearest the target", p and p.goal == c, p and p.goal)
  check("planToPoint: final leg starts at that node", p and near(p.legFrom, 20), p and p.legFrom)
  check("planToPoint: ends at the target", p and p.pts[#p.pts].x == 25.5 and near(p.remaining, 25), p and p.remaining)
  -- target beside the island: nearest node overall is 4, but it can't be reached -> far
  local p2, why2 = nav.planToPoint(g, 0.5, 64, 0.5, 101.5, 64, 0.5, { targetRange = 15 })
  check("planToPoint: target only near an unreachable piece -> far", p2 == nil and why2 == "far", why2)
  -- target far from everything
  local _, why3 = nav.planToPoint(g, 0.5, 64, 0.5, 20.5, 64, 60.5, { targetRange = 15 })
  check("planToPoint: target far from the graph -> far", why3 == "far", why3)
  -- target closer than the graph: straight line
  local p4 = nav.planToPoint(g, 50.5, 64, 30.5, 52.5, 64, 30.5, { targetRange = 15 })
  check("planToPoint: target nearer than the graph -> straight", p4 and #p4.pts == 2 and p4.legFrom == 0)
  -- at the start node: straight at the target (no node detour)
  local p5 = nav.planToPoint(g, 20.5, 64, 0.5, 20.5, 64, 9.5, { targetRange = 15 })
  check("planToPoint: one-node path walks straight", p5 and #p5.pts == 2, p5 and #p5.pts)
  local _, why6 = nav.planToPoint(nav.new(), 0, 64, 0, 5, 64, 5)
  check("planToPoint: empty graph", why6 == "empty", why6)
  -- trimRoute marks where each piece starts
  local segs = nav.trimRoute(p.pts, 30, 2, 255, 64)
  local legPieces = 0
  for _, sg in ipairs(segs) do if sg[8] >= p.legFrom - 1e-6 then legPieces = legPieces + 1 end end
  check("trimRoute: d0 per piece, final leg pieces found", legPieces == 3 and segs[1][8] == 0, legPieces)

  local names = { "Alex", "Alexander", "Bob", "bobby2" }
  check("matchName: exact wins over prefix", nav.matchName(names, "alex") == "Alex")
  check("matchName: unique prefix", nav.matchName(names, "alexa") == "Alexander")
  local n, why, hits = nav.matchName(names, "bo")
  check("matchName: ambiguous with matches", n == nil and why == "ambiguous" and #hits == 2, why)
  check("matchName: exact despite a longer name", nav.matchName(names, "BOB") == "Bob")
  check("matchName: none", select(2, nav.matchName(names, "zed")) == "none")
  check("player is a reserved name", not nav.validName("Player"))
end

---------------------------------------------------------------------------
-- Dimensions (optional node.dim; nil = any)
---------------------------------------------------------------------------
do
  local g = nav.new()
  local o = nav.addNode(g, 0.5, 64, 0.5, 2.5, "overworld")
  local n, merged = nav.addNode(g, 0.5, 64, 0.5, 2.5, "the_nether")
  check("dim: no merge across dimensions", n ~= o and not merged)
  local u, m2 = nav.addNode(g, 1.5, 64, 0.5, 2.5, nil)
  check("dim: unknown dim merges with any", m2 and (u == o or u == n))
  check("dim: nearest skips other dimension", nav.nearest(g, 0.5, 64, 0.5, nil, nil, "the_nether") == n)
  check("dim: nearest without dim sees all", nav.nearest(g, 0.5, 64, 0.5) ~= nil)
  local p2 = nav.placeNode(g, 0.5, 64, 9.5, n, 2.5, "overworld")
  check("dim: placeNode doesn't link across dimensions", not g.nodes[p2].nbr[n])
  local p3 = nav.placeNode(g, 0.5, 64, 13.5, p2, 2.5, "overworld")
  check("dim: placeNode links within a dimension", g.nodes[p3].nbr[p2] == true)
  local app = nav.startCandidates(g, 0.5, 64, 0.5, 10, 8, 3, "the_nether")
  local onlyNether = true
  for id in pairs(app) do if g.nodes[id].dim and g.nodes[id].dim ~= "the_nether" then onlyNether = false end end
  check("dim: start candidates in the player's dimension only", onlyNether and app[n] ~= nil)
  local g2 = nav.deserialize(nav.serialize(g))
  check("dim: saved and loaded", g2.nodes[n].dim == "the_nether" and g2.nodes[o].dim == "overworld")
  local old = nav.deserialize("{ nodes = { [1] = { x = 1.5, y = 64, z = 1.5, names = { \"a\" }, nbr = {} } }, nextId = 2 }")
  check("dim: old graphs (no dim) load, dim nil", old and old.nodes[1].dim == nil)
  check("dim: old graph re-saves without a dim field", not nav.serialize(old):find("dim"))
  check("normDim", nav.normDim("minecraft:The_Nether") == "the_nether" and nav.normDim("") == nil)
  -- names: per-scope uniqueness
  local g3 = nav.new()
  local a = nav.addNode(g3, 0.5, 64, 0.5, 0.1)
  local b = nav.addNode(g3, 100.5, 64, 0.5, 0.1)
  check("addName: default scope is global", nav.addName(g3, a, "Home") and not nav.addName(g3, b, "home"))
  check("addName: other scope allows the same name", nav.addName(g3, b, "home", function() return false end))
  check("nodesNamed", #nav.nodesNamed(g3, "HOME") == 2)
  check("removeNameAt only that node", nav.removeNameAt(g3, b, "Home") and #nav.nodesNamed(g3, "home") == 1)
  check("validName: no ':' or leading '#'", not nav.validName("a:b") and not nav.validName("#3"))
end

print(("%d passed, %d failed"):format(pass, fail))
if fail == 0 then print("ALL TESTS PASSED") else print("SOME TESTS FAILED") end
return fail == 0
