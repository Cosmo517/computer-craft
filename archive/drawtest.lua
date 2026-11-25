-- CC: AR drawing capability tests (for the Base HUD / navigation plan).
-- Run next to an AR Controller while wearing linked goggles:   drawtest
-- Answers and timings are saved to drawtest_results.txt (so Claude can read them).

local ar = peripheral.find("ar_controller")
assert(ar, "No ar_controller found. Place the controller next to this computer.")
local arName = peripheral.getName(ar)
local RESULTS = "drawtest_results.txt"

local function ms() return os.epoch("utc") end

local function log(s)
  local f = fs.open(RESULTS, "a")
  f.writeLine(s)
  f.close()
end

local function ask(q)
  write("  ? " .. q .. " ")
  local a = read()
  log("  Q: " .. q)
  log("  A: " .. a)
  return a
end

local function wait(msg)
  write("  " .. (msg or "Press Enter when ready...") .. " ")
  read()
end

local function header(n, title, how)
  print()
  print(("== TEST %s: %s"):format(n, title))
  log(("\n== TEST %s: %s"):format(n, title))
  if how then print("  " .. how) end
end

local function reset()
  ar.clear()
  ar.update()
  sleep(0.3)
end

-- Position helpers, relative to where the wearer stands and looks (horizontally).
local function frame()
  local w = ar.getWearers()[1]
  assert(w, "No linked goggles are being worn.")
  local lx, lz = w.lookX, w.lookZ
  local len = math.sqrt(lx * lx + lz * lz)
  if len < 0.01 then
    lx, lz, len = -math.sin(math.rad(w.yaw)), math.cos(math.rad(w.yaw)), 1
  end
  lx, lz = lx / len, lz / len
  local rx, rz = -lz, lx
  local fy = math.floor(w.y + 0.01)
  local f = { w = w, fy = fy }
  -- relative to the floor under the player's feet
  function f.at(fwd, side, up)
    return w.x + lx * fwd + rx * side, fy + up, w.z + lz * fwd + rz * side
  end
  -- relative to eye height
  function f.eye(fwd, side, up)
    return w.x + lx * fwd + rx * side, w.eyeY + up, w.z + lz * fwd + rz * side
  end
  return f
end

local function box(id, color, x, y, z, s)
  local c = {}
  for i = 0, 7 do
    c[i] = { x + (i % 2) * s, y + (math.floor(i / 2) % 2) * s, z + math.floor(i / 4) * s }
  end
  local edges = { {0,1},{2,3},{4,5},{6,7}, {0,2},{1,3},{4,6},{5,7}, {0,4},{1,5},{2,6},{3,7} }
  for i, e in ipairs(edges) do
    local a, b = c[e[1]], c[e[2]]
    ar.drawLine3D(id .. i, color, a[1], a[2], a[3], b[1], b[2], b[3])
  end
end

---------------------------------------------------------------------------
-- 1. API surface and call cost (automatic)
---------------------------------------------------------------------------
local function t1()
  header(1, "API surface and call cost", "Automatic. Measures how long each peripheral call takes.")
  local m = peripheral.getMethods(arName)
  table.sort(m)
  print("  Methods: " .. table.concat(m, ", "))
  log("methods: " .. table.concat(m, ", "))
  reset()
  local function time(label, n, fn)
    local t = ms()
    for i = 1, n do fn(i) end
    local per = (ms() - t) / n
    print(("  %-12s %7.1f ms/call (%d calls)"):format(label, per, n))
    log(("%s: %.1f ms/call (n=%d)"):format(label, per, n))
  end
  time("getWearers", 10, function() ar.getWearers() end)
  time("drawLine3D", 20, function(i) ar.drawLine3D("t" .. i, 0xFFFFFFFF, 0, 0, 0, 1, 1, 1) end)
  time("setPosition", 20, function(i) ar.setPosition("t" .. i, 0, 0, 0) end)
  time("setColor", 20, function(i) ar.setColor("t" .. i, 0xFFFF0000) end)
  time("update", 5, function() ar.update() end)
  time("delete", 20, function(i) ar.delete("t" .. i) end)
  print("  (~50 ms/call means every call waits for a server tick, so large batches are slow)")
  reset()
