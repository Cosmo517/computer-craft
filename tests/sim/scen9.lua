-- Scenario 9: snow layers and slabs. Route, pole and edit view must sit above each surface's visual top.
-- L-shaped: A on snow layer 2 (feet 63.125, top 63.25), B on snow layer 8 (feet 63.875, top 64.0),
-- C on a slab (63.5). Points are checked where they are at a node or at the player.
-- (A straight line between two heights can still dip under a raised surface between them;
-- that is not what this checks.)
local P = "Steve"
local surf = {
  { x = 0.5, z = 0.5, feet = 63.125, top = 63.25 },
  { x = 4.5, z = 0.5, feet = 63.875, top = 64.0 },
  { x = 4.5, z = 4.5, feet = 63.5, top = 63.5 },
}
local function topAt(x, z)
  for _, s in ipairs(surf) do
    if math.abs(s.x - x) < 0.15 and math.abs(s.z - z) < 0.15 then return s.top end
  end
end
local function checkRoute(label)
  local ok, n = true, 0
  for id, e in pairs(MOCK.elements) do
    if id:find("^nav%.seg%.") then
      for _, p in ipairs({ e.a, e.b }) do
        local top = topAt(p[1], p[3])
        if top then n = n + 1; if p[2] <= top then ok = false; print("  hidden: " .. p[1] .. "," .. p[2] .. "," .. p[3]) end end
      end
    end
  end
  check(label, ok and n > 0, n)
end
function SCENARIO()
  for _, s in ipairs(surf) do
    wear(P, s.x, s.feet, s.z, 270); say(P, "!wp"); tick(2)
  end
  say(P, "!dest slab"); tick(2)
  check("3 nodes placed", chatHas(P, "slab' set at node 3"), lastChat(P))

  wear(P, 0.5, 63.125, 0.5, 270)   -- standing on snow layer 2
  say(P, "!nav slab"); tick(2)
  checkRoute("from snow layer 2: route above snow and slab")
  wear(P, 4.5, 63.875, 0.5, 0)     -- standing on snow layer 8
  tick(2)
  checkRoute("from snow layer 8: route above it")
  local pole = el("nav.dest.pole")
  check("pole base above the slab", pole and pole.a[2] > 63.5, pole and pole.a[2])

  say(P, "!nav off"); tick(2)
  say(P, "!nav edit on"); tick(2)
  local okE, nE = true, 0
  for id, e in pairs(MOCK.elements) do
    if id:find("^nav%.edit%.box%.") or id:find("^nav%.edit%.edge%.") then
      for _, p in ipairs({ e.a, e.b }) do
        -- box corners are within 0.2 of the node centre
        for _, s in ipairs(surf) do
          if math.abs(s.x - p[1]) <= 0.21 and math.abs(s.z - p[3]) <= 0.21 then
            nE = nE + 1
            if p[2] <= s.top then okE = false; print("  edit hidden: " .. id .. " y=" .. p[2]) end
          end
        end
      end
    end
  end
  check("edit boxes and links above surfaces", okE and nE > 0, nE)
  local lab = el("nav.edit.txt.2")
  check("edit label above its box", lab and lab.pos[2] > 63.875 + 0.2 + 0.4, lab and lab.pos[2])
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
