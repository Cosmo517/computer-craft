-- spruce_test.lua: the "Sim" acceptance criteria S2-S12 of
-- docs/features/tree-farm-spruce.md section 10, on tfsim.lua.
-- Run with tree_farm/tests/run.py (sets ROOT, ONLY, ENGINE). S1 is run.py
-- itself (this file, tree_farm_test.lua and updater/tests/run.py).
local ROOT = assert(ROOT, "run through tree_farm/tests/run.py")
local S = dofile(ROOT .. "/tree_farm/tests/sim/tfsim.lua")
local OLOG, OLEAVES, OSAP = S.SPECIES.oak.log, S.SPECIES.oak.leaves, S.SPECIES.oak.sapling
local SLOG, SLEAVES, SSAP = S.SPECIES.spruce.log, S.SPECIES.spruce.leaves, S.SPECIES.spruce.sapling
local STICK, COBBLE, DIRT = "minecraft:stick", "minecraft:cobblestone", "minecraft:dirt"

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then
        pass = pass + 1
        print("PASS " .. name)
    else
        fail = fail + 1
        print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
    end
end

local wanted = {}
for w in tostring(ONLY or ""):gmatch("[^,]+") do wanted[w] = true end
local function want(id) return next(wanted) == nil or wanted[id] end

local function readHost(p)
    local f = assert(io.open(ROOT .. "/" .. p, "rb"))
    local x = f:read("*a"); f:close()
    return x
end
local OLD = readHost("tree_farm/tests/fixtures/tree_farm_4b9e7a2.lua") -- the program at commit 4b9e7a2
local NEW = readHost("tree_farm/tree_farm.lua")

local FAST = "return { plantDelay = 2, harvestDelay = 2 }"