end

---------------------------------------------------------------------------
-- 2. Through walls / through the ground
---------------------------------------------------------------------------
local function t2()
  header(2, "Do 3D elements show through walls and ground?",
    "Stand 1 block from a solid wall/cliff and face it, with 3+ blocks of stone or rooms behind it. Underground facing a stone face is ideal.")
  wait()
  local f = frame()
  reset()
  local ax, ay, az = f.eye(0.5, 0, -0.6)
  local bx, by, bz = f.eye(14, 0, -0.6)
  ar.drawLine3D("beam", 0xFF00FF00, ax, ay, az, bx, by, bz)
  for i, d in ipairs({ 3, 6, 10 }) do
    local x, y, z = f.eye(d, -2, 0)
    ar.drawText3D("txt" .. i, 0xFFFFFF00, x, y, z, 0, 0, 1, "TEXT " .. d, true)
    ar.setBillboard("txt" .. i, true)
    x, y, z = f.eye(d, 0, 1)
    ar.drawItemIcon3D("itm" .. i, x, y, z, 0, 0, 1, "minecraft:diamond")
    ar.setBillboard("itm" .. i, true)
    local x1, y1, z1 = f.eye(d, 2, -1)
    local x2, y2, z2 = f.eye(d, 2, 1)
    ar.drawLine3D("pil" .. i, 0xFFFF0000, x1, y1, z1, x2, y2, z2)
  end
  ar.update()
  print("  Green beam straight ahead. At 3, 6 and 10 blocks: yellow text (left), diamond (above), red vertical line (right).")
  ask("Which are visible THROUGH the wall? (e.g. 'beam yes, text no, diamond yes, red no', or 'all' / 'none')")
  ask("Is the beam hidden only where it passes inside the wall, hidden completely, or fully visible?")

  reset()
  print("  Now stand on solid ground and look straight DOWN.")
  wait()
  f = frame()
  reset()
  for i, d in ipairs({ 2, 5, 9 }) do
    local x, y, z = f.at(0, 0, -d)
    ar.drawItemIcon3D("dn" .. i, x, y, z, 0, 0, 1, "minecraft:diamond_ore")
    ar.setBillboard("dn" .. i, true)
    ar.drawText3D("dnt" .. i, 0xFF00FFFF, x + 1, y, z, 0, 0, 1, d .. " below", true)
    ar.setBillboard("dnt" .. i, true)
    ar.drawLine3D("dc" .. i, 0xFFFFFFFF, x - 0.5, y, z, x + 0.5, y, z)
  end
  ar.update()
  ask("Can you see the ore item, text and white line 2, 5 and 9 blocks BELOW you through the ground?")
  reset()
end

---------------------------------------------------------------------------
-- 3. Distance and size
---------------------------------------------------------------------------
local function t3()
  header(3, "Visibility and text size vs distance",
    "Stand in the open facing a long clear direction. Things are placed up to 200 blocks away (chunks must be loaded).")
  wait()
  local f = frame()
  reset()
  for i, d in ipairs({ 10, 25, 50, 100, 200 }) do
    local x1, y1, z1 = f.eye(d, 0, -3)
    local x2, y2, z2 = f.eye(d, 0, 3)
    ar.drawLine3D("p" .. i, 0xFFFF4040, x1, y1, z1, x2, y2, z2)
    local x, y, z = f.eye(d, -1.5, 0)
    ar.drawText3D("s" .. i, 0xFFFFFFFF, x, y, z, 0, 0, 1, tostring(d), true)
    ar.setBillboard("s" .. i, true)
    x, y, z = f.eye(d, 1.5, 0)
    ar.drawText3D("b" .. i, 0xFFFFFF00, x, y, z, 0, 0, 4, d .. " BIG", true)
    ar.setBillboard("b" .. i, true)
    x, y, z = f.eye(d, 4, 0)
    ar.drawItemIcon3D("m" .. i, x, y, z, 0, 0, 1, "minecraft:diamond")
    ar.setBillboard("m" .. i, true)
  end
  ar.update()
  print("  At 10/25/50/100/200 blocks: red pillar, white size-1 text (left), yellow size-4 text, diamond (right).")
  ask("Farthest distance where the RED PILLAR is visible?")
  ask("Farthest distance where the small white text is readable?")
  ask("Farthest distance where the yellow BIG text is readable?")
  ask("Farthest distance where the diamond is visible?")
  ask("Do things fade/shrink/pop out at some distance? Anything missing at 200?")
  reset()
