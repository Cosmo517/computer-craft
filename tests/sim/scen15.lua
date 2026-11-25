-- Scenario 15: sites (Part 4). Two bases 300 blocks apart, each its own zone
-- and its own "storage"; compass fallback; dimensions; zone removal.
MOCK.detector = true
local S = "Steve"
local function toastHas(pat)
  for i = 1, 3 do local e = el("hud.msg." .. i); if e and e.text:find(pat) then return true end end
  return false
end
local function card()
  local t = {}
  for i = 1, 8 do local e = el("hud.card.l" .. i); if e then t[#t + 1] = e.text end end
  return table.concat(t, " | ")
end
local TERM = {}
local realPrint = print
print = function(...)
  local line = table.concat({ ... }, " ")
  TERM[#TERM + 1] = line
  return realPrint(...)
end
local function termHas(pat) for _, l in ipairs(TERM) do if l:find(pat) then return true end end return false end

-- record a straight corridor along +x at z, from x0 to x0+20; returns first and last node ids
local function corridor(x0, z)
  wear(S, x0 + 0.5, 64, z + 0.5, 270); wait(1.5)
  say(S, "!nav record"); tick()
  local first = tonumber((newestToast() or ""):match("Recording from node (%d+)"))
  for x = 1, 20 do wear(S, x0 + x + 0.5, 64, z + 0.5, 270); tick() end
  say(S, "!nav stop"); tick(2)
  return first
end

function SCENARIO()
  wear(S, 0.5, 64, 0.5, 270)
  wait(2)
  say(S, "!base set 50 north"); tick(2)
  check("north zone set", toastHas("Zone 'north' set"), newestToast())
  local n1 = corridor(0, 0)
  say(S, "!dest storage"); tick(2)
  local nStore = tonumber((newestToast() or ""):match("set at node (%d+)"))
  check("north storage", nStore ~= nil, newestToast())

  wear(S, 0.5, 64, 300.5, 270); wait(2)
  say(S, "!base set 50 south"); tick(2)
  local s1 = corridor(0, 300)
  say(S, "!dest Storage"); tick(2)
  local sStore = tonumber((newestToast() or ""):match("set at node (%d+)"))
  check("same name allowed in another site", sStore ~= nil and sStore ~= nStore, newestToast())
  wear(S, 10.5, 64, 300.5, 270); tick()
  say(S, "!dest storage"); tick(2)
  check("but unique within a site", toastHas("already used at node " .. sStore .. " in south"), newestToast())

  -- !nav storage picks the one in your current site
  wear(S, 2.5, 64, 300.5, 270); tick()
  say(S, "!nav storage"); tick(2)
  check("in south: south's storage", toastHas("Navigating to Storage %(south%) %(18 m%)"), newestToast())
  check("route drawn", count("nav.seg.") > 0)
  wear(S, 2.5, 64, 0.5, 270); wait(1.5)
  say(S, "!nav stor"); tick(2)
  check("in north: north's storage", toastHas("Navigating to storage %(north%)"), newestToast())
  -- outside both zones: the site of your nearest node
  wear(S, 2.5, 64, 100.5, 270); wait(1.5)
  say(S, "!nav storage"); tick(2)
  check("outside zones: nearest node's site", toastHas("Navigating to storage %(north%)"), newestToast())

  -- explicit site, no path between the bases -> compass
  wear(S, 2.5, 64, 0.5, 270); wait(1.5)
  say(S, "!nav south:storage"); tick(2)
  check("site:name works, compass reply", toastHas("Navigating to Storage %(south%): no graph route from here"), newestToast())
  check("compass: no route lines", count("nav.seg.") == 0, count("nav.seg."))
  check("compass card", card():find("^%-> Storage | Site: south | 30%d m straight | [%^<>v]+  [%a ]+ | No graph route$"), card())
  check("compass: no far-from-graph line", not card():find("Far from"), card())
  -- a link appears: switches to a route by itself
  say(S, "!link #" .. nStore .. " #" .. s1); tick(2)
  check("switches to a route once a path exists", count("nav.seg.") > 0 and toastHas("Route to Storage found"), card())
  check("route card", card():find("^%-> Storage | %d+ m | "), card())
  say(S, "!undo"); tick(2)
  check("back to compass after undo", count("nav.seg.") == 0 and card():find("No graph route"), card())
  say(S, "!nav off"); tick(2)

  -- list and check by site
  say(S, "!nav list"); tick(2)
  check("list grouped by site", toastHas("Destinations: north: storage; south: Storage"), newestToast())
  say(S, "!nav check"); tick(2)
  check("check: unreachable labelled by site", toastHas("Unreachable: south:Storage"), newestToast())
  check("check: pieces list their sites", termHas("piece %d: %d+ node%(s%), sites: north, dests: north:storage"))

  -- !dest remove follows the same rule
  wear(S, 2.5, 64, 300.5, 270); wait(1.5)
  say(S, "!dest remove storage"); tick(2)
  check("dest remove: current site's one", toastHas("Removed destination 'storage' %(south%) from node " .. sStore), newestToast())
  say(S, "!undo"); tick(2)
  say(S, "!dest remove north:storage"); tick(2)
  check("dest remove: explicit site", toastHas("%(north%) from node " .. nStore), newestToast())
  say(S, "!undo"); tick(2)
  say(S, "!nav west:storage"); tick(2)
  check("unknown site", toastHas("No site called 'west'"), newestToast())

  -- another dimension: same x/z in the nether
  place(S, 2.5, 64, 0.5, "minecraft:the_nether"); wear(S, 2.5, 64, 0.5, 270); wait(2)
  say(S, "!nav north:storage"); tick(2)
  check("other dimension: says so", chatHas(S, "different dimension %(overworld%)"), lastChat(S))
  check("other dimension: card", card():find("Different dimension: overworld") and count("nav.seg.") == 0, card())
  say(S, "!nav off"); tick(2)
  wear(S, 2.5, 64, 0.5, 270); say(S, "!wp"); tick(2)
  check("a node in the nether doesn't merge with the overworld one", toastHas("Node %d+ placed"), newestToast())
  say(S, "!undo"); tick(2)
  place(S, 2.5, 64, 0.5, "minecraft:overworld"); wear(S, 2.5, 64, 0.5, 270); wait(2)

  -- removing zones never loses names; ambiguity is asked about
  say(S, "!base remove south"); tick(2)
  say(S, "!base remove north"); tick(2)
  check("zone removal warns about shared names", toastHas("now shared") or toastHas("used twice"), newestToast())
  say(S, "!nav list"); tick(2)
  check("names kept", toastHas("Destinations: storage, Storage") or toastHas("Destinations: Storage, storage"), newestToast())
  wear(S, 2.5, 64, 150.5, 270); wait(1.5)
  say(S, "!nav storage"); tick(2)
  check("ambiguous: lists #id choices", toastHas("matches several destinations: #%d+:"), newestToast())
  say(S, "!nav #" .. sStore .. ":storage"); tick(2)
  check("#id:name picks one", toastHas("Navigating to Storage"), newestToast())
  say(S, "!nav off"); tick(2)
  -- zones back: everything as before
  wear(S, 0.5, 64, 0.5, 270); wait(1.5)
  say(S, "!base set 50 north"); tick(2)
  say(S, "!nav storage"); tick(2)
  check("zone re-added: current site again", toastHas("Navigating to storage %(north%)"), newestToast())
  check("first node ids sane", n1 == 1)
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
