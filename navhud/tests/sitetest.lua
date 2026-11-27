-- Headless checks for sitelib. Run in CC:  sitetest
local nav = require "navlib"
local S = require "sitelib"

local pass, fail = 0, 0
local function check(name, cond, detail)
  if cond then pass = pass + 1; print("PASS " .. name)
  else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end

-- two bases 200 apart (overworld), a nether zone at the same x/z as "north"
local zones = {
  { name = "North", x = 0, y = 64, z = 0, r = 50, dim = "overworld" },
  { name = "South", x = 0, y = 64, z = 200, r = 50, dim = "overworld" },
  { name = "Hell", x = 0, y = 64, z = 0, r = 30, dim = "the_nether" },
  { name = "Wide", x = 60, y = 64, z = 0, r = 30 }, -- no dimension: matches any
}

do
  check("zoneAt: inside", S.zoneAt(zones, 10, 10, "overworld").name == "North")
  check("zoneAt: dimension respected", S.zoneAt(zones, 10, 10, "the_nether").name == "Hell")
  check("zoneAt: unknown dim matches the first containing zone by distance", S.zoneAt(zones, 0, 1, nil).name == "North" or S.zoneAt(zones, 0, 1, nil).name == "Hell")
  check("zoneAt: overlap -> nearest centre", S.zoneAt(zones, 45, 0, "overworld").name == "Wide")
  check("zoneAt: outside every zone", S.zoneAt(zones, 0, 100, "overworld") == nil)
  check("key", S.key(zones[1]) == "north" and S.key(nil) == "")
end

-- graph: storage in North, storage in South, storage unassigned, farm in North, mine unassigned
local g = nav.new()
local nN = nav.addNode(g, 5.5, 64, 5.5, 0.1, "overworld")
local nS = nav.addNode(g, 5.5, 64, 205.5, 0.1, "overworld")
local nU = nav.addNode(g, 5.5, 64, 400.5, 0.1)
local nF = nav.addNode(g, 15.5, 64, 5.5, 0.1)
local nM = nav.addNode(g, 300.5, 64, 300.5, 0.1)
local nH = nav.addNode(g, 5.5, 64, 5.5, 0.1, "the_nether") -- same x/z as nN, other dimension
check("addNode: same spot in another dimension is a new node", nH ~= nN)
nav.addName(g, nN, "Storage"); nav.addName(g, nS, "storage", function() return false end)
nav.addName(g, nU, "storage", function() return false end); nav.addName(g, nF, "Farm"); nav.addName(g, nM, "Mine")
nav.addName(g, nH, "Portal")

do
  local siteOf = S.assign(g, zones)
  check("assign: north / south / unassigned", siteOf[nN] == "North" and siteOf[nS] == "South" and siteOf[nU] == nil)
  check("assign: node dimension respected", siteOf[nH] == "Hell", siteOf[nH])
  local all = S.entries(g, zones)
  check("entries: unassigned last", all[#all].site == nil)
  check("entries: sorted by site", all[1].site == "Hell" and all[2].site == "North")
  check("label: site:name", S.label(all[2], all) == "North:Farm", S.label(all[2], all))
  local u
  for _, e in ipairs(all) do if e.id == nU then u = e end end
  check("label: unassigned is the bare name", S.label(u, all) == "storage")

  local e = S.resolve(g, zones, "storage", "north", all)
  check("resolve: current site wins", e and e.id == nN, e and e.id)
  e = S.resolve(g, zones, "STOR", "south", all)
  check("resolve: prefix in current site", e and e.id == nS, e and e.id)
  e = S.resolve(g, zones, "storage", "", all)
  check("resolve: unassigned is a site too", e and e.id == nU, e and e.id)
  local _, why, ch = S.resolve(g, zones, "storage", "hell", all)
  check("resolve: elsewhere and several -> ambiguous with choices", why == "ambiguous" and #ch == 3, why)
  _, why = S.resolve(g, zones, "storage", nil, all)
  check("resolve: no current site -> ambiguous", why == "ambiguous")
  e = S.resolve(g, zones, "mine", "north", all)
  check("resolve: unique match elsewhere", e and e.id == nM)
  e = S.resolve(g, zones, "south:storage", "north", all)
  check("resolve: explicit site", e and e.id == nS)
  e = S.resolve(g, zones, "so : stor", "north", all)
  check("resolve: explicit site and name by prefix", e and e.id == nS)
  e = S.resolve(g, zones, "#" .. nU .. ":storage", "north", all)
  check("resolve: #id:name", e and e.id == nU)
  e = S.resolve(g, zones, "#" .. nM, nil, all)
  check("resolve: #id", e and e.id == nM and e.name == "Mine")
  _, why = S.resolve(g, zones, "west:storage", "north", all)
  check("resolve: unknown site", why == "nosite", why)
  _, why = S.resolve(g, zones, "#999", "north", all)
  check("resolve: unknown node", why == "nonode", why)
  _, why = S.resolve(g, zones, "narnia", "north", all)
  check("resolve: none", why == "none", why)
  _, why = S.resolve(g, zones, "north:mine", "north", all)
  check("resolve: name not in that site", why == "none", why)

  -- names made before sites may contain ':'
  local g2 = nav.new()
  local a = nav.addNode(g2, 0.5, 64, 0.5, 0.1)
  table.insert(g2.nodes[a].names, "Room:1")
  local e2 = S.resolve(g2, zones, "room:1", "north")
  check("resolve: old name with ':' still found", e2 and e2.id == a)

  check("nameFree: taken in its own site", select(2, S.nameFree(g, zones, "storage", "north")) == nN)
  check("nameFree: free in another site", S.nameFree(g, zones, "farm", "south"))
  check("nameFree: exceptId", S.nameFree(g, zones, "farm", "north", nF))

  check("listText: no zones = old flat list", S.listText(S.entries(g, {}), false) == "Farm, Mine, Portal, Storage, storage, storage",
    S.listText(S.entries(g, {}), false))
  check("listText: grouped by site", S.listText(all, true) == "Hell: Portal; North: Farm, Storage; South: storage; no site: Mine, storage",
    S.listText(all, true))
end

do
  -- removing a zone never touches names; duplicates become an ambiguity
  local z2 = { zones[1] } -- South removed
  local all = S.entries(g, z2)
  local n = 0
  for _, e in ipairs(all) do if e.name:lower() == "storage" then n = n + 1 end end
  check("zone removed: all names still there", n == 3 and #all == 6)
  local d = S.duplicates(all)
  check("zone removed: duplicate reported", #d == 1 and d[1] == "storage", d[1])
  local _, why, ch = S.resolve(g, z2, "storage", "", all)
  check("zone removed: two unassigned storages -> ambiguous", why == "ambiguous" and #ch == 3)
  local labels, hashed = {}, {}
  for _, c in ipairs(ch) do
    labels[#labels + 1] = S.label(c, all)
    if labels[#labels]:find("^#%d+:storage$") then hashed[#hashed + 1] = labels[#labels] end
  end
  check("zone removed: same-site duplicates labelled #id:name", #hashed == 2 and labels[1] == "North:Storage", table.concat(labels, " "))
  local e = S.resolve(g, z2, hashed[2], "", all)
  check("zone removed: a #id:name choice resolves", e ~= nil and "#" .. e.id .. ":" .. e.name == hashed[2])
end

print(("%d passed, %d failed"):format(pass, fail))
if fail == 0 then print("ALL TESTS PASSED") else print("SOME TESTS FAILED") end
return fail == 0
