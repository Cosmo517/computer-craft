-- Scenario 17: with the default HUD settings, every 2D element looks exactly
-- as before HUD settings existed. tests/sim/fixtures/hud_golden.txt was made
-- by running this scenario on the baseline commit (045b9c7) with
-- HUD_DUMP_ONLY = true; now each snapshot is compared with it.
-- (radar.db: Steve trusted, no zones; see run_all.py.)
-- The "three toasts" snapshot was updated when "!nav help" stopped using the HUD.
local S = "Steve"
local snaps = {}
local function snap(label)
  local ids = {}
  for id in pairs(MOCK.elements) do if id:sub(1, 4) == "hud." then ids[#ids + 1] = id end end
  table.sort(ids)
  local out = { "== " .. label }
  for _, id in ipairs(ids) do
    local e = MOCK.elements[id]
    local a = e.anchor or { 0, 0 }
    out[#out + 1] = ("%s %s %08X pos=%s text=%s anchor=%s,%s layer=%s"):format(id, e.type, e.color,
      table.concat(e.pos, ","), tostring(e.text), tostring(a[1]), tostring(a[2]), tostring(e.layer))
  end
  snaps[#snaps + 1] = table.concat(out, "\n")
end
local function readFile(p) local f = io.open(package.path:match("^(.-)/%?%.lua") .. "/" .. p, "rb"); if not f then return nil end local s = f:read("*a"); f:close(); return s end

function SCENARIO()
  wear(S, 0.5, 64, 0.5, 270)
  tick(2); snap("idle")
  say(S, "!nav record"); tick()
  for x = 1, 20 do wear(S, x + 0.5, 64, 0.5, 270); tick() end
  for z = 1, 12 do wear(S, 20.5, 64, z + 0.5, 0); tick() end
  snap("recording")
  say(S, "!nav edit on"); tick(); snap("rec+edit")
  say(S, "!nav stop"); tick(2)
  say(S, "!dest Storage"); tick(2)
  wear(S, 0.5, 64, 0.5, 270)
  say(S, "!nav storage"); tick(2); snap("navigating")
  say(S, "!nav edit off"); tick(1)
  wear(S, 0.5, 64, 40.5, 180); tick(2); snap("far from graph")
  wait(7); snap("toasts expired")
  say(S, "!nav status"); tick(1); say(S, "!nav list"); tick(1); snap("three toasts")
  say(S, "!nav off"); tick(2)
  wear(S, 10.5, 64, 0.5, 270)
  say(S, "!base set 60"); tick(2)
  say(S, "!radar demo"); tick(2); snap("radar demo")
  wait(9); snap("radar alert")
  say(S, "!radar demo off"); tick(2)
  wait(7); snap("end")
  local text = table.concat(snaps, "\n") .. "\n"
  if rawget(_G, "HUD_DUMP_ONLY") then
    local f = io.open(package.path:match("^(.-)/%?%.lua") .. "/hud_dump.txt", "wb"); f:write(text); f:close()
    print("dumped " .. #snaps .. " snapshots")
    return
  end
  local golden = readFile("hud_golden.txt")
  check("golden file present", golden ~= nil)
  if not golden then return end
  local gs = {}
  for line in golden:gmatch("([^\n]*)\n") do
    if line:sub(1, 3) == "== " then gs[#gs + 1] = line else gs[#gs] = gs[#gs] .. "\n" .. line end
  end
  check("same number of snapshots", #gs == #snaps, #gs .. " vs " .. #snaps)
  for i, s in ipairs(snaps) do
    local label = s:match("^== ([^\n]*)")
    check("HUD identical to before: " .. label, s == gs[i], "\n--- now:\n" .. s .. "\n--- before:\n" .. tostring(gs[i]))
  end
end
function POST()
  print(("SCENARIO: %d passed, %d failed"):format(PASS, FAIL))
end