end

---------------------------------------------------------------------------
-- 4. Lines on the floor
---------------------------------------------------------------------------
local function t4()
  header(4, "Lines lying on the floor (z-fighting, thickness)",
    "Stand on a flat FULL-block floor with ~15 clear blocks ahead. Look down the floor in front of you.")
  wait()
  local f = frame()
  reset()
  local offs = { 0, 0.02, 0.1, 0.25, 0.5 }
  local cols = { 0xFFFF0000, 0xFFFF8000, 0xFFFFFF00, 0xFF00FF00, 0xFF00FFFF }
  for i, o in ipairs(offs) do
    local x1, y1, z1 = f.at(1.5, (i - 3) * 1.5, o)
    local x2, y2, z2 = f.at(16, (i - 3) * 1.5, o)
    ar.drawLine3D("fl" .. i, cols[i], x1, y1, z1, x2, y2, z2)
  end
  ar.update()
  print("  Left to right: red +0, orange +0.02, yellow +0.1, green +0.25, cyan +0.5 above the floor.")
  ask("Which lines are visible and solid? Any that flicker / look dotted or broken (z-fighting)?")
  ask("How thick do lines look (hairline / 2-3 px / thick)? Same near you and far away?")
  ask("Do they look fine when you walk along and view them from the side or at a low angle?")
  reset()
end

---------------------------------------------------------------------------
-- 5. Alpha
---------------------------------------------------------------------------
local function t5()
  header(5, "Translucency (alpha) on 3D elements", "Face open space.")
  wait()
  local f = frame()
  reset()
  local alphas = { 0xFF, 0xC0, 0x80, 0x40, 0x18 }
  for i, a in ipairs(alphas) do
    local x1, y1, z1 = f.eye(5, (i - 3) * 1.2, -1)
    local x2, y2, z2 = f.eye(5, (i - 3) * 1.2, 1)
    ar.drawLine3D("al" .. i, a * 0x1000000 + 0xFFFFFF, x1, y1, z1, x2, y2, z2)
    local x, y, z = f.eye(5, (i - 3) * 1.2, 1.4)
    ar.drawText3D("at" .. i, a * 0x1000000 + 0xFFFFFF, x, y, z, 0, 0, 1, string.format("%02X", a), true)
    ar.setBillboard("at" .. i, true)
  end
  ar.update()
  print("  White lines and text with alpha FF, C0, 80, 40, 18 (left to right).")
  ask("Do the lines get progressively fainter? Which is the faintest you can still see?")
  ask("Same question for the text.")
  reset()
end

---------------------------------------------------------------------------
-- 6. Wireframe boxes
---------------------------------------------------------------------------
local function t6()
  header(6, "Wireframe boxes made of 12 lines", "Face open space.")
  wait()
  local f = frame()
  reset()
  local x, y, z = f.eye(4, -0.5, -0.5)
  box("b1_", 0xFFFFFFFF, x, y, z, 1)
  x, y, z = f.eye(9, 2, -1)
  box("b2_", 0xFFFFFF00, x, y, z, 3)
  ar.update()
  print("  A 1x1x1 white box 4 blocks ahead and a 3x3x3 yellow box 9 blocks ahead to the right.")
  ask("Do both look like clean wireframe cubes (corners joined, all edges visible, all 12 present)?")
  reset()