-- A farm with the turtle at home (as tree_farm_test.lua's farm()). o: species
-- (default oak), old (run the 4b9e7a2 program), N, L, facing, fuel, logs (in
-- slot 1, own species), saplings (own species, in the left chest), state,
-- cfg, basehub, trees, ceiling, computerId, keepCmdLog.
local function farm(o)
    o = o or {}
    local s = S.new(o)
    local cfg = o.cfg
    if cfg == nil then cfg = FAST end
    s:install({ cfg = cfg, basehub = o.basehub })
    if o.old then s.disk:put("tree_farm.lua", OLD) end
    s:buildFarm({ N = o.N or 2, L = o.L or 3, facing = o.facing or "north", home = o.home, ceiling = o.ceiling })
    if o.logs ~= 0 then s:give(1, s.sp.log, o.logs or 64) end
    s.turtle.fuel = o.fuel or 500
    local left = s:chestF(-1, 0)
    local n, i = o.saplings or 128, 1
    while n > 0 do
        s:chestPut(left, i, s.sp.sapling, math.min(64, n))
        n = n - 64
        i = i + 1
    end
    for _, t in ipairs(o.trees or {}) do s:tree(t[1], t[2], t[3], t.opt) end
    if o.state ~= false then s:presetup(o.state) end
    return s
end
local function sfarm(o) o = o or {}; o.species = o.species or "spruce"; return farm(o) end
local function setupFarm(o)
    o.state = false
    local s = farm(o)
    for _, l in ipairs(o.inputs or {}) do s.inputs[#s.inputs + 1] = l end
    return s
end

local function phaseSeen(s, ph, from)
    for i = from or 1, #s.stateLog do if s.stateLog[i].phase == ph then return i end end
end
local function seq(s, list, from)
    local i = from or 1
    for _, ph in ipairs(list) do
        local j = phaseSeen(s, ph, i)
        if not j then return false end
        i = j + 1
    end
    return true
end
local function untilPhase(ph) return function(s) return phaseSeen(s, ph) ~= nil end end
local CYCLE = { "wait_plant", "plant", "wait_harvest", "harvest" }
local function untilCycle(s) return seq(s, CYCLE) end
local function untilWaiting(s) return s.nextSeen ~= nil end
local function untilSaved(s) return s.disk:get("tree_farm_setup") ~= nil and s:state() ~= nil end
local function waitInput(s) return s.waitingForInput and #s.inputs == 0 end
local function flat(s) return (s:screenText():gsub("%s+", " ")) end
local function report(s)
    return ("result=%s err=%s t=%.0f cmds=%d viol=%s"):format(tostring(s.result), tostring(s.err), s.time, s.cmds,
        tostring(s.violations[1]))
end
local function clean(s, name)
    check(name .. ": breaks only its own species' logs and leaves, stays on the farm", #s.violations == 0, s.violations[1])
    check(name .. ": screen fits 39 x 13", #s.overflow == 0, s.overflow[1])
end
local function refills(s)
    local n = 0
    for _, e in ipairs(s.stateLog) do if e.returning == "refill" then n = n + 1 end end
    return n
end
local function treeSquares(s)
    local r = {}
    for u = 0, s.farm.W do for v = 0, s.farm.D do if s:isTree(u, v) then r[#r + 1] = { u, v } end end end
    return r
end
local function unplanted(u, v) return u % 3 == 2 and v % 2 == 0 end
local function everCond(s, key)
    for _, r in ipairs(s.sent) do
        local m = r.msg
        if r.ch == 4210 and type(m) == "table" and m.conds and m.conds[key] then return m.conds[key] end
    end
end

-- Deterministic text of any value (sorted keys), for byte-for-byte comparisons.
local function dump(v, out)
    local t = type(v)
    if t == "table" then
        local keys = {}
        for k in pairs(v) do keys[#keys + 1] = k end
        table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
        out[#out + 1] = "{"
        for _, k in ipairs(keys) do
            out[#out + 1] = tostring(k) .. "="
            dump(v[k], out)
            out[#out + 1] = ","
        end
        out[#out + 1] = "}"
    elseif t == "string" then out[#out + 1] = string.format("%q", v)
    else out[#out + 1] = tostring(v) end
    return out
end
local function ser(v) return table.concat(dump(v, {})) end

local Hub = dofile(ROOT .. "/status_hub/hublib.lua")

------------------------------------------------------------------------------
-- S2: oak on the 4b9e7a2 program and on this one: identical command log,
-- screen lines, printed output, hub messages and saved files.
------------------------------------------------------------------------------
-- Setup answers: one list per pass; the new program first gets "" (Enter: the
-- default farm type) at the start of each pass.
local function passes(old, ...)
    local r = {}
    for _, p in ipairs({ ... }) do
        if not old then r[#r + 1] = "" end
        for _, x in ipairs(p) do r[#r + 1] = x end
    end
    return r
end
-- The new setup's added lines (farm type question, farm type line), removed to
-- compare the rest of the printed output with the old program's.
local function oldPrinted(text)
    text = text:gsub("Farm type %(1 oak, 2 spruce%) %[1%]: \n", "")
    text = text:gsub("Oak farm %(I hold no sapling%)%.\n", ""):gsub("Oak farm%.\n", "")
    return text
end

local function trace(s)
    local files = {}
    for k, v in pairs(s.disk.files) do if k ~= "tree_farm.lua" then files[k] = v end end
    local seen = {}
    for k in pairs(s.seen) do seen[#seen + 1] = k end
    table.sort(seen)
    return { cmds = s.cmdLog, seen = seen, rows = s:screen(), printed = table.concat(s.printed), sent = s.sent, files = files,
        result = s.result, err = s.err, time = s.time, inv = s.turtle.inv, fuel = s.turtle.fuel }
end
local function firstDiff(a, b)
    for _, k in ipairs({ "result", "err", "time", "fuel", "inv", "files", "printed", "rows", "seen", "sent" }) do
        if ser(a[k]) ~= ser(b[k]) then return k end
    end
    local n = math.max(#a.cmds, #b.cmds)
    for i = 1, n do
        if ser(a.cmds[i]) ~= ser(b.cmds[i]) then return "command " .. i .. ": " .. ser(a.cmds[i]) .. " vs " .. ser(b.cmds[i]) end
    end
end

-- scenario(old) returns the sim after running it.
local function sameAsOld(name, scenario)
    local a, b = scenario(true), scenario(false)
    local ta, tb = trace(a), trace(b)
    tb.printed = oldPrinted(tb.printed)
    local d = firstDiff(ta, tb)
    check("S2 " .. name .. ": identical to the 4b9e7a2 program (" .. #ta.cmds .. " commands, " .. #ta.sent
        .. " hub messages)", d == nil and #ta.cmds > 0, d)
    return a, b
end

local REBOOT_TREES = { { 1, 1, 3 }, { 2, 2, 4 }, { 4, 3, 2 }, { 5, 1, 5 } }

if want("S2") then
    -- setup, then a full cycle; with an oak sapling held and with none held
    for _, held in ipairs({ true, false }) do
        sameAsOld("setup + full cycle, " .. (held and "oak sapling held" or "no sapling held"), function(old)
            local s = setupFarm({ old = old, trees = REBOOT_TREES, inputs = passes(old, { "2", "3", "n" }, { "", "", "y" }) })
            if held then s:give(2, OSAP, 10) end
            s:boot({ untilFn = untilCycle })
            return s
        end)
    end
    sameAsOld("setup with an empty tank, then a run", function(old)
        local s = setupFarm({ old = old, fuel = 0, logs = 0, inputs = passes(old, { "2", "3" }) })
        s:at(30, function(x) x:give(1, OLOG, 64); x.inputs[#x.inputs + 1] = ""; x.inputs[#x.inputs + 1] = "y"; x:queueEvent("key", 28, false) end)
        s:boot({ untilFn = untilPhase("wait_plant") })
        return s
    end)
    sameAsOld("tree_farm setup on a set-up oak turtle", function(old)
        local s = farm({ old = old, trees = REBOOT_TREES })
        s.inputs = passes(old, { "2", "3", "y" })
        s:boot({ args = { "setup" }, untilFn = untilPhase("wait_plant") })
        return s
    end)
    sameAsOld("full cycle from home", function(old)
        local s = farm({ old = old, trees = REBOOT_TREES })
        s:setF(4, 1, 0, DIRT)
        s:boot({ untilFn = untilCycle })
        return s
    end)
    sameAsOld("no saplings, then out of saplings after the restock", function(old)
        local s = farm({ old = old, state = { phase = "plant" }, saplings = 3 })
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 40 end })
        return s
    end)
    sameAsOld("ran short after the one restock", function(old)
        local s = farm({ old = old, state = { phase = "plant" }, saplings = 3 })
        s.onCommand = function(sim, e)
            if e.name == "place" and not sim.restocked then
                sim.restocked = true
                sim:chestPut(sim:chestF(-1, 0), 5, OSAP, 1)
            end
        end
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 40 end })
        return s
    end)
    sameAsOld("out of fuel and low fuel at home", function(old)
        local s = farm({ old = old, fuel = 20, logs = 0 })
        s:at(60, function(x) x.turtle.fuel = 100 end)
        s:at(120, function(x) x:give(1, OLOG, 64) end)
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_plant") and x.time > 150 end })
        return s
    end)
    sameAsOld("blocked, sticks in the chest, left chest gave a spruce sapling", function(old)
        local s = farm({ old = old, trees = { { 1, 1, 4 } }, saplings = 0 })
        local left = s:chestF(-1, 0)
        s:chestPut(left, 1, SSAP, 5); s:chestPut(left, 2, OSAP, 64)
        s:give(6, STICK, 3); s:give(7, SLOG, 4)
        s:setF(0, 2, 0, SLEAVES)
        s:at(40, function(x) x:setF(0, 2, 0, nil) end)
        s:boot({ untilFn = untilCycle })
        return s
    end)
    sameAsOld("Q mid-route, then restart", function(old)
        local s = farm({ old = old, trees = REBOOT_TREES })
        s.onCommand = function(sim, e) if e.name == "digUp" and not sim.q then sim.q = true; sim:pressQ() end end
        s:boot({})
        s.onCommand = nil
        s:boot({ untilFn = untilPhase("wait_plant") })
        return s
    end)
    sameAsOld("4 x 14 setup, harvest and plant", function(old)
        local s = setupFarm({ old = old, N = 4, L = 14, fuel = 0, inputs = passes(old, { "", "", "y" }),
            trees = { { 1, 1, 5 }, { 7, 9, 6 }, { 11, 14, 4 } } })
        s:give(2, OSAP, 64)
        s:boot({ untilFn = untilPhase("wait_harvest") })
        return s
    end)
end

------------------------------------------------------------------------------
-- S3: an update at any moment of an oak cycle on the old program
------------------------------------------------------------------------------
local STATE_KEYS = { phase = true, returning = true, waitLeft = true, tree = true, probeLogs = true, heading = true,
    skippedCells = true, restocked = true, trees = true, treesLast = true, planted = true, plantedLast = true, skipped = true }

if want("S3") then
    local base = farm({ old = true, trees = REBOOT_TREES })
    local setup0 = base.disk:get("tree_farm_setup")
    base:boot({ untilFn = untilCycle })
    local K = base.cmds
    check("S3: old program baseline cycle completes", untilCycle(base), report(base))
    local bad, runs = nil, 0
    for n = 1, K do
        for _, when in ipairs({ "before", "after" }) do
            local s = farm({ old = true, trees = REBOOT_TREES, keepCmdLog = false })
            local extra
            s.crashOnState = function(st)
                for k in pairs(st) do if not STATE_KEYS[k] then extra = extra or k end end
                return false
            end
            local r1 = s:boot({ untilFn = untilCycle, crashAt = { n = n, when = when } })
            s.disk:put("tree_farm.lua", NEW)
            -- keep watching the state written by the new program
            s.crashOnState = function(st)
                for k in pairs(st) do if not STATE_KEYS[k] then extra = extra or k end end
                return false
            end
            local r2 = (r1 == "crash") and s:boot({ untilFn = untilCycle }) or r1
            runs = runs + 1
            local why
            if r2 ~= "until" then why = "cycle not completed: " .. report(s)
            elseif #s.violations > 0 then why = s.violations[1]
            elseif s:logsInTreeSquares() > 0 then why = "logs left " .. select(2, s:logsInTreeSquares())
            elseif s.disk:get("tree_farm_setup") ~= setup0 then why = "setup file changed"
            elseif extra then why = "new state field " .. extra end
            if why and not bad then bad = ("cut %s command %d: %s"):format(when, n, why) end
        end
    end
    check(("S3: power cut before and after each of %d old-program commands (%d runs), new file, boot: completes the cycle, "
        .. "setup byte-identical, no new state field, no violation"):format(K, runs), bad == nil, bad)
end

------------------------------------------------------------------------------
-- S4: choosing the species at setup
------------------------------------------------------------------------------
local function savedSpecies(s) local st = s:readTable("tree_farm_setup"); return st and st.species, st end
local function allSrc(s, src)
    local other
    for _, m in ipairs(s:hubMessages()) do if m.msg.src ~= src then other = other or m.msg.src end end
    return #s:hubMessages() > 0 and other == nil, other
end

local Q1, Q2 = "Farm type (1 oak, 2 spruce) [1]: ", "Farm type (1 oak, 2 spruce) [2]: "
local NOTE_OAK = "Note: farm type is spruce, but I hold oak saplings. They go to the left chest.\n"
local NOTE_SPR = "Note: farm type is oak, but I hold spruce saplings. They go to the left chest.\n"
local function has(s, text) return s:output():find(text, 1, true) ~= nil end
local function count(s, text)
    local n, i = 0, 1
    while true do
        local j = s:output():find(text, i, true)
        if not j then return n end
        n, i = n + 1, j + 1
    end
end
local function confirmLine(line) return "facing north.\n" .. line .. "\nCorrect? (y/n): " end

if want("S4") then
    for _, slot in ipairs({ 1, 2, 3, 9, 16 }) do
        local name = "S4 spruce sapling in slot " .. slot .. ", Enter"
        local s = setupFarm({ inputs = { "", "2", "3", "y" } })
        s:give(slot, SSAP, 5)
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        local sp = savedSpecies(s)
        check(name .. ": default 2 offered", has(s, Q2), s:output():sub(1, 300))
        check(name .. ": saves species = \"spruce\"", r == "until" and sp == "spruce", tostring(sp) .. " " .. report(s))
        check(name .. ": shows Spruce farm. before Correct?", has(s, confirmLine("Spruce farm.")), s:output():sub(-200))
        check(name .. ": sends as spruce_farm", allSrc(s, "spruce_farm"))
        clean(s, name)
    end
    do
        local s = setupFarm({ inputs = { "", "2", "3", "y" } })
        local r = s:boot({ untilFn = untilSaved })
        local sp, st = savedSpecies(s)
        check("S4 no sapling, new turtle: default 1, saves no species field", r == "until" and st and sp == nil and has(s, Q1)
            and not s.disk:get("tree_farm_setup"):find("species", 1, true), report(s))
        check("S4 no sapling: shows the warning line", has(s, confirmLine("Oak farm (I hold no sapling).")), s:output():sub(-200))
    end
    do
        local s = setupFarm({ inputs = { "", "2", "3", "y" } })
        s:give(2, OSAP, 4)
        local r = s:boot({ untilFn = untilSaved })
        check("S4 oak sapling held: default 1, Oak farm., no warning, no note", r == "until" and savedSpecies(s) == nil and has(s, Q1)
            and has(s, confirmLine("Oak farm.")) and not has(s, "I hold no sapling") and not has(s, "Note: farm type"), s:output():sub(-200))
    end
    do
        local s = setupFarm({ inputs = { "1", "2", "3", "y" } })
        s:give(2, SSAP, 4)
        local r = s:boot({ untilFn = untilSaved })
        check("S4 spruce sapling held, 1 typed: oak wins, says so before Correct?", r == "until" and savedSpecies(s) == nil
            and has(s, "facing north.\n" .. NOTE_SPR .. "Oak farm.\nCorrect? (y/n): "), s:output():sub(-250))
    end
    do
        local s = setupFarm({ inputs = { "2", "2", "3", "y" }, saplings = 0 })
        s:give(2, OSAP, 4)
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        check("S4 oak sapling held, 2 typed: spruce wins, says so", r == "until" and savedSpecies(s) == "spruce"
            and has(s, "facing north.\n" .. NOTE_OAK .. "Spruce farm.\nCorrect? (y/n): "), s:output():sub(-250))
        check("S4 oak sapling held, 2 typed: the oak saplings go to the left chest", s:chestCount(s:chestF(-1, 0), OSAP) == 4
            and s:countT(OSAP) == 0)
        clean(s, "S4 2 typed")
    end
    do
        local s = setupFarm({ inputs = { "2", "2", "3", "y" } })
        local r = s:boot({ untilFn = untilSaved })
        check("S4 no sapling, 2 typed: spruce, no note, no warning", r == "until" and savedSpecies(s) == "spruce"
            and has(s, confirmLine("Spruce farm.")) and not has(s, "Note: farm type") and not has(s, "I hold no sapling"), s:output():sub(-200))
    end
    do
        local s = setupFarm({ inputs = { "3", "x", "0", "1.5", "2", "2", "3", "y" } })
        local r = s:boot({ untilFn = untilSaved })
        check("S4 bad farm type re-asked", r == "until" and savedSpecies(s) == "spruce"
            and count(s, "Please enter a whole number 1-2.") == 4, count(s, "Please enter a whole number 1-2."))
    end
    for _, typed in ipairs({ "", "1", "2" }) do
        local name = "S4 both kinds held, " .. (typed == "" and "Enter" or typed .. " typed")
        local s = setupFarm({ inputs = { typed, "2", "3", "y" } })
        s:give(2, OSAP, 5); s:give(7, SSAP, 2)
        local r = s:boot({ untilFn = untilSaved, maxTime = 600 })
        local spruce = typed == "2"
        check(name .. ": no wait, default 1, the number settles it", r == "until" and has(s, Q1) and not has(s, "Press Enter")
            and savedSpecies(s) == (spruce and "spruce" or nil), report(s))
        check(name .. ": names the other kind before Correct?", has(s, "facing north.\n" .. (spruce and NOTE_OAK or NOTE_SPR)
            .. (spruce and "Spruce farm." or "Oak farm.") .. "\nCorrect? (y/n): "), s:output():sub(-250))
    end
    do
        local s = setupFarm({ inputs = { "", "2", "3", "n", "", "2", "3", "y" } })
        s.onRead = function(sim) if not sim.added and #sim.inputs == 5 then sim.added = true; sim:give(5, SSAP, 3) end end
        local r = s:boot({ untilFn = untilSaved, maxTime = 600 })
        check("S4 n, add a spruce sapling, Enter, y: spruce", r == "until" and s.added and savedSpecies(s) == "spruce", report(s))
        check("S4 n, add: first pass oak with the warning, second pass default 2", has(s, "I hold no sapling).\nCorrect? (y/n): n\nSetup again.\n" .. Q2),
            s:output():sub(-400))
    end
    do
        local s = setupFarm({ inputs = { "", "2", "3", "n", "", "2", "3", "y" } })
        s:give(2, SSAP, 3)
        s.onRead = function(sim) if not sim.swapped and #sim.inputs == 5 then sim.swapped = true; sim:give(2, OSAP, 3) end end
        local r = s:boot({ untilFn = untilPhase("wait_plant"), maxTime = 3000 })
        local _, st = savedSpecies(s)
        check("S4 spruce, n, swap to an oak sapling, y: no species field", r == "until" and s.swapped and st and st.species == nil
            and not s.disk:get("tree_farm_setup"):find("species", 1, true), report(s))
        check("S4 spruce, n, oak: sends as tree_farm", allSrc(s, "tree_farm"))
        check("S4 spruce, n, oak: second pass default 1, Oak farm.", has(s, "Setup again.\n" .. Q1) and has(s, confirmLine("Oak farm.")))
        clean(s, "S4 swap to oak")
    end
    for _, ans in ipairs({ { "", "2", "3", "y" }, { "", "2", "3", "n", "", "2", "3", "y" } }) do
        local name = "S4 tree_farm setup on a spruce turtle, no sapling" .. (#ans > 4 and ", after an n" or "")
        local s = sfarm({ state = { phase = "wait_harvest", waitLeft = 900 } })
        local passes = #ans > 4 and 2 or 1
        s.inputs = { unpack(ans) }
        local r = s:boot({ args = { "setup" }, untilFn = untilSaved, maxTime = 600 })
        check(name .. ": stays spruce", r == "until" and savedSpecies(s) == "spruce", report(s))
        check(name .. ": default 2 and the Spruce line in every pass", count(s, Q2) == passes
            and count(s, confirmLine("Spruce farm.")) == passes, count(s, Q2))
    end
    do
        local s = sfarm({ state = { phase = "wait_harvest", waitLeft = 900 } })
        s:give(2, OSAP, 4)
        s.inputs = { "", "2", "3", "y" }
        local r = s:boot({ args = { "setup" }, untilFn = untilPhase("wait_plant"), maxTime = 3000 })
        check("S4 tree_farm setup on a spruce turtle with an oak sapling: default 1, becomes oak", r == "until" and savedSpecies(s) == nil
            and s:readTable("tree_farm_setup") ~= nil and has(s, Q1) and has(s, confirmLine("Oak farm.")), report(s))
        check("S4 ... and sends as tree_farm", allSrc(s, "tree_farm"))
    end
    do
        local s = sfarm({ state = { phase = "wait_harvest", waitLeft = 900 } })
        s.inputs = { "", "2", "3" }
        local r1 = s:boot({ args = { "setup" }, untilFn = waitInput, maxTime = 600 })
        check("S4 spruce rerun: waiting at Correct? with the line", r1 == "until" and has(s, confirmLine("Spruce farm.")))
        s.inputs = { "", "2", "3", "y" }
        local r2 = s:boot({ untilFn = untilSaved, maxTime = 600 })
        check("S4 spruce rerun rebooted before y, no sapling: default 1, not spruce", r2 == "until" and savedSpecies(s) == nil
            and s:readTable("tree_farm_setup") ~= nil and count(s, Q1) == 1, report(s))
        check("S4 rebooted rerun: shows the no-sapling warning", has(s, confirmLine("Oak farm (I hold no sapling).")))
    end
    do
        local s = farm({})
        s.inputs = { "", "2", "3", "y" }
        local r = s:boot({ args = { "setup" }, untilFn = untilSaved, maxTime = 600 })
        check("S4 oak rerun: default 1, oak, no field", r == "until" and savedSpecies(s) == nil and s:readTable("tree_farm_setup")
            and has(s, Q1) and not s:output():find("Spruce", 1, true), report(s))
    end
    for _, bad in ipairs({ '"birch"', "5", "true", '"Spruce"' }) do
        local s = farm({})
        s.disk:put("tree_farm_setup", (s.disk:get("tree_farm_setup"):gsub("^{", "{\n  species = " .. bad .. ",", 1)))
        assert(s.disk:get("tree_farm_setup"):find("species", 1, true))
        s.inputs = { "", "2", "3", "y" }
        local r = s:boot({ untilFn = function(x)
            local st = x:readTable("tree_farm_setup")
            return st and st.species == nil
        end, maxTime = 600 })
        check("S4 species = " .. bad .. " in the file: setup asked again", r == "until" and has(s, "Number of strips")
            and savedSpecies(s) == nil, report(s))
    end
    do
        local s = farm({})
        s.disk:put("tree_farm_setup", (s.disk:get("tree_farm_setup"):gsub("^{", '{\n  species = "oak",', 1)))
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        check("S4 species = \"oak\" in the file: valid, runs as oak", r == "until" and not has(s, "Number of strips")
            and allSrc(s, "tree_farm"), report(s))
    end
    do
        -- a set-up spruce turtle is never asked and never re-detects
        local s = sfarm({ saplings = 0, state = { phase = "wait_harvest", waitLeft = 30 } })
        s:give(2, OSAP, 20)
        local r = s:boot({ untilFn = untilPhase("harvest") })
        check("S4 set-up spruce turtle holding oak saplings: not asked, stays spruce", r == "until" and savedSpecies(s) == "spruce"
            and not has(s, "Farm type") and flat(s):find("Spruce farm v1", 1, true) and s:chestCount(s:chestF(-1, 0), OSAP) == 20,
            report(s))
    end
end

------------------------------------------------------------------------------
-- S5: planting pattern
------------------------------------------------------------------------------
local function saplingCount(s, name)
    local n = 0
    for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 0) == (name or SSAP) then n = n + 1 end end
    return n
end
local function twoByTwo(s)
    for u = 0, s.farm.W - 1 do
        for v = 0, s.farm.D - 1 do
            local all = true
            for _, d in ipairs({ { 0, 0 }, { 1, 0 }, { 0, 1 }, { 1, 1 } }) do
                if s:getF(u + d[1], v + d[2], 0) ~= SSAP then all = false end
            end
            if all then return u .. "," .. v end
        end
    end
end

if want("S5") then
    for _, c in ipairs({ { 4, 14, 84 }, { 3, 5, 24 }, { 1, 1, 2 } }) do
        local name = ("S5 %dx%d"):format(c[1], c[2])
        local s = sfarm({ N = c[1], L = c[2], fuel = 3000, state = { phase = "plant" } })
        local r = s:boot({ untilFn = untilPhase("wait_harvest") })
        local wrong
        for _, sq in ipairs(treeSquares(s)) do
            local b = s:getF(sq[1], sq[2], 0)
            if unplanted(sq[1], sq[2]) and b ~= nil then wrong = wrong or (sq[1] .. "," .. sq[2] .. " " .. b) end
            if not unplanted(sq[1], sq[2]) and b ~= SSAP then wrong = wrong or (sq[1] .. "," .. sq[2] .. " empty") end
        end
        check(name .. ": plants exactly " .. c[3], r == "until" and saplingCount(s) == c[3], saplingCount(s) .. " " .. report(s))
        check(name .. ": the never-planted squares stay empty, all others planted", wrong == nil, wrong)
        check(name .. ": no 2x2 of saplings", twoByTwo(s) == nil, twoByTwo(s))
        check(name .. ": state counts " .. c[3], s:state().plantedLast == c[3], s:state().plantedLast)
        clean(s, name)
    end
    do
        local s = sfarm({ N = 4, L = 14, fuel = 3000, saplings = 0, state = { phase = "plant" } })
        s:give(2, SSAP, 64); s:give(3, SSAP, 20)
        local r = s:boot({ untilFn = untilPhase("wait_harvest") })
        check("S5 4x14 from exactly 84 held: all 84 planted", r == "until" and saplingCount(s) == 84, saplingCount(s))
        check("S5 4x14 from 84 held: no restock return", refills(s) == 0, refills(s))
        check("S5 4x14 from 84 held: no Out of saplings alert", everCond(s, "saplings") == nil)
    end
end

------------------------------------------------------------------------------
-- S6: a never-planted square, (2,2) of a 2 x 3 farm
------------------------------------------------------------------------------
if want("S6") then
    do
        local s = sfarm({ state = { phase = "plant" } })
        s:setF(2, 2, 0, SSAP)
        s:setF(5, 2, 0, SLEAVES)
        local r = s:boot({ untilFn = function(x) return seq(x, { "wait_harvest", "harvest", "wait_plant", "plant", "wait_harvest" }) end })
        check("S6 stray sapling: untouched", r == "until" and s:getF(2, 2, 0) == SSAP, report(s))
        check("S6 stray sapling: Skipped shown", s:saw("Skipped (2,2): minecraft:spruce_sapling") ~= nil)
        check("S6 stray sapling: counted once per run", s:state().skipped == 1, s:state().skipped)
        check("S6 stray sapling: no dig or place at it", s:countCmds(function(e)
            return (e.name == "dig" or e.name == "place") and e.u == 3 and e.v == 2 and e.hd == 3 end) == 0)
        check("S6 leaves in a never-planted square: not dug when planting", s:getF(5, 2, 0) == SLEAVES)
        check("S6 leaves: not skipped", s:saw("Skipped (5,2)") == nil)
        check("S6 stray sapling: no new alert", everCond(s, "saplings") == nil)
        clean(s, "S6 stray")
    end
    do
        local s = sfarm({ trees = { { 2, 2, 6 } } })
        local r = s:boot({ untilFn = untilCycle })
        check("S6 stray tree: felled at harvest", r == "until" and s:logsInTreeSquares() == 0, report(s))
        check("S6 stray tree: nothing planted there", s:getF(2, 2, 0) == nil)
        check("S6 stray tree: logs delivered", s:chestCount(s:chestF(0, -1), SLOG) == 6, s:chestCount(s:chestF(0, -1), SLOG))
        clean(s, "S6 stray tree")
    end
    do
        local function mk(log) return sfarm({ trees = { { 2, 2, 6 } }, keepCmdLog = log }) end
        local UNTIL = function(x) return seq(x, { "wait_plant", "plant", "wait_harvest" }) end
        local base = mk(true)
        base:boot({ untilFn = UNTIL })
        local first, last
        for _, e in ipairs(base.cmdLog) do
            if (e.name == "dig" or e.name == "digUp") and ((e.u == 3 and e.v == 2) or (e.u == 2 and e.v == 2)) then
                first = first or e.n; last = e.n
            end
        end
        local bad, runs = nil, 0
        for n = first - 2, last + 12 do
            for _, w in ipairs({ "before", "after" }) do
                local s = mk(false)
                local r1 = s:boot({ untilFn = UNTIL, crashAt = { n = n, when = w } })
                if r1 == "crash" then s:boot({ untilFn = UNTIL }) end
                runs = runs + 1
                local why
                if not UNTIL(s) then why = report(s)
                elseif s:logsInTreeSquares() > 0 then why = "log left " .. select(2, s:logsInTreeSquares())
                elseif s:getF(2, 2, 0) ~= nil then why = "planted " .. s:getF(2, 2, 0)
                elseif #s.violations > 0 then why = s.violations[1] end
                if why and not bad then bad = w .. " " .. n .. ": " .. why end
            end
        end
        check(("S6 reboot at each command of felling the stray tree (%d runs): trunk finished, nothing planted there"):format(runs),
            bad == nil and first ~= nil, bad)
    end
end

------------------------------------------------------------------------------
-- S7: foreign logs and leaves are never broken (both directions)
------------------------------------------------------------------------------
if want("S7") then
    for _, own in ipairs({ "spruce", "oak" }) do
        local mine = S.SPECIES[own]
        local other = own == "spruce" and "oak" or "spruce"
        local F = S.SPECIES[other]
        local tag = "S7 " .. own .. " turtle"
        for _, blk in ipairs({ F.leaves, F.log }) do
            local s = farm({ species = own, N = 1, L = 4 })
            s:setF(0, 2, 0, blk)
            local seenAt
            s:at(60, function(x) seenAt = x:getF(0, 2, 0); x:setF(0, 2, 0, nil) end)
            local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_plant") and x.time > 80 end })
            local c = everCond(s, "blocked")
            check(tag .. ", " .. blk .. " on a path: not broken, waits naming it", seenAt == blk
                and c and c.detail:find("Blocked at (0,2,0) by " .. blk, 1, true) and r == "until", report(s))
            clean(s, tag .. " path")
        end
        do
            local s = farm({ species = own })
            s:tree(1, 1, 4, { species = other })
            s:setF(4, 2, 0, F.leaves)
            s:tree(2, 3, 3, { leaves = false })
            s:setF(2, 3, 3, F.leaves); s:setF(2, 3, 4, F.log)
            local r = s:boot({ untilFn = untilCycle })
            check(tag .. ": foreign tree in a square skipped and left whole", r == "until" and s:getF(1, 1, 0) == F.log
                and s:getF(1, 1, 3) == F.log and s:saw("Skipped (1,1): " .. F.log) ~= nil, report(s))
            check(tag .. ": foreign leaves in a square skipped", s:getF(4, 2, 0) == F.leaves and s:saw("Skipped (4,2): " .. F.leaves))
            check(tag .. ": climb stops at foreign leaves above a trunk", s:getF(2, 3, 0) ~= mine.log and s:getF(2, 3, 2) == nil
                and s:getF(2, 3, 3) == F.leaves and s:getF(2, 3, 4) == F.log)
            clean(s, tag .. " squares")
        end
        do
            -- recovery climb of an interrupted fell: foreign leaves in the gap
            local s = farm({ species = own, state = { phase = "wait_harvest", waitLeft = 1000, tree = { 1, 2 } } })
            s:tree(1, 2, 7, { leaves = false })
            s:setF(1, 2, 0, nil); s:setF(1, 2, 1, nil); s:setF(1, 2, 2, F.leaves)
            local r = s:boot({ untilFn = untilWaiting })
            check(tag .. ": recovery climb stops at foreign leaves", r == "until" and s:getF(1, 2, 2) == F.leaves, report(s))
            clean(s, tag .. " recovery climb")
        end
        do
            -- heading probe: foreign blocks around are not usable cells
            local s = farm({ species = own, state = { phase = "wait_harvest", waitLeft = 1000 } })
            s:placeTurtle(0, 2, 0, 0)
            s:setF(0, 1, 0, F.leaves); s:setF(0, 3, 0, F.log); s:setF(1, 2, 0, F.leaves); s:setF(-1, 2, 0, COBBLE)
            local held
            s:at(60, function(x)
                held = x:getF(0, 1, 0) == F.leaves and x:getF(0, 3, 0) == F.log and x:getF(1, 2, 0) == F.leaves
                x:setF(0, 1, 0, nil)
            end)
            local r = s:boot({ untilFn = untilWaiting })
            local c = everCond(s, "blocked")
            check(tag .. ": probe does not break foreign blocks, waits for a free cell", held and c
                and c.detail:find("no free cell around me", 1, true)
                and r == "until" and s:getF(0, 3, 0) == F.log and s:getF(1, 2, 0) == F.leaves, report(s))
            clean(s, tag .. " probe")
        end
        do
            -- outside the farm: the way in is foreign leaves
            local s = farm({ species = own, N = 1, L = 3, state = { phase = "wait_harvest", waitLeft = 1000 } })
            s:placeTurtle(-1, 2, 0, 0)
            s:setF(0, 2, 0, F.leaves)
            for _, c in ipairs({ { -1, 1 }, { -1, 3 }, { -2, 2 } }) do s:setF(c[1], c[2], 0, COBBLE) end
            local held
            s:at(60, function(x) held = x:getF(0, 2, 0) == F.leaves; x:setF(0, 2, 0, nil) end)
            local r = s:boot({ untilFn = untilWaiting, maxTime = 600 })
            check(tag .. ": outside, foreign leaves in the way: not broken, waits, gets in once removed", held and r == "until"
                and everCond(s, "outside") ~= nil, report(s))
            clean(s, tag .. " outside")
        end
    end
end

------------------------------------------------------------------------------
-- S8: spruce trunks of 5 and 8 under a ceiling at h = 10
------------------------------------------------------------------------------
if want("S8") then
    local s = sfarm({ ceiling = 10, trees = { { 1, 1, 5 }, { 4, 2, 8 }, { 5, 3, 8, opt = { low = 1 } } } })
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    check("S8: harvest ends", r == "until", report(s))
    check("S8: trunks of 5 and 8 felled whole", s:logsInTreeSquares() == 0, select(2, s:logsInTreeSquares()))
    check("S8: 21 spruce logs delivered", s:chestCount(s:chestF(0, -1), SLOG) == 21, s:chestCount(s:chestF(0, -1), SLOG))
    local broken
    for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 10) ~= COBBLE then broken = c[1] .. "," .. c[2] end end
    check("S8: ceiling intact", broken == nil, broken)
    check("S8: leaf on top of the trunk not dug", s:getF(4, 2, 8) == SLEAVES and s:getF(1, 1, 5) == SLEAVES)
    clean(s, "S8")
end

------------------------------------------------------------------------------
-- S9: reboot before and after every command of a spruce cycle (2 x 3)
------------------------------------------------------------------------------
local SPRUCE_TREES = { { 1, 1, 5 }, { 2, 2, 6 }, { 4, 3, 7 }, { 5, 1, 8 } }
if want("S9") then
    local base = sfarm({ trees = SPRUCE_TREES })
    base:boot({ untilFn = untilCycle })
    local K = base.cmds
    check("S9: baseline spruce cycle completes", untilCycle(base) and #base.violations == 0, report(base))
    local bad, runs = nil, 0
    for n = 1, K do
        for _, when in ipairs({ "before", "after" }) do
            local s = sfarm({ trees = SPRUCE_TREES, keepCmdLog = false })
            local r1 = s:boot({ untilFn = untilCycle, crashAt = { n = n, when = when } })
            local r2 = (r1 == "crash") and s:boot({ untilFn = untilCycle }) or r1
            runs = runs + 1
            local why
            if r2 ~= "until" then why = "cycle not completed: " .. report(s)
            elseif #s.violations > 0 then why = s.violations[1]
            elseif s:logsInTreeSquares() > 0 then why = "logs left " .. select(2, s:logsInTreeSquares())
            elseif savedSpecies(s) ~= "spruce" then why = "species lost"
            elseif s:getF(2, 2, 0) ~= nil or s:getF(5, 2, 0) ~= nil then why = "never-planted square holds something"
            elseif #s.overflow > 0 then why = "screen overflow" end
            if why and not bad then bad = ("crash %s command %d: %s"):format(when, n, why) end
        end
    end
    check(("S9: reboot before and after each of %d commands (%d runs): recovers, stays spruce, no log left, "
        .. "never-planted squares empty"):format(K, runs), bad == nil, bad)
end

------------------------------------------------------------------------------
-- S10: fuel
------------------------------------------------------------------------------
if want("S10") then
    do
        -- 960 fuel (refuel 64 of oak logs), slot 1 empty, 16 spruce saplings held
        local trees = {}
        for u = 0, 12 do
            for v = 1, 14 do
                if u % 3 ~= 0 and not unplanted(u, v) and (u + v) % 2 == 0 then trees[#trees + 1] = { u, v, 5 + (u + v) % 4 } end
            end
        end
        local s = setupFarm({ species = "spruce", N = 4, L = 14, fuel = 960, logs = 0, saplings = 64, inputs = { "", "", "", "y" },
            trees = trees })
        s:give(2, SSAP, 16)
        local slot1, maxFuel = nil, 0
        s.onCommand = function(sim)
            local it = sim:slot(1)
            if it and it.count == 64 then slot1 = slot1 or it.name end
            if type(sim.turtle.fuel) == "number" and sim.turtle.fuel > maxFuel then maxFuel = sim.turtle.fuel end
        end
        local r = s:boot({ untilFn = untilCycle, maxTime = 72000 })
        local burned = s:countCmds(function(e) return e.name == "refuel" end)
        local wrong = s:countCmds(function(e) return e.name == "refuel" and e.item ~= SLOG end)
        check("S10 960 fuel, empty slot 1: sets up as spruce and cycles", r == "until" and savedSpecies(s) == "spruce", report(s))
        check("S10: slot 1 filled with 64 spruce logs", slot1 == SLOG, slot1)
        check("S10: tank filled from spruce logs (above 960)", burned > 0 and wrong == 0 and maxFuel > 1500, burned .. " burns, max " .. maxFuel)
        clean(s, "S10 first start")
    end
    do
        local s = sfarm({ logs = 0, fuel = 300, state = { phase = "wait_harvest", waitLeft = 1000 } })
        s:give(1, OLOG, 64); s:give(6, OLOG, 10)
        local r = s:boot({ untilFn = untilWaiting })
        local left = s:chestF(-1, 0)
        check("S10 oak logs at a spruce turtle: go to the left chest", r == "until" and s:chestCount(left, OLOG) == 74
            and s:countT(OLOG) == 0, s:chestCount(left, OLOG))
        check("S10 oak logs: never burned", s:countCmds(function(e) return e.name == "refuel" and e.item == OLOG end) == 0)
        check("S10 oak logs: not in the log chest", s:chestCount(s:chestF(0, -1), OLOG) == 0)
    end
    do
        -- low tank: oak logs held are never burned on the way either
        local s = sfarm({ logs = 0, fuel = 130, trees = { { 1, 1, 5 } } })
        s.onCommand = function(sim, e)
            if e.name == "digUp" and not sim.given then sim.given = true; sim:give(9, OLOG, 30); sim.turtle.fuel = 60 end
        end
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_plant") or x.time > 400 end })
        check("S10 oak logs held below lowMark: never burned", s.given and s:countCmds(function(e)
            return e.name == "refuel" and e.item == OLOG end) == 0)
        clean(s, "S10 low tank")
    end
end

------------------------------------------------------------------------------
-- S11: messages
------------------------------------------------------------------------------
local SLOW = "return { plantDelay = 600, harvestDelay = 600 }"
local function oakText(t)
    return (tostring(t):gsub("minecraft:oak_[%a_]+", "")):lower():find("oak", 1, true) ~= nil
end
local oakSeen = {}
local function scanOak(s, name)
    for k in pairs(s.seen) do if oakText(k) then oakSeen[#oakSeen + 1] = name .. " screen: " .. k end end
    for _, m in ipairs(s:hubMessages()) do
        for _, c in pairs(m.msg.conds or {}) do
            if oakText(c.title) or oakText(c.detail) then oakSeen[#oakSeen + 1] = name .. " alert: " .. c.detail end
        end
        for _, e in ipairs(m.msg.events or {}) do
            if oakText(e.title) or oakText(e.detail) then oakSeen[#oakSeen + 1] = name .. " event: " .. e.title end
        end
        if m.msg.src ~= "spruce_farm" then oakSeen[#oakSeen + 1] = name .. " src " .. tostring(m.msg.src) end
    end
    check(name .. ": screen fits 39 x 13", #s.overflow == 0, s.overflow[1])
end

if want("S11") then
    local NOSAP = "Put spruce saplings in the left chest."
    do
        local s = sfarm({ state = { phase = "plant" }, saplings = 0, cfg = SLOW })
        local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 20 end })
        local c = everCond(s, "saplings")
        check("S11 no saplings: status", r == "until" and flat(s):find("No saplings: planting skipped. " .. NOSAP, 1, true), flat(s))
        check("S11 no saplings: alert detail", c and c.detail == NOSAP, c and c.detail)
        check("S11: title Spruce farm v1, beside the phase", s:screen()[1]:find("^Spruce farm v1 +WAIT_HARVEST$") ~= nil, s:screen()[1])
        scanOak(s, "S11 no saplings")
    end
    do
        local s = sfarm({ state = { phase = "plant" }, saplings = 0, cfg = SLOW })
        local left = s:chestF(-1, 0)
        s:chestPut(left, 1, OSAP, 10)
        local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 20 end })
        check("S11 oak saplings offered: returned with the message", r == "until" and s:saw("Left chest gave") ~= nil
            and flat(s):find("Left chest gave minecraft:oak_sapling first: remove it.", 1, true) and s:chestCount(left, OSAP) == 10,
            flat(s))
        scanOak(s, "S11 oak saplings offered")
    end
    do
        local s = sfarm({ state = { phase = "plant" }, saplings = 3, cfg = SLOW })
        local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 20 end })
        check("S11 top-up note: spruce", r == "until" and flat(s):find(NOSAP, 1, true), flat(s))
        scanOak(s, "S11 top-up")
    end
    do
        local s = sfarm({ state = { phase = "plant" }, saplings = 3, cfg = SLOW })
        s.onCommand = function(sim, e)
            if e.name == "place" and not sim.restocked then
                sim.restocked = true
                sim:chestPut(sim:chestF(-1, 0), 5, SSAP, 1)
            end
        end
        local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 20 end })
        check("S11 ran out after the restock: spruce", r == "until"
            and flat(s):find("Saplings ran out again: the rest is left for the next cycle. " .. NOSAP, 1, true), flat(s))
        check("S11 ran out: alert detail", everCond(s, "saplings") and everCond(s, "saplings").detail == NOSAP)
        scanOak(s, "S11 ran out")
    end
    do
        local s = setupFarm({ species = "spruce", fuel = 0, logs = 0, inputs = { "", "2", "3" } })
        s:give(2, SSAP, 3)
        local r = s:boot({ untilFn = waitInput, maxTime = 600 })
        check("S11 setup, empty tank: spruce text with the oak hint", r == "until" and s:output():find(
            "I need fuel: put spruce logs in slot 1. Only oak logs? Ctrl+T, put 64 in slot 1, run: refuel 64\n", 1, true),
            s:output():sub(-200))
        local s2 = setupFarm({ fuel = 0, logs = 0, inputs = { "", "2", "3" } })
        s2:boot({ untilFn = waitInput, maxTime = 600 })
        check("S11 oak setup, empty tank: as before", s2:output():find("I need fuel: put oak logs in slot 1.\nPress Enter", 1, true),
            s2:output():sub(-200))
    end
    do
        local s = sfarm({ fuel = 0, logs = 0, state = { phase = "wait_harvest", waitLeft = 1000 } })
        local r = s:boot({ untilFn = function(x) return x.time > 30 end })
        local c = everCond(s, "fuel")
        check("S11 empty tank: screen", r == "until" and flat(s):find("Out of fuel: put spruce logs in slot 1.", 1, true), flat(s))
        check("S11 empty tank: alert detail", c and c.detail:find("Put spruce logs in slot 1.", 1, true), c and c.detail)
        scanOak(s, "S11 empty tank")
    end
    do
        local s = sfarm({ fuel = 100, logs = 0 })
        local r = s:boot({ untilFn = function(x) return x.time > 60 end })
        local c = everCond(s, "fuel")
        check("S11 low fuel at home: screen", r == "until" and flat(s):find("Low fuel: put spruce logs in slot 1.", 1, true), flat(s))
        check("S11 low fuel at home: alert detail", c and c.detail:find("needed for a run. Put spruce logs in slot 1.", 1, true), c and c.detail)
        scanOak(s, "S11 low fuel")
    end
    do
        local s = sfarm({ trees = SPRUCE_TREES })
        s:setF(0, 2, 0, OLEAVES)
        s:at(40, function(x) x:setF(0, 2, 0, nil) end)
        s:setF(4, 1, 0, DIRT)
        local r = s:boot({ untilFn = untilCycle })
        check("S11 full cycle with a block and a skip", r == "until", report(s))
        scanOak(s, "S11 full cycle")
    end
    check("S11: no spruce screen line or alert says oak (except naming a block or item)", #oakSeen == 0, oakSeen[1])
end

------------------------------------------------------------------------------
-- S12: real hublib, two farms
------------------------------------------------------------------------------
if want("S12") then
    local oak = farm({ N = 1, L = 4, computerId = 7 })
    oak:setF(0, 3, 0, COBBLE)
    oak:at(150, function(x) x:setF(0, 3, 0, nil) end)
    oak:boot({ untilFn = function(x) return x.time > 260 end })
    local spr = sfarm({ N = 1, L = 4, computerId = 8 })
    spr:setF(0, 3, 0, COBBLE)
    spr:at(40, function(x) x:setF(0, 3, 0, nil) end)
    spr:boot({ untilFn = function(x) return x.time > 260 end })
    local all = {}
    for _, r in ipairs(oak:hubMessages()) do all[#all + 1] = r end
    for _, r in ipairs(spr:hubMessages()) do all[#all + 1] = r end
    table.sort(all, function(a, b) return a.t < b.t end)
    local h = Hub.new(oak.epochBase)
    local at100
    for _, r in ipairs(all) do
        local now = oak.epochBase + math.floor(r.t * 1000)
        if not at100 and r.t > 100 then
            at100 = {}
            for _, rec in ipairs(h.state.records) do
                if rec.kind == "cond" and rec.key == "blocked" then at100[rec.skey] = rec.cleared and "cleared" or "open" end
            end
        end
        Hub.ingest(h, S.deep(r.msg), now, "")
    end
    local final = {}
    for _, rec in ipairs(h.state.records) do
        if rec.kind == "cond" and rec.key == "blocked" then final[rec.skey] = rec.cleared and "cleared" or "open" end
    end
    check("S12: two separate sources", h.state.sources["7:tree_farm"] ~= nil and h.state.sources["8:spruce_farm"] ~= nil
        and h.state.sources["8:tree_farm"] == nil)
    check("S12: at t=100 spruce blocked cleared, oak still open", at100 and at100["8:spruce_farm"] == "cleared"
        and at100["7:tree_farm"] == "open", at100 and ser(at100))
    check("S12: at the end both cleared", final["8:spruce_farm"] == "cleared" and final["7:tree_farm"] == "cleared", ser(final))
end

print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
