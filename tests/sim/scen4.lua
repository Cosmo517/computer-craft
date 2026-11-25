-- Scenario 4: the playtest V graph. Route to "test" from between storage and test must not go via storage.
function SCENARIO()
  wear("Steve", 214.5, 63, -110.5, 0); say("Steve", "!wp"); tick(2)
  wear("Steve", 226.5, 63, -101.5, 0); say("Steve", "!wp"); tick(2)
  say("Steve", "!dest storage"); tick(2)
  say("Steve", "!trust Alex"); tick(2)
  wear("Alex", 214.5, 63, -110.5, 0); say("Alex", "!wp"); tick(2)
  wear("Alex", 226.5, 63, -86.5, 0); say("Alex", "!wp"); tick(2)
  say("Alex", "!dest test"); tick(2)
  unwear("Alex")
  check("V built: 3 nodes", lastChat("Alex"):find("node 3"), lastChat("Alex"))

  local function viaStorage()
    for id, e in pairs(MOCK.elements) do
      if id:find("^nav%.seg%.") then
        for _, p in ipairs({ e.a, e.b }) do
          if math.abs(p[1] - 226.5) < 0.6 and math.abs(p[3] + 101.5) < 0.6 then return true end
          if p[1] < 222 then return true end -- anywhere towards the apex
        end
      end
    end
    return false
  end
  wear("Steve", 226.5, 63, -98.3, 0)
  say("Steve", "!nav test"); tick(2)
  check("nav started", chatHas("Steve", "Navigating to test"), lastChat("Steve"))
  local bad = 0
  for z = -98.3, -90, 0.5 do
    wear("Steve", 226.5, 63, z, 0); tick()
    if count("nav.seg.") == 0 or viaStorage() then bad = bad + 1 end
  end
  check("walking storage->test: route never goes via storage/apex", bad == 0, bad)
  -- standing on storage: the graph route 2->1->3 is used
  wear("Steve", 226.5, 63, -101.5, 180); tick()
  check("at storage: route goes via the apex", viaStorage())
end
function POST() print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL)) end