end

---------------------------------------------------------------------------
-- 7. Many lines
---------------------------------------------------------------------------
local function t7()
  header(7, "Stress: many lines",
    "Open space. For each step answer: y = smooth, n = laggy, x = lines missing or glitchy, q = stop.")
  wait()
  local f = frame()
  local cx, cy, cz = f.eye(6, 0, 0)
  for _, n in ipairs({ 10, 50, 100, 250, 500, 1000, 2000 }) do
    ar.clear()
    local t0 = ms()
    local ok, err = pcall(function()
      for i = 1, n do
        local a = (i / n) * math.pi * 2
        local h = ((i % 7) - 3) * 0.4
        ar.drawLine3D("L" .. i, (i % 2 == 0) and 0xFF00FF00 or 0xFF00FFFF,
          cx + 1.5 * math.cos(a), cy + h, cz + 1.5 * math.sin(a),
          cx + 3 * math.cos(a), cy + h, cz + 3 * math.sin(a))
      end
    end)
    local tDraw = ms() - t0
    if not ok then
      print("  ERROR at N=" .. n .. ": " .. tostring(err))
      log(("N=%d ERROR %s"):format(n, tostring(err)))
      break
    end
    local t1_ = ms()
    local ok2, err2 = pcall(ar.update)
    local tUpd = ms() - t1_
    print(("  N=%d  draw calls %d ms, update %d ms%s"):format(n, tDraw, tUpd, ok2 and "" or (" ERROR " .. tostring(err2))))
    log(("N=%d draw=%dms update=%dms ok=%s"):format(n, tDraw, tUpd, tostring(ok2)))
    sleep(2)
    local a = ask(("N=%d: y/n/x/q ?"):format(n))
    if a:sub(1, 1):lower() == "q" then break end
  end
  reset()
end

---------------------------------------------------------------------------
-- 8. Mixed load and update cost
---------------------------------------------------------------------------
local function t8()
  header(8, "Mixed load: 50 billboard texts + 50 item models + 100 lines, then 10 s of updates",
    "Open space.")
  wait()
  local f = frame()
  reset()
  local cx, cy, cz = f.eye(8, 0, 0)
  local function p(i, r) -- scatter on a spiral
    local a = i * 2.4
    return cx + r * math.cos(a) * (i % 10) / 4, cy + ((i % 5) - 2) * 0.5, cz + r * math.sin(a) * (i % 10) / 4
  end
  for i = 1, 50 do
    local x, y, z = p(i, 1)
    ar.drawText3D("mt" .. i, 0xFFFFFFFF, x, y, z, 0, 0, 1, "T" .. i, true)
    ar.setBillboard("mt" .. i, true)
    x, y, z = p(i + 50, 1)
    ar.drawItemIcon3D("mi" .. i, x, y, z, 0, 0, 1, "minecraft:diamond")
    ar.setBillboard("mi" .. i, true)
  end
  for i = 1, 100 do
    local x, y, z = p(i + 100, 1)
    ar.drawLine3D("ml" .. i, 0xFF00FF00, x, y, z, x, y + 0.7, z)
  end
  ar.update()
  sleep(2)
  ask("With all 200 elements shown: smooth (y), laggy (n) or glitchy (x)?")

  print("  Now moving 20 texts and updating every 0.5 s for 10 s...")
  local cycles, tot, worst = 0, 0, 0
  local t0 = ms()
  while ms() - t0 < 10000 do
    local a = ms()
    for i = 1, 20 do
      local x, y, z = p(i, 1)
      ar.setPosition("mt" .. i, x, y + 0.3 * math.sin(cycles + i), z)
    end
    ar.update()
    local dt = ms() - a
    tot = tot + dt
    if dt > worst then worst = dt end
    cycles = cycles + 1
    sleep(0.5)
  end
  print(("  %d cycles, avg %.0f ms, worst %d ms per cycle (20 setPosition + update)"):format(cycles, tot / cycles, worst))
  log(("moving 20 texts: %d cycles, avg %.0f ms, worst %d ms"):format(cycles, tot / cycles, worst))
  ask("During the updates: smooth (y), stuttering (n), flickering (x)?")
  reset()
end

---------------------------------------------------------------------------
-- 9. Tracking latency
---------------------------------------------------------------------------
local function track(label, delay, secs)
  print(("  Run '%s' for %d s: WALK FORWARD and TURN your head. Starting in 3 s..."):format(label, secs))
  sleep(3)
  local t0, iters, tot = ms(), 0, 0
  while ms() - t0 < secs * 1000 do
    local a = ms()
    local w = ar.getWearers()[1]
    if w then
      local function pt(d)
        return w.x + w.lookX * d, w.eyeY - 0.4 + w.lookY * d, w.z + w.lookZ * d
      end
      local x1, y1, z1 = pt(2)
      local x2, y2, z2 = pt(3.5)
      ar.drawLine3D("ptr", 0xFF00FF00, x1, y1, z1, x2, y2, z2)
      local x, y, z = pt(4.5)
      ar.drawText3D("ptx", 0xFFFFFFFF, x, y, z, 0, 0, 1, "HERE", true)
      ar.setBillboard("ptx", true)
      ar.update()
    end
    iters = iters + 1
    tot = tot + (ms() - a)
    sleep(delay)
  end
  local per = secs > 0 and iters / secs or 0
  print(("  %.1f loops/s, %.0f ms of work per loop"):format(per, tot / math.max(iters, 1)))
  log(("%s: %.1f loops/s, %.0f ms work per loop"):format(label, per, tot / math.max(iters, 1)))
end

local function t9()
  header(9, "Tracking latency: does an overlay glued to your view keep up?",
    "A green line and 'HERE' stay 2-4 blocks in front of your view. A red pillar marks a fixed world spot as reference.")
  wait()
  local f = frame()
  reset()
  local x1, y1, z1 = f.eye(8, 0, -3)
  local x2, y2, z2 = f.eye(8, 0, 3)
  ar.drawLine3D("ref", 0xFFFF0000, x1, y1, z1, x2, y2, z2)
  ar.update()
  track("max rate (sleep 0)", 0, 10)
  ask("Did the green line trail BEHIND your view when turning/walking? How far (none / a bit / a lot)?")
  track("fast (sleep 0.25)", 0.25, 10)
  ask("Same question. Was it still usable?")
  track("nav rate (sleep 0.5)", 0.5, 10)
  ask("Same question. Would this be OK for a route line that is anchored in the WORLD (not your view)?")
  reset()
end

---------------------------------------------------------------------------
-- 10. Two wearers
---------------------------------------------------------------------------
local function t10()
  header(10, "Two wearers on one controller (optional, needs a friend)",
    "Have a second player link goggles to this controller and wear them. Skip with Enter if you can't.")
  local a = ask("Run this test? (y/n)")
  if a:sub(1, 1):lower() ~= "y" then return end
  reset()
  local t0 = ms()
  print("  Running 30 s: every wearer gets a name tag over their head; a 2D list shows all names.")
  while ms() - t0 < 30000 do
    local ws = ar.getWearers()
    local names = {}
    for i, w in ipairs(ws) do
      names[#names + 1] = w.name
      ar.drawText3D("nm" .. i, 0xFFFFFF00, w.x, w.y + 2.4, w.z, 0, 0, 1, w.name, true)
      ar.setBillboard("nm" .. i, true)
    end
    ar.drawText2D("who", 0xFFFFFFFF, 10, 10, "Wearers (" .. #ws .. "): " .. table.concat(names, ", "), false)
    ar.update()
    sleep(0.5)
  end
  ask("Did both players see the same frame (same 2D list)? Did each see the other's name tag?")
  reset()
end

---------------------------------------------------------------------------
-- 11. Range and chunk unloading
---------------------------------------------------------------------------
local function t11()
  header(11, "Range and chunk unloading",
    "Walk (or fly / teleport) away from the computer: 100, 200, 400+ blocks. Optionally change dimension. Hold Ctrl+T to stop.")
  wait()
  local f = frame()
  local start = f.w
  reset()
  ar.drawText2D("rng", 0xFFFFFFFF, 10, 10, "starting", false)
  ar.drawLine3D("home", 0xFFFF0000, start.x, start.y, start.z, start.x, start.y + 40, start.z)
  ar.drawText3D("homet", 0xFFFFFF00, start.x, start.y + 42, start.z, 0, 0, 3, "HOME", true)
  ar.setBillboard("homet", true)
  ar.update()
  local maxd, n = 0, 0
  local ok, err = pcall(function()
    while true do
      local w = ar.getWearers()[1]
      n = n + 1
      if w then
        local d = math.sqrt((w.x - start.x) ^ 2 + (w.z - start.z) ^ 2)
        if d > maxd then maxd = d end
        ar.setText("rng", ("tick %d  distance %.0f"):format(n, d))
      else
        ar.setText("rng", "tick " .. n .. "  no wearer")
      end
      ar.update()
      sleep(1)
    end
  end)
  log(("max distance %.0f, loop ended: %s"):format(maxd, tostring(err)))
  print(("  Max distance reached: %.0f"):format(maxd))
  ask("At what distance did the 2D counter stop updating or the HOME pillar disappear (or 'never')?")
  ask("In the other dimension (if tried), did the overlay still work?")
  reset()
end

---------------------------------------------------------------------------
-- Menu
---------------------------------------------------------------------------
local tests = {
  { 1, "API surface and call timing (auto)", t1 },
  { 2, "3D through walls and ground (x-ray)", t2 },
  { 3, "Visibility and text size vs distance", t3 },
  { 4, "Lines on the floor (z-fighting, thickness)", t4 },
  { 5, "Translucency (alpha) on 3D", t5 },
  { 6, "Wireframe boxes", t6 },
  { 7, "Stress: many lines", t7 },
  { 8, "Mixed load + update cost", t8 },
  { 9, "Tracking latency", t9 },
  { 10, "Two wearers (optional)", t10 },
  { 11, "Range / chunk unloading", t11 },
}

print("CC: AR draw tests. Results saved to " .. RESULTS)
if #ar.getWearers() == 0 then
  print("WARNING: no linked goggles worn. Link them (right-click the controller) and wear them first.")
end
for _, t in ipairs(tests) do print(("  %2d  %s"):format(t[1], t[2])) end
print("Type numbers separated by spaces (e.g. '1 2 3'), 'all', or 'q'.")
write("> ")
local line = read()
if line == "q" or line == "" then return end

local chosen = {}
if line == "all" then
  for _, t in ipairs(tests) do chosen[#chosen + 1] = t end
else
  for num in line:gmatch("%d+") do
    for _, t in ipairs(tests) do
      if t[1] == tonumber(num) then chosen[#chosen + 1] = t end
    end
  end
end

log("\n---------- run " .. os.date("%Y-%m-%d %H:%M") .. " ----------")
for _, t in ipairs(chosen) do
  local ok, err = pcall(t[3])
  if not ok then
    print("  TEST ERROR: " .. tostring(err))
    log("TEST " .. t[1] .. " ERROR: " .. tostring(err))
    if tostring(err):find("Terminated") then break end
  end
end
pcall(reset)
print()
print("Done. Results are in " .. RESULTS)
