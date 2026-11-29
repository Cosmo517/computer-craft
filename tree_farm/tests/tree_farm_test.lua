-- tree_farm_test.lua: the "Sim" acceptance criteria of
-- docs/features/tree-farm-oak.md section 14, on tfsim.lua.
-- Run with tree_farm/tests/run.py (sets ROOT, ONLY, ENGINE).
local ROOT = assert(ROOT, "run through tree_farm/tests/run.py")
local S = dofile(ROOT .. "/tree_farm/tests/sim/tfsim.lua")
local LOG, LEAVES, SAP = S.LOG, S.LEAVES, S.SAPLING
local STICK, APPLE, COBBLE, DIRT = "minecraft:stick", "minecraft:apple", "minecraft:cobblestone", "minecraft:dirt"

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then
        pass = pass + 1
        if VERBOSE then print("PASS " .. name) end
    else
        fail = fail + 1
        print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or ""))
    end
end
VERBOSE = true

local wanted = {}
for w in tostring(ONLY or ""):gmatch("[^,]+") do wanted[w] = true end
local function want(id) return next(wanted) == nil or wanted[id] end

local FAST = "return { plantDelay = 2, harvestDelay = 2 }"
local HDV = { [0] = { 0, 1 }, [1] = { 1, 0 }, [2] = { 0, -1 }, [3] = { -1, 0 } }

-- A farm with the turtle at home. o: N, L, facing, fuel, logs, saplings (in the
-- left chest), state (presetup state fields; false = no setup at all), cfg,
-- notify, basehub, trees = { {u, v, height}, ... }, ceiling, patch.
local function farm(o)
    o = o or {}
    local s = S.new(o)
    local cfg = o.cfg
    if cfg == nil then cfg = FAST end
    s:install({ notify = o.notify, cfg = cfg, basehub = o.basehub })
    if o.patch then s.disk:put("tree_farm.lua", o.patch(s.disk:get("tree_farm.lua"))) end
    s:buildFarm({ N = o.N or 2, L = o.L or 3, facing = o.facing or "north", home = o.home, ceiling = o.ceiling })
    if o.logs ~= 0 then s:give(1, LOG, o.logs or 64) end
    s.turtle.fuel = o.fuel or 500
    local left = s:chestF(-1, 0)
    local n, i = o.saplings or 128, 1
    while n > 0 do
        s:chestPut(left, i, SAP, math.min(64, n))
        n = n - 64
        i = i + 1
    end
    for _, t in ipairs(o.trees or {}) do s:tree(t[1], t[2], t[3], t.opt) end
    if o.state ~= false then s:presetup(o.state) end
    return s
end

local function phaseSeen(s, ph, from)
    for i = from or 1, #s.stateLog do if s.stateLog[i].phase == ph then return i end end
end

-- Phases seen in this order (from stateLog index `from`).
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
-- recovery finished: home routine done and the countdown shows
local function untilWaiting(s) return s.nextSeen ~= nil end

local function clean(s, name)
    check(name .. ": breaks only oak logs and leaves, stays on the farm", #s.violations == 0, s.violations[1])
    check(name .. ": screen fits 39 x 13", #s.overflow == 0, s.overflow[1])
end

local function flat(s) return (s:screenText():gsub("%s+", " ")) end

local function treeLogsLeft(s) return (s:logsInTreeSquares()) end

-- Every tree square of the farm.
local function treeSquares(s)
    local r = {}
    for u = 0, s.farm.W do for v = 0, s.farm.D do if s:isTree(u, v) then r[#r + 1] = { u, v } end end end
    return r
end

local function lastCond(s, key)
    for i = #s.sent, 1, -1 do
        local m = s.sent[i].msg
        if s.sent[i].ch == 4210 and type(m) == "table" and m.conds then return m.conds[key] end
    end
end
local function everRaised(s, key, sev)
    for _, r in ipairs(s.sent) do
        local m = r.msg
        if r.ch == 4210 and type(m) == "table" and m.conds and m.conds[key] and (not sev or m.conds[key].sev == sev) then
            return m.conds[key]
        end
    end
end

-- Real status hub logic fed with everything the turtle sent.
local Hub = dofile(ROOT .. "/status_hub/hublib.lua")
local function hubReplay(s, key)
    local h = Hub.new(s.epochBase)
    local states = {}
    for _, r in ipairs(s.sent) do
        if r.ch == 4210 then
            local now = s.epochBase + math.floor(r.t * 1000)
            Hub.ingest(h, S.deep(r.msg), now, key or "")
            for _, rec in ipairs(h.state.records) do
                if rec.kind == "cond" then
                    states[rec.key] = states[rec.key] or {}
                    local st = states[rec.key]
                    if not rec.cleared then st.opened = true; st.title = rec.title end
                    if rec.cleared then st.cleared = true end
                end
            end
        end
    end
    return h, states
end

local function report(s)
    return ("result=%s err=%s t=%.0f cmds=%d viol=%s"):format(tostring(s.result), tostring(s.err), s.time, s.cmds,
        tostring(s.violations[1]))
end

------------------------------------------------------------------------------
if want("C1") then
    for _, dims in ipairs({ { 4, 14 }, { 1, 1 }, { 3, 5 } }) do
        local name = ("C1 %dx%d"):format(dims[1], dims[2])
        local s = farm({ N = dims[1], L = dims[2], fuel = 3000 })
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        check(name .. ": harvest ends", r == "until", report(s))
        local counts = {}
        for _, e in ipairs(s.cmdLog) do
            if e.name == "inspect" and e.h == 0 and s:isPath(e.u, e.v) and e.u % 3 == 0 and (e.hd == 1 or e.hd == 3) then
                local tu, tv = e.u + HDV[e.hd][1], e.v
                if s:isTree(tu, tv) then counts[tu .. "," .. tv] = (counts[tu .. "," .. tv] or 0) + 1 end
            end
        end
        local bad
        for _, c in ipairs(treeSquares(s)) do
            if counts[c[1] .. "," .. c[2]] ~= 1 then bad = bad or (c[1] .. "," .. c[2] .. "=" .. tostring(counts[c[1] .. "," .. c[2]])) end
        end
        check(name .. ": every tree square inspected exactly once from its path column", bad == nil, bad)
        if dims[1] == 4 then
            local has114 = false
            for _, n in ipairs(s.trips) do if n == 114 then has114 = true end end
            check(name .. ": the run is 114 travel moves", has114, table.concat(s.trips, ","))
        end
        clean(s, name)
    end
end

if want("C1") then
    -- the way home from the top of the last column: down that column, then left (3.3)
    local s = farm({ N = 4, L = 14, fuel = 3000 })
    s:boot({ untilFn = untilPhase("wait_plant") })
    local path, recording = {}, false
    for _, p in ipairs(s.posLog) do
        if p[1] == 12 and p[2] == 15 then recording = true end
        if recording then path[#path + 1] = p end
    end
    check("C1: home from the top of the last column goes down it first", path[2] and path[2][1] == 12 and path[2][2] == 14
        and path[16] and path[16][1] == 12 and path[16][2] == 0)
    -- not a turtle
    local c = S.new()
    c:install({})
    c.noTurtle = true
    local r = c:boot({})
    check("C1: on a computer: says it needs a turtle, returns normally", r == "ok" and c:output() == "tree_farm needs a turtle" .. string.char(10),
        c:output())
end

if want("C4") then
    local s = farm({ N = 2, L = 3, ceiling = 14, trees = { { 1, 1, 1 }, { 2, 3, 6 }, { 4, 2, 12 } } })
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    check("C4: harvest ends", r == "until", report(s))
    check("C4: trunks of height 1, 6 and 12 felled", treeLogsLeft(s) == 0, select(2, s:logsInTreeSquares()))
    check("C4: plants nothing", (s.counts.place or 0) == 0)
    local badSuck = s:countCmds(function(e) return e.name == "suck" and not (e.u == 0 and e.v == 0 and e.hd == 3) end)
    check("C4: suck only at home facing the left chest", badSuck == 0)
    local u, v, h, hd = s:turtleFarm()
    check("C4: back home facing in", u == 0 and v == 0 and h == 0 and hd == 0, u .. "," .. v .. "," .. h .. " hd " .. hd)
    check("C4: 19 logs in the log chest", s:chestCount(s:chestF(0, -1), LOG) == 19, s:chestCount(s:chestF(0, -1), LOG))
    clean(s, "C4")
end

-- Interactive setup -----------------------------------------------------------
local function setupFarm(o)
    o.state = false
    local s = farm(o)
    for _, l in ipairs(o.inputs or {}) do s.inputs[#s.inputs + 1] = l end
    return s
end

if want("C2") then
    for _, f in ipairs(S.FACINGS) do
        local name = "C2 facing " .. f
        local s = setupFarm({ facing = f, N = 1, L = 2, home = { -40, 70, 33 }, inputs = { "", "1", "2", "y" } })
        local at
        s.beforeCommand = function(sim)
            if not at and sim.disk:get("tree_farm_setup") then
                local u, v, h, hd = sim:turtleFarm()
                at = { u, v, h, hd }
            end
        end
        local r = s:boot({ untilFn = function(x) return at ~= nil end, maxTime = 600 })
        local st = s:readTable("tree_farm_setup")
        check(name .. ": setup saved", r == "until" and st ~= nil, report(s))
        if st then
            check(name .. ": saved home", st.home[1] == -40 and st.home[2] == 70 and st.home[3] == 33,
                table.concat(st.home, " "))
            check(name .. ": saved facing", st.facing == f, st.facing)
            check(name .. ": saved size", st.strips == 1 and st.length == 2)
        end
        check(name .. ": ends on home facing in", at and at[1] == 0 and at[2] == 0 and at[3] == 0 and at[4] == 0)
        check(name .. ": a fresh state saved", s:state() and s:state().phase == "harvest")
        check(name .. ": size shown", s:output():find("Farm is 4 wide x 4 deep including paths", 1, true) ~= nil)
        clean(s, name)
    end
end

if want("C3") then
    local function waitInput(s) return s.waitingForInput and #s.inputs == 0 end
    -- a chest missing / swapped for air
    for _, c in ipairs({ { -1, 0, "no chest on my left" }, { 0, -1, "no chest behind me" } }) do
        local name = "C3 " .. c[3]
        local s = setupFarm({ inputs = { "", "", "" } })
        s:setF(c[1], c[2], 0, nil)
        local r = s:boot({ untilFn = waitInput, maxTime = 600 })
        check(name .. ": waits for the user", r == "until", report(s))
        check(name .. ": says which", s:output():find(c[3], 1, true) ~= nil, s:output():sub(-200))
        check(name .. ": nothing saved", s.disk:get("tree_farm_setup") == nil and s.disk:get("tree_farm_state") == nil)
        check(name .. ": no move", s:countCmds(function(e) return e.name == "forward" or e.name == "back" end) == 0)
        -- fixed: press Enter, continues
        s:setF(c[1], c[2], 0, "minecraft:chest")
        s.inputs = { "", "", "", "y" }
        r = s:boot({ untilFn = function(x) return x.disk:get("tree_farm_setup") ~= nil end, maxTime = 600 })
        check(name .. ": after fixing it, a new start sets up", r == "until", report(s))
        clean(s, name)
    end
    -- GPS inconsistent
    do
        local name = "C3 GPS inconsistent"
        local s = setupFarm({ inputs = { "", "", "" } })
        s.gps.hook = function(sim, x, y, z)
            local u, v = sim:turtleFarm()
            if u == 0 and v == 1 then return x + 2, y, z end
            return x, y, z
        end
        local r = s:boot({ untilFn = waitInput, maxTime = 600 })
        check(name .. ": waits for the user", r == "until", report(s))
        check(name .. ": says so", s:output():find("GPS readings inconsistent, check host coordinates", 1, true) ~= nil)
        check(name .. ": nothing saved", s.disk:get("tree_farm_setup") == nil)
        local u, v, h = s:turtleFarm()
        check(name .. ": back on home", u == 0 and v == 0 and h == 0)
        clean(s, name)
    end
    -- bad numbers re-asked
    do
        local name = "C3 bad numbers"
        local s = setupFarm({ inputs = { "", "abc", "99", "0", "1", "65", "2.5", "3", "y" } })
        local r = s:boot({ untilFn = function(x) return x.disk:get("tree_farm_setup") ~= nil end, maxTime = 600 })
        local st = s:readTable("tree_farm_setup")
        check(name .. ": re-asked until valid", r == "until" and st and st.strips == 1 and st.length == 3, report(s))
        local _, n = s:output():gsub("Please enter a whole number", "")
        check(name .. ": five refusals", n == 5, n)
        clean(s, name)
    end
    -- answering n restarts the questions
    do
        local name = "C3 answer n"
        local s = setupFarm({ inputs = { "", "1", "1", "n", "", "2", "2", "y" } })
        local r = s:boot({ untilFn = function(x) return x.disk:get("tree_farm_setup") ~= nil end, maxTime = 600 })
        local st = s:readTable("tree_farm_setup")
        check(name .. ": setup asked again", r == "until" and st and st.strips == 2 and st.length == 2, report(s))
    end
end

-- Felling details --------------------------------------------------------------
if want("C5") then
    local s = farm({ N = 2, L = 3, ceiling = 25 })
    s:tree(1, 1, 3, { leaves = false }); s:setF(1, 1, 3, COBBLE)
    s:tree(2, 1, 2, { leaves = false }); s:setF(2, 1, 2, "minecraft:bee_nest")
    s:tree(4, 2, 20, { leaves = false })
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    check("C5: harvest ends", r == "until", report(s))
    check("C5: cobblestone above a trunk not dug", s:getF(1, 1, 3) == COBBLE)
    check("C5: bee nest ends the climb", s:getF(2, 1, 2) == "minecraft:bee_nest" and s:getF(2, 1, 1) == nil)
    local above = 0
    for h = 0, 19 do if s:getF(4, 2, h) == LOG then above = above + 1 end end
    check("C5: a 20 log stack stops at 16 (3 left at h 17-19)", above == 3 and s:getF(4, 2, 17) == LOG, above)
    check("C5: message shown", s:saw("Tree taller than 16 at (4,2)") ~= nil)
    local maxH = 0
    for _, p in ipairs(s.posLog) do if p[3] > maxH then maxH = p[3] end end
    check("C5: never above h 16", maxH == 16, maxH)
    clean(s, "C5")
end

if want("C6") then
    local s = farm({ N = 2, L = 3, state = { phase = "plant" }, saplings = 0 })
    s:give(2, SAP, 64)
    s:setF(2, 1, 0, LEAVES)        -- leaf square
    s:setF(1, 2, 0, SAP)           -- sapling
    s:tree(2, 2, 3, { leaves = false }) -- log
    s:setF(4, 1, 0, DIRT)          -- a dirt block in the square
    s:setF(5, 1, -1, nil)          -- no dirt below
    local r = s:boot({ untilFn = untilPhase("wait_harvest") })
    check("C6: plant run ends", r == "until", report(s))
    check("C6: air square planted", s:getF(1, 1, 0) == SAP)
    check("C6: leaf square dug and planted", s:getF(2, 1, 0) == SAP)
    check("C6: sapling untouched", s:getF(1, 2, 0) == SAP)
    check("C6: log untouched", s:getF(2, 2, 0) == LOG and s:getF(2, 2, 2) == LOG)
    check("C6: dirt block skipped", s:getF(4, 1, 0) == DIRT and s:saw("Skipped (4,1): minecraft:dirt") ~= nil)
    check("C6: no dirt: reported", s:getF(5, 1, 0) == nil and s:saw("Could not plant at (5,1)") ~= nil)
    check("C6: run continued past it", s:getF(5, 2, 0) == SAP and s:getF(4, 3, 0) == SAP)
    local st = s:state()
    check("C6: planted count", st and st.plantedLast == 8, st and st.plantedLast)
    clean(s, "C6")
end

-- Cycle and timers ------------------------------------------------------------
if want("C7") then
    local trees = { { 1, 1, 4 }, { 5, 3, 5 } }
    do
        local s = farm({ cfg = "return { plantDelay = 7, harvestDelay = 11 }", trees = trees })
        local r = s:boot({ untilFn = function(x) return seq(x, { "wait_plant", "plant", "wait_harvest", "harvest", "wait_plant" }) end })
        check("C7: harvest, wait, plant, wait, harvest", r == "until", report(s))
        local t = {}
        for _, e in ipairs(s.stateLog) do t[#t + 1] = e end
        local function dur(a, b)
            local ia = phaseSeen(s, a); local ib = phaseSeen(s, b, ia)
            return s.stateLog[ib].t - s.stateLog[ia].t
        end
        local wp, wh = dur("wait_plant", "plant"), dur("wait_harvest", "harvest")
        check("C7: plant delay 7 s", wp >= 7 and wp < 9, wp)
        check("C7: harvest delay 11 s", wh >= 11 and wh < 13, wh)
        local saps = 0
        for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 0) == SAP then saps = saps + 1 end end
        check("C7: ungrown saplings skipped by the next harvest", saps == #treeSquares(s), saps)
        clean(s, "C7")
    end
    -- reboot right after each phase change and each returning save
    local cases = {
        { "returning done", function(st) return st.phase == "harvest" and st.returning == "done" end },
        { "harvest -> wait_plant", function(st) return st.phase == "wait_plant" end },
        { "wait_plant -> plant", function(st) return st.phase == "plant" end },
        { "plant done", function(st) return st.phase == "plant" and st.returning == "done" end },
        { "plant -> wait_harvest", function(st) return st.phase == "wait_harvest" end },
        { "wait_harvest -> harvest", function(st, sim) return st.phase == "harvest" and phaseSeen(sim, "wait_harvest") ~= nil end },
        { "returning refill", function(st) return st.returning == "refill" end, refill = true },
    }
    for _, c in ipairs(cases) do
        local name = "C7 reboot after " .. c[1]
        local s = farm({ trees = trees })
        if c.refill then
            s.onCommand = function(sim, e)
                if e.name == "dig" and not sim.filled then
                    sim.filled = true
                    for i = 5, 16 do sim:give(i, DIRT, 1) end
                end
            end
        end
        s.crashOnState = c[2]
        local r1 = s:boot({ untilFn = untilCycle })
        local r2 = s:boot({ untilFn = function(x) return seq(x, { "wait_plant", "plant", "wait_harvest", "harvest" }) end })
        check(name .. ": crashed there", r1 == "crash", r1)
        check(name .. ": cycle completes", r2 == "until", report(s))
        check(name .. ": harvest was done", treeLogsLeft(s) == 0)
        local saps = 0
        for _, sq in ipairs(treeSquares(s)) do if s:getF(sq[1], sq[2], 0) == SAP then saps = saps + 1 end end
        check(name .. ": plant run was done", saps == #treeSquares(s), saps)
        local order = {}
        for _, e in ipairs(s.stateLog) do order[#order + 1] = e.phase end
        clean(s, name)
    end
end

if want("C8") then
    local s = farm({ cfg = "return { plantDelay = 100, harvestDelay = 2 }" })
    local t90
    local r = s:boot({ untilFn = function(x)
        local st = x:state()
        if not t90 and st and st.phase == "wait_plant" and st.waitLeft == 90 then t90 = x.time end
        return t90 and x.time >= t90 + 2.5 -- power cut 2.5 s after the save at 90
    end })
    check("C8: reached 90 s left", r == "until", report(s))
    -- junk events all the time from now on
    local t0 = s.time
    for i = 1, 600 do
        s:at(t0 + i * 0.37, function(x)
            x:queueEvent("key", 30, false)
            x:queueEvent("timer", 999999)
            x:queueEvent("modem_message", "right", 4210, 4210, "junk", 5)
            x:queueEvent("char", "a")
        end)
    end
    local firstNext
    local start = s.time
    local r2 = s:boot({ untilFn = function(x)
        if not firstNext and x.nextSeen then firstNext = x.nextSeen end
        return phaseSeen(x, "plant") ~= nil
    end })
    check("C8: countdown finishes with events dropped", r2 == "until", report(s))
    local m, sec = (firstNext or ""):match("Next: plant in (%d+):(%d+)")
    local left = m and (tonumber(m) * 60 + tonumber(sec))
    check("C8: resumes with 85..90 s", left and left >= 85 and left <= 90, firstNext)
    local waited = s.time - start
    check("C8: then waits about that long", waited >= 89 and waited < 140, waited)
    clean(s, "C8")
end

-- Reboots at every command ---------------------------------------------------
local REBOOT_TREES = { { 1, 1, 3 }, { 2, 2, 4 }, { 4, 3, 2 }, { 5, 1, 5 } }
if want("C9") then
    local base = farm({ trees = REBOOT_TREES })
    base:boot({ untilFn = untilCycle })
    local K = base.cmds
    check("C9: baseline cycle completes", untilCycle(base), report(base))
    local bad, runs = nil, 0
    for n = 1, K do
        for _, when in ipairs({ "before", "after" }) do
            local s = farm({ trees = REBOOT_TREES, keepCmdLog = false })
            local r1 = s:boot({ untilFn = untilCycle, crashAt = { n = n, when = when } })
            local r2 = (r1 == "crash") and s:boot({ untilFn = untilCycle }) or r1
            runs = runs + 1
            local why
            if r2 ~= "until" then why = "cycle not completed: " .. report(s)
            elseif #s.violations > 0 then why = s.violations[1]
            elseif treeLogsLeft(s) > 0 then why = "logs left " .. select(2, s:logsInTreeSquares())
            elseif #s.overflow > 0 then why = "screen overflow" end
            if why and not bad then bad = ("crash %s command %d: %s"):format(when, n, why) end
        end
    end
    check(("C9: reboot before and after each of %d commands (%d runs): every run recovers, completes the cycle, no log left"):format(K, runs), bad == nil, bad)
end

local function cycleWhy(s)
    if s.result ~= "until" then return "cycle not completed: " .. report(s) end
    if #s.violations > 0 then return s.violations[1] end
    if treeLogsLeft(s) > 0 then return "logs left " .. select(2, s:logsInTreeSquares()) end
    if #s.overflow > 0 then return "screen overflow" end
    if s.pendingOther then return "left two out" end
end

if want("C10") then
    local TURNS = { turnLeft = true, turnRight = true }
    for _, f in ipairs(S.FACINGS) do
        local function mk(o)
            o = o or {}
            local s = farm({ facing = f, trees = REBOOT_TREES, keepCmdLog = o.log or false })
            s:placeTurtle(3, 2, 0, 0)
            return s
        end
        local base = mk({ log = true })
        base:boot({ untilFn = untilCycle })
        check("C10 " .. f .. ": baseline from mid-column completes", untilCycle(base), report(base))
        local K0
        for _, e in ipairs(base.cmdLog) do
            if not K0 and e.u == 0 and e.v == 0 and e.h == 0 and e.n > 5 then K0 = e.n + 25 end
        end
        local bad, headBad, runs, turnCuts = nil, nil, 0, 0
        for n = 1, K0 do
            for _, when in ipairs({ "before", "after" }) do
                local s = mk()
                local real, saved
                local r1 = s:boot({ untilFn = untilCycle, crashAt = { n = n, when = when } })
                if r1 == "crash" then
                    real, saved = s:facingName(), (s:state() or {}).heading
                    s:boot({ untilFn = untilCycle })
                end
                runs = runs + 1
                local why = cycleWhy(s)
                if why and not bad then bad = ("crash %s command %d (%s): %s"):format(when, n, base.cmdLog[n].name, why) end
                local prev = base.cmdLog[n - 1]
                if when == "before" and prev and TURNS[prev.name] and r1 == "crash" then
                    turnCuts = turnCuts + 1
                    if real ~= saved and not headBad then headBad = ("command %d: real %s saved %s"):format(n, real, tostring(saved)) end
                end
            end
        end
        check(("C10 %s: reboot before/after each of the first %d commands (turns, probe, way home; %d runs)"):format(f, K0, runs),
            bad == nil, bad)
        check(("C10 %s: after a reboot between turns (%d cases) the saved heading is the real facing"):format(f, turnCuts),
            headBad == nil and turnCuts > 5, headBad)
        -- power cut at every disk change (state file truncated mid-write)
        local fbad
        for k = 1, 120 do
            local s = mk()
            local r1 = s:boot({ untilFn = untilCycle, fsCrashAfter = k })
            if r1 == "crash" then s:boot({ untilFn = untilCycle }) end
            local why = cycleWhy(s)
            if why and not fbad then fbad = ("disk change %d: %s"):format(k, why) end
        end
        check("C10 " .. f .. ": power cut at each of the first 120 disk changes (files cut mid-write)", fbad == nil, fbad)
        -- state deleted while in a column
        local s = mk()
        s.beforeCommand = function(sim, e)
            if e.h == 0 and e.u == 3 and e.v >= 1 and e.v <= 3 and phaseSeen(sim, "harvest") and sim.trips[1] then
                sim.beforeCommand = nil
                sim.disk.files["tree_farm_state"] = nil
                sim.disk.files["tree_farm_state.tmp"] = nil
                sim:crash()
            end
        end
        local r1 = s:boot({ untilFn = untilCycle })
        s:boot({ untilFn = untilCycle })
        check("C10 " .. f .. ": state deleted while in a column: recovers", r1 == "crash" and cycleWhy(s) == nil,
            r1 .. " " .. tostring((cycleWhy(s))))
    end
end

-- GPS ------------------------------------------------------------------------
local function movesTurns(s, t0, t1)
    return s:countCmds(function(e)
        return e.t >= t0 and e.t <= t1 and (e.name == "forward" or e.name == "back" or e.name == "up" or e.name == "down"
            or e.name == "turnLeft" or e.name == "turnRight")
    end)
end

if want("C11") then
    -- trigger(s, e) decides when the GPS goes; it comes back 70 s later
    local cases = {
        { "at start-up", nil },
        { "at a column checkpoint", function(sim, e) return e.name == "forward" and e.ok and phaseSeen(sim, "harvest")
            and (function() local u, v = sim:turtleFarm(); return u == 3 and v == 4 end)() end },
        { "at home after the run", function(sim, e) return e.name == "forward" and e.ok and #sim.trips >= 2 end },
        { "during a probe", function(sim, e) return e.name == "back" and e.ok end },
    }
    for _, c in ipairs(cases) do
        local name = "C11 GPS lost " .. c[1]
        local s = farm({ trees = { { 1, 1, 3 } } })
        local t0
        local gpsDown = function(sim)
            sim.gps.up = false
            t0 = sim.time
            sim:after(70, function(x) x.gps.up = true end)
        end
        if not c[2] then
            gpsDown(s)
        else
            s.onCommand = function(sim, e)
                if not t0 and c[2](sim, e) then gpsDown(sim) end
            end
        end
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        check(name .. ": continues when restored", r == "until", report(s))
        check(name .. ": the GPS did go", t0 ~= nil)
        if t0 then
            check(name .. ": no move or turn while unavailable", movesTurns(s, t0 + 0.5, t0 + 70) == 0,
                movesTurns(s, t0 + 0.5, t0 + 70))
            check(name .. ": says so", s:saw("No GPS fix, retrying in") ~= nil)
        end
        clean(s, name)
    end
    -- retries every 30 s (2 tries of 2 s, then 30 s)
    local s = farm({})
    s.gps.up = false
    s:boot({ maxTime = 100 })
    check("C11: tries 2 locates, then waits 30 s", s.gpsCalls == 6, s.gpsCalls)
    check("C11: no command at all while no fix at start", s.cmds == 0, s.cmds)
end

-- Mismatch and outside ----------------------------------------------------------
if want("C12") then
    do
        local s = farm({ trees = { { 1, 1, 3 }, { 4, 3, 4 } } })
        local done = false
        s.onCommand = function(sim, e)
            if not done and e.name == "forward" and e.ok and phaseSeen(sim, "harvest") and sim.trips[1] then
                local u, v = sim:turtleFarm()
                if u == 0 and v == 3 then
                    done = true
                    local x, y, z = sim:toWorld(0, 1, 0)
                    sim.turtle.x, sim.turtle.y, sim.turtle.z = x, y, z
                end
            end
        end
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        check("C12: teleported along a path: harvest still completes", r == "until" and done, report(s))
        check("C12: mismatch shown", s:saw("GPS mismatch: expected") ~= nil)
        check("C12: all trees felled (run restarted)", treeLogsLeft(s) == 0)
        clean(s, "C12")
    end
    for _, c in ipairs({ { "outside the farm", -5, 2, 0 }, { "on a path at h = 1", 0, 2, 1 }, { "diagonal past a corner", -1, -1, 0 } }) do
        local name = "C12 start " .. c[1]
        local s = farm({})
        s:placeTurtle(c[2], c[3], c[4], 0)
        local r = s:boot({ maxTime = 120 })
        check(name .. ": never moves or turns", movesTurns(s, 0, 1e9) == 0, movesTurns(s, 0, 1e9))
        check(name .. ": says where and what to do", s:saw("Outside the farm at") ~= nil and flat(s):find("Put me back home", 1, true) ~= nil)
        check(name .. ": outside alert", everRaised(s, "outside", "crit") ~= nil)
        check(name .. ": rechecks every 30 s", s.gpsCalls >= 4 and s.gpsCalls <= 6, s.gpsCalls)
    end
end

-- Obstacles --------------------------------------------------------------------
if want("C13") then
    do
        local s = farm({ N = 1, L = 4 })
        s:setF(0, 1, 0, LEAVES)   -- in front of home
        s:setF(0, 4, 0, LOG)      -- top of the column
        s:setF(1, 5, 0, LEAVES)   -- end row
        s:setF(3, 2, 0, LOG)      -- the other column
        s:setF(3, 1, 0, LEAVES)   -- bottom of the other column
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        check("C13: oak leaves and logs on paths dug", r == "until" and s:getF(0, 1, 0) == nil and s:getF(0, 4, 0) == nil
            and s:getF(1, 5, 0) == nil and s:getF(3, 2, 0) == nil and s:getF(3, 1, 0) == nil, report(s))
        clean(s, "C13 leaves and logs")
    end
    local blockers = { COBBLE, SAP, "minecraft:water", "minecraft:snow", "minecraft:short_grass", "minecraft:chest",
        "computercraft:turtle_normal", "player" }
    for _, b in ipairs(blockers) do
        local name = "C13 " .. b .. " on a path"
        local s = farm({ N = 1, L = 4 })
        local function put(on)
            if b == "player" then
                local x, y, z = s:toWorld(0, 3, 0)
                s.obstacles[S.key(x, y, z)] = on or nil
            else
                s:setF(0, 3, 0, on and b or nil)
            end
        end
        put(true)
        local r = s:boot({ untilFn = function(x) return x:saw("Blocked at (0,3,0)") ~= nil and x.time > 40 end })
        check(name .. ": waits with the message", r == "until", report(s))
        local u, v = s:turtleFarm()
        check(name .. ": waits in front of it", u == 0 and v == 2, u .. "," .. v)
        check(name .. ": not destroyed", b == "player" or s:getF(0, 3, 0) == b)
        check(name .. ": blocked alert", everRaised(s, "blocked", "warn") ~= nil)
        local removedAt = s.time
        put(false)
        local entered
        s.onCommand = function(sim, e)
            local uu, vv = sim:turtleFarm()
            if not entered and uu == 0 and vv == 3 then entered = sim.time end
        end
        r = s:boot({ untilFn = untilPhase("wait_plant") })
        check(name .. ": goes on after a reboot too", r == "until", report(s))
        -- same again without a reboot: resumes within 5 s of removal
        local s2 = farm({ N = 1, L = 4 })
        s = s2
        put(true)
        local tRemove
        s2.onCommand = function(sim, e)
            if not tRemove and sim:saw("Blocked at (0,3,0)") then
                tRemove = sim.time + 12
                sim:at(tRemove, function() put(false) end)
            end
            local uu, vv = sim:turtleFarm()
            if tRemove and not entered and uu == 0 and vv == 3 then entered = sim.time end
        end
        entered = nil
        r = s2:boot({ untilFn = untilPhase("wait_plant") })
        check(name .. ": resumes within 5 s of removal", r == "until" and entered and entered - tRemove <= 5.5,
            tostring(entered and (entered - tRemove)))
        clean(s2, name)
    end
end

-- Fuel ---------------------------------------------------------------------------
if want("C14") then
    local s = setupFarm({ fuel = 0, inputs = { "", "", "y" }, N = 2, L = 3, ceiling = 14,
        trees = { { 1, 1, 12 }, { 2, 2, 12 }, { 4, 3, 12 }, { 5, 1, 12 } } })
    s.disk.files["tree_farm.cfg"] = nil
    s.inputs = { "", "2", "3", "y" }
    local firstDrop
    s.beforeCommand = function(sim, e)
        if not firstDrop and e.name == "drop" and e.u == 0 and e.v == 0 and e.hd == 2 then
            firstDrop = { slot1 = sim:slot(1) and sim:slot(1).count or 0, fuel = sim.turtle.fuel, n = e.n }
        end
    end
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    check("C14: empty tank: setup and a run complete", r == "until", report(s))
    check("C14: logs dropped at home", firstDrop ~= nil)
    if firstDrop then
        check("C14: slot 1 is 64 before logs are dropped", firstDrop.slot1 == 64, firstDrop.slot1)
        check("C14: tank burned to fuelTarget (396) first", firstDrop.fuel >= 396, firstDrop.fuel)
    end
    clean(s, "C14")
end

if want("C15") then
    do
        local s = setupFarm({ fuel = 0, inputs = { "", "", "", "y" }, N = 4, L = 14 })
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        local has114 = false
        for _, n in ipairs(s.trips) do if n == 114 then has114 = true end end
        local refill = false
        for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refill = true end end
        check("C15: 64 logs, empty tank, 4 x 14: first run completes", r == "until", report(s))
        check("C15: walks all 114 moves", has114, table.concat(s.trips, ","))
        check("C15: no refill return", not refill)
        clean(s, "C15 first run")
    end
    do
        local s = farm({ fuel = 130, trees = { { 1, 1, 5 }, { 2, 2, 5 }, { 4, 2, 5 }, { 5, 3, 5 } } })
        s.onCommand = function(sim, e)
            if e.name == "digUp" and not sim.emptied then
                sim.emptied = true
                sim:give(1, nil)
                sim.turtle.fuel = 70
            end
        end
        local r = s:boot({ untilFn = untilPhase("wait_plant") })
        local burned = s:countCmds(function(e) return e.name == "refuel" and e.sel ~= 1 and not (e.u == 0 and e.v == 0) end)
        check("C15: slot 1 emptied mid-run: collected logs burned on the way", r == "until" and burned > 0, burned)
        clean(s, "C15 slot 1 emptied")
    end
    do
        local s = farm({ trees = { { 4, 2, 3 } } })
        local minFuel, tWait, tAdd, left, homeAt = 1e9, nil, nil, nil, nil
        s.onCommand = function(sim, e)
            if not sim.drained and e.name == "forward" and phaseSeen(sim, "harvest") and sim.trips[1] then
                local u, v = sim:turtleFarm()
                if u == 3 and v == 3 then
                    sim.drained = true
                    for i = 1, 16 do if sim:slot(i) and sim:slot(i).name == LOG then sim:give(i, nil) end end
                    sim.turtle.fuel = 40
                end
            end
            if sim.drained and type(sim.turtle.fuel) == "number" and sim.turtle.fuel < minFuel then minFuel = sim.turtle.fuel end
            if tAdd and not left and e.name == "forward" and e.ok and e.t > tAdd then left = e.t end
        end
        local r = s:boot({ untilFn = function(sim)
            if sim.drained and not tWait and sim:saw("Low fuel: put oak logs in slot 1") then
                local u, v = sim:turtleFarm()
                homeAt = (u == 0 and v == 0)
                tWait, tAdd = sim.time, sim.time + 40
                sim:at(tAdd, function(x) x:give(1, LOG, 64) end)
            end
            return phaseSeen(sim, "wait_plant") ~= nil
        end })
        local refill = false
        for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refill = true end end
        check("C15: no logs and below lowMark: returns home (refill)", refill and homeAt, report(s))
        check("C15: without running dry", minFuel > 0, minFuel)
        check("C15: waits at home below departMin", tWait ~= nil)
        check("C15: no move while waiting for logs", tWait and s:countCmds(function(e)
            return (e.name == "forward" or e.name == "back") and e.ok and e.t > tWait and e.t < tAdd end) == 0)
        check("C15: leaves once logs are added", r == "until" and left ~= nil, report(s))
        clean(s, "C15 low fuel")
    end
end

if want("C16") then
    local s = farm({ trees = REBOOT_TREES })
    s.turtle.fuel = "unlimited"
    local r = s:boot({ untilFn = untilCycle })
    check("C16: unlimited fuel: full cycle", r == "until", report(s))
    check("C16: no refuel calls", (s.counts.refuel or 0) == 0, s.counts.refuel)
    check("C16: slot 1 logs untouched", s:slot(1) and s:slot(1).count == 64)
    clean(s, "C16")
end

-- Inventory -----------------------------------------------------------------------
if want("C17") then
    local s = farm({ trees = { { 1, 1, 3 }, { 2, 2, 4 }, { 4, 3, 2 }, { 5, 1, 5 } } })
    s.onCommand = function(sim, e)
        if e.name == "dig" and not sim.filled then
            sim.filled = true
            for i = 5, 15 do sim:give(i, DIRT, 1) end
        end
    end
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    local refills = 0
    for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refills = refills + 1 end end
    check("C17: fewer than 2 free slots: harvest still finishes", r == "until", report(s))
    check("C17: one refill return", refills == 1, refills)
    check("C17: all trees felled", treeLogsLeft(s) == 0)
    local left = s:chestF(-1, 0)
    check("C17: no logs in the left chest", s:chestCount(left, LOG) == 0)
    check("C17: no logs in slots 2 and 3", not (s:slot(2) and s:slot(2).name == LOG) and not (s:slot(3) and s:slot(3).name == LOG))
    check("C17: junk unloaded into the left chest", s:chestCount(left, DIRT) == 11, s:chestCount(left, DIRT))
    check("C17: logs in the log chest", s:chestCount(s:chestF(0, -1), LOG) == 14, s:chestCount(s:chestF(0, -1), LOG))
    clean(s, "C17")
end

-- One home routine at start-up (recovery), then a long wait.
local function homeOnce(o)
    o.state = o.state or { phase = "wait_harvest", waitLeft = 1000 }
    o.saplings = o.saplings or 0
    local s = farm(o)
    return s
end
local function sucksBetween(s, t0, t1) return s:countCmds(function(e) return e.name == "suck" and e.t >= t0 and e.t <= t1 end) end

if want("C18") then
    do
        local s = homeOnce({})
        local left = s:chestF(-1, 0)
        s:chestPut(left, 1, SAP, 64); s:chestPut(left, 2, SAP, 30); s:chestPut(left, 3, SAP, 64); s:chestPut(left, 4, SAP, 10)
        s:give(2, SAP, 50)
        local r = s:boot({ untilFn = untilWaiting })
        check("C18 top-up: home routine done", r == "until", report(s))
        check("C18 top-up: slots 2 and 3 full", s:slot(2).count == 64 and s:slot(3) and s:slot(3).count == 64)
        check("C18 top-up: surplus returned", s:chestCount(left, SAP) == 168 + 50 - 128, s:chestCount(left, SAP))
        check("C18 top-up: nothing else held", s:countT(nil, 4, 16) == 0)
        clean(s, "C18 top-up")
    end
    do
        local s = homeOnce({})
        local left = s:chestF(-1, 0)
        s:chestPut(left, 1, SAP, 64)
        s:give(2, DIRT, 5)
        local r = s:boot({ untilFn = untilWaiting })
        local moveOut, firstSuck
        for _, e in ipairs(s.cmdLog) do
            if not moveOut and e.name == "transferTo" and e.sel == 2 then moveOut = e.n end
            if not firstSuck and e.name == "suck" then firstSuck = e.n end
        end
        check("C18 wrong item in slot 2: moved out before the top-up", r == "until" and moveOut and firstSuck and moveOut < firstSuck)
        check("C18 wrong item in slot 2: slot 2 holds saplings", s:slot(2) and s:slot(2).name == SAP)
        check("C18 wrong item in slot 2: dirt went into the left chest", s:chestCount(left, DIRT) == 5)
        clean(s, "C18 wrong item")
    end
    do
        local s = homeOnce({ state = { phase = "wait_harvest", waitLeft = 60 } })
        local left = s:chestF(-1, 0)
        s:chestPut(left, 1, STICK, 3); s:chestPut(left, 2, SAP, 64)
        local r = s:boot({ untilFn = function(x) return x.nextSeen and x.time > 20 end })
        local t1 = s.time
        check("C18 sticks first: home routine done", r == "until", report(s))
        check("C18 sticks first: exactly one suck in that home routine", sucksBetween(s, 0, t1) == 1, sucksBetween(s, 0, t1))
        check("C18 sticks first: sticks returned", s:chestCount(left, STICK) == 3 and s:countT(STICK) == 0)
        check("C18 sticks first: message", s:saw("Left chest gave minecraft:stick, trying") ~= nil)
        s:chestPut(left, 1, nil)
        local r2 = s:boot({ untilFn = untilPhase("harvest") })
        check("C18 sticks first: a later home routine takes saplings once removed", r2 == "until" and s:countT(SAP, 2, 3) == 64,
            s:countT(SAP, 2, 3))
        clean(s, "C18 sticks first")
    end
    do
        local s = homeOnce({})
        local r = s:boot({ untilFn = untilWaiting })
        check("C18 empty chest: one suck, stops", r == "until" and (s.counts.suck or 0) == 1, s.counts.suck)
        clean(s, "C18 empty chest")
    end
    do
        local s = homeOnce({})
        local left = s:chestF(-1, 0)
        s:chestPut(left, 1, SAP, 20)
        s:give(6, STICK, 4); s:give(7, APPLE, 2)
        local r = s:boot({ untilFn = untilWaiting })
        local lastSuck, stickDrop
        for _, e in ipairs(s.cmdLog) do
            if e.name == "suck" then lastSuck = e.n end
            if e.name == "drop" and (e.item == STICK or e.item == APPLE) then stickDrop = stickDrop or e.n end
        end
        check("C18 own sticks and apples: dropped after the top-up", r == "until" and lastSuck and stickDrop and stickDrop > lastSuck)
        check("C18 own sticks and apples: in the left chest", s:chestCount(left, STICK) == 4 and s:chestCount(left, APPLE) == 2)
        check("C18: no item ever dropped in the world", #s.worldDrops == 0)
        clean(s, "C18 own sticks")
    end
end

if want("C19") then
    do
        local s = farm({ state = { phase = "plant" }, saplings = 0 })
        local r = s:boot({ untilFn = untilPhase("wait_harvest") })
        check("C19 no saplings: plant phase skipped", r == "until" and (s.counts.place or 0) == 0, report(s))
        check("C19 no saplings: message", s:saw("No saplings: planting skipped") ~= nil)
        check("C19 no saplings: did not leave home", #s.trips <= 1, #s.trips)
        clean(s, "C19 none")
    end
    do
        local s = farm({ state = { phase = "plant" }, saplings = 3 })
        local r = s:boot({ untilFn = untilPhase("wait_harvest") })
        local refills = 0
        for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refills = refills + 1 end end
        local planted = 0
        for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 0) == SAP then planted = planted + 1 end end
        check("C19 run out: phase ends", r == "until", report(s))
        check("C19 run out: one restock return", refills == 1, refills)
        check("C19 run out: the 3 saplings planted", planted == 3, planted)
        check("C19 run out: then skipped with the message", s:saw("No saplings: planting skipped") ~= nil)
        clean(s, "C19 run out")
    end
    do
        local s = farm({ state = { phase = "plant" }, saplings = 3 })
        s.onCommand = function(sim, e)
            if e.name == "place" and not sim.restocked then
                sim.restocked = true
                sim:chestPut(sim:chestF(-1, 0), 5, SAP, 64)
            end
        end
        local r = s:boot({ untilFn = untilPhase("wait_harvest") })
        local planted = 0
        for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 0) == SAP then planted = planted + 1 end end
        check("C19 restocked: every square planted after one restock", r == "until" and planted == #treeSquares(s), planted)
        clean(s, "C19 restocked")
    end
end

if want("C20") then
    local cases = {
        { "log chest missing", "No log chest behind me", function(s) s:setF(0, -1, 0, nil) end,
          function(s) s:setF(0, -1, 0, "minecraft:chest") end },
        { "log chest full", "Log chest full", function(s) local c = s:chestF(0, -1); for i = 1, 27 do s:chestPut(c, i, COBBLE, 64) end end,
          function(s) s:chestPut(s:chestF(0, -1), 5, nil) end },
        { "left chest missing", "No chest on my left", function(s) s:setF(-1, 0, 0, nil) end,
          function(s) s:setF(-1, 0, 0, "minecraft:chest") end },
    }
    for _, c in ipairs(cases) do
        local name = "C20 " .. c[1]
        local s = homeOnce({})
        s:give(5, LOG, 10); s:give(6, STICK, 3)
        c[3](s)
        local r = s:boot({ untilFn = function(x) return x:saw(c[2]) ~= nil and x.time > 50 end })
        check(name .. ": waits with the message", r == "until" and not s.nextSeen, report(s))
        check(name .. ": chest alert", everRaised(s, "chest", "warn") and everRaised(s, "chest").title == c[2])
        local u, v = s:turtleFarm()
        check(name .. ": waits at home", u == 0 and v == 0)
        c[4](s)
        local r2 = s:boot({ untilFn = untilWaiting })
        check(name .. ": continues once fixed", r2 == "until", report(s))
        check(name .. ": logs and sticks delivered", s:chestCount(s:chestF(0, -1), LOG) == 10 and s:chestCount(s:chestF(-1, 0), STICK) == 3)
        check(name .. ": nothing dropped in the world", #s.worldDrops == 0)
        clean(s, name)
    end
    -- the same without a reboot: the wait retries every 30 s
    local s = homeOnce({})
    s:give(5, LOG, 10)
    s:setF(0, -1, 0, nil)
    s:at(70, function(x) x:setF(0, -1, 0, "minecraft:chest") end)
    local r = s:boot({ untilFn = untilWaiting })
    check("C20 log chest placed while waiting: continues", r == "until" and s.time < 110 and s:chestCount(s:chestF(0, -1), LOG) == 10,
        report(s))
end


if want("C20") then
    -- Left chest full (user decision after the first playtest): keep the
    -- leftovers, farm on, alert meanwhile; wait only when almost full.
    local function fullLeft(s) local c = s:chestF(-1, 0); for i = 1, 27 do s:chestPut(c, i, COBBLE, 64) end; return c end
    do
        local s = homeOnce({ state = { phase = "wait_harvest", waitLeft = 200 } })
        s:give(5, LOG, 10); s:give(6, STICK, 3); s:give(7, APPLE, 2)
        local c = fullLeft(s)
        local r = s:boot({ untilFn = function(x) return x.nextSeen and x.time > 20 end })
        check("C20 left chest full: does not wait, goes on to the countdown", r == "until", report(s))
        check("C20 left chest full: logs still unloaded", s:chestCount(s:chestF(0, -1), LOG) == 10)
        check("C20 left chest full: keeps the leftovers", s:countT(STICK) == 3 and s:countT(APPLE) == 2)
        check("C20 left chest full: alert raised", lastCond(s, "chest") and lastCond(s, "chest").title == "Left chest full")
        check("C20 left chest full: on screen", flat(s):find("Left chest full: make room", 1, true) ~= nil, flat(s))
        check("C20 left chest full: nothing dropped in the world", #s.worldDrops == 0)
        -- room made while waiting between phases: unloaded at the next try, alert cleared
        s:chestPut(c, 3, nil); s:chestPut(c, 4, nil)
        local r2 = s:boot({ untilFn = function(x) return x.nextSeen and x.time > 120 end })
        local _, st = hubReplay(s)
        check("C20 left chest full: room made: leftovers unloaded", r2 == "until" and s:countT(STICK) == 0 and s:countT(APPLE) == 0)
        check("C20 left chest full: alert raised then cleared on the hub", st.chest and st.chest.opened and st.chest.cleared)
        check("C20 left chest full: screen note gone", not flat(s):find("Left chest full", 1, true), flat(s))
        clean(s, "C20 left full")
    end
    do
        -- room made during the countdown without a reboot
        local s = homeOnce({ state = { phase = "wait_harvest", waitLeft = 300 } })
        s:give(6, STICK, 3)
        local c = fullLeft(s)
        s:at(40, function(x) x:chestPut(c, 9, nil) end)
        local r = s:boot({ untilFn = function(x) return x.time > 120 end })
        check("C20 left chest full: retried every 30 s while waiting at home", r == "until" and s:countT(STICK) == 0
            and s:chestCount(c, STICK) == 3)
    end
    do
        -- almost full: waits at home with the message until there is room
        local s = homeOnce({})
        for i = 4, 15 do s:give(i, "minecraft:junk_" .. i, 1) end -- 12 different items, 1 slot free
        local c = fullLeft(s)
        local r = s:boot({ untilFn = function(x) return x:saw("Left chest full. Fix it") ~= nil and x.time > 50 end })
        check("C20 left chest full and turtle almost full: waits with the message", r == "until" and not s.nextSeen, report(s))
        for i = 1, 27 do s:chestPut(c, i, nil) end
        local r2 = s:boot({ untilFn = untilWaiting })
        check("C20 almost full: continues once there is room", r2 == "until" and s:countT(nil, 4, 16) == 0, report(s))
        clean(s, "C20 almost full")
    end
    do
        -- a full left chest during harvests: farms on, then waits when almost full; no return loop
        local s = farm({ trees = REBOOT_TREES, cfg = "return { plantDelay = 2, harvestDelay = 2 }" })
        for i = 4, 14 do s:give(i, "minecraft:junk_" .. i, 1) end -- 11 leftovers, 2 slots free
        s.leafDrops = function(sim)
            sim.leafN = (sim.leafN or 0) + 1
            if sim.leafN % 3 == 0 then return "minecraft:leafjunk_" .. sim.leafN, 1 end
        end
        fullLeft(s)
        local r = s:boot({ untilFn = function(x) return x:saw("Left chest full. Fix it") ~= nil and x.time > 600 end, maxTime = 3000 })
        local refills = 0
        for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refills = refills + 1 end end
        local u, v = s:turtleFarm()
        check("C20 full left chest while farming: farmed on, then waits at home when almost full",
            r == "until" and u == 0 and v == 0 and s.counts.dig and s.counts.dig > 0, report(s))
        check(("C20 full left chest while farming: no return loop (%d refill, %d trips)"):format(refills, #s.trips), refills <= 2 and #s.trips <= 6, refills .. " refills, "
            .. #s.trips .. " trips")
        check("C20 full left chest while farming: alert stayed raised", lastCond(s, "chest") ~= nil)
        clean(s, "C20 farming")
    end
    do
        -- sapling top-up still works while holding leftovers
        local s = homeOnce({})
        s:give(6, STICK, 3); s:give(7, APPLE, 2); s:give(8, DIRT, 5)
        local c = s:chestF(-1, 0)
        for i = 1, 27 do s:chestPut(c, i, SAP, 64) end
        local r = s:boot({ untilFn = untilWaiting })
        check("C20 full chest of saplings, holding leftovers: top-up fills slots 2 and 3", r == "until"
            and s:countT(SAP, 2, 3) == 128, s:countT(SAP, 2, 3))
        local kept = 0
        for i = 4, 16 do if s:slot(i) then kept = kept + 1 end end
        check("C20 full chest of saplings: two leftovers go in the freed slots, one is kept", kept == 1, kept)
        check("C20 full chest of saplings: alert raised for the kept one", lastCond(s, "chest") and lastCond(s, "chest").title == "Left chest full")
        clean(s, "C20 saplings")
    end
end

-- Stopping --------------------------------------------------------------------------
if want("C21") then
    do
        local s = farm({ trees = { { 2, 2, 5 }, { 4, 3, 3 } } })
        s.onCommand = function(sim, e) if e.name == "digUp" and not sim.q then sim.q = true; sim:pressQ() end end
        local r = s:boot({})
        local st = s:state()
        local u, v, h = s:turtleFarm()
        check("C21 Q during a fell: program returns normally", r == "ok", report(s))
        check("C21 Q during a fell: the tree is finished", s:getF(4, 3, 0) == nil and s:getF(4, 3, 2) == nil)
        check("C21 Q during a fell: no further tree started", s:getF(2, 2, 0) == LOG)
        check("C21 Q during a fell: at home", u == 0 and v == 0 and h == 0)
        check("C21 Q during a fell: unloaded", s:chestCount(s:chestF(0, -1), LOG) == 3, s:chestCount(s:chestF(0, -1), LOG))
        check("C21 Q during a fell: says stopped at home", s:output():find("Stopped at home", 1, true) ~= nil)
        check("C21 Q mid-route: nothing in returning (run restarts)", st.phase == "harvest" and st.returning == nil)
        local r2 = s:boot({ untilFn = untilPhase("wait_plant") })
        check("C21 Q mid-route: next start does the whole run", r2 == "until" and treeLogsLeft(s) == 0, report(s))
        clean(s, "C21 Q fell")
    end
    do
        local s = farm({})
        s.onCommand = function(sim, e)
            if e.name == "forward" and not sim.q and phaseSeen(sim, "harvest") and sim.trips[1] then
                local u, v = sim:turtleFarm()
                if u == 3 then sim.q = true; sim:push(0.1, { "key", S.KEY_Q, false, n = 3 }) end
            end
        end
        local r = s:boot({})
        local u, v = s:turtleFarm()
        check("C21 Q pressed during a move: honoured", r == "ok" and u == 0 and v == 0, report(s))
    end
    do
        local s = farm({})
        s.gps.up = false
        s:at(10, function(x) x:pressQ() end)
        local r = s:boot({ maxTime = 300 })
        check("C21 Q during a GPS wait: stops at once", r == "ok" and s.time < 12, report(s))
        check("C21 Q during a GPS wait: says where", s:output():find("Stopped", 1, true) ~= nil)
    end
    do
        local s = farm({ state = { phase = "wait_plant", waitLeft = 500 } })
        s:at(60, function(x) x:pressQ() end)
        local r = s:boot({})
        check("C21 Q during a wait phase: stops at once", r == "ok" and s.time < 62, report(s))
    end
    -- Ctrl+T at every command of a harvest run
    local base = farm({ trees = { { 1, 1, 3 }, { 5, 2, 2 } } })
    base:boot({ untilFn = untilPhase("wait_plant") })
    local K = base.cmds
    local bad
    for n = 1, K do
        local s = farm({ trees = { { 1, 1, 3 }, { 5, 2, 2 } }, keepCmdLog = false })
        s.beforeCommand = function(sim, e) if e.n == n then sim:push(0.01, { "terminate", n = 1 }) end end
        local r1 = s:boot({ untilFn = untilPhase("wait_plant") })
        local said = s:output():find("Stopped. Run tree_farm to resume.", 1, true) ~= nil
        s.beforeCommand = nil
        local r2 = (r1 == "ok") and s:boot({ untilFn = untilPhase("wait_plant") }) or r1
        local why
        if r1 ~= "ok" or not said then why = "Ctrl+T: " .. tostring(r1) .. " " .. tostring(s.err)
        else why = cycleWhy(s) end
        if why and not bad then bad = ("Ctrl+T at command %d: %s"):format(n, why) end
    end
    check(("C21 Ctrl+T at each of %d commands: returns normally, next start recovers"):format(K), bad == nil, bad)
end

if want("C22") then
    local cases = {
        { "syntax", "return { plantDelay = ", "bad syntax" },
        { "unknown key", "return { plantDelay = 5, wateringDelay = 3 }", "unknown setting wateringDelay" },
        { "out of range", "return { harvestDelay = 4000 }", "harvestDelay must be a whole number 0-3600" },
        { "negative", "return { plantDelay = -1 }", "plantDelay must be a whole number" },
        { "wrong type", "return { plantDelay = \"2\" }", "plantDelay must be a number" },
        { "not a table", "return 5", "must return" },
    }
    for _, c in ipairs(cases) do
        local name = "C22 bad config (" .. c[1] .. ")"
        local s = farm({ cfg = c[2] })
        local r = s:boot({ maxTime = 60 })
        check(name .. ": returns normally", r == "ok", report(s))
        check(name .. ": named", s:output():find(c[3], 1, true) ~= nil, s:output())
        check(name .. ": no movement (no turtle command at all)", s.cmds == 0, s.cmds)
        local crit
        for _, m in ipairs(s:hubMessages()) do
            for _, e in ipairs(m.msg.events or {}) do if e.sev == "crit" and e.title == "tree_farm bad config" then crit = e end end
        end
        check(name .. ": crit sent", crit ~= nil)
    end
    local s = farm({ cfg = false })
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    check("C22 missing config: defaults", r == "until")
    local st = s:state()
    check("C22 missing config: plantDelay 120", st.waitLeft == 120, st.waitLeft)
end

if want("C23") then
    local s = farm({})
    s:setF(0, 2, 0, COBBLE)
    s:boot({ untilFn = function(x) return x:saw("Blocked at (0,2,0)") ~= nil and x.time > 20 end })
    local txt = s:screenText()
    check("C23: screen shows the phase", txt:find("HARVEST", 1, true) ~= nil, txt)
    check("C23: position", txt:find("Pos u=0 v=1 h=0", 1, true) ~= nil)
    check("C23: fuel", txt:find("Fuel %d+") ~= nil)
    check("C23: saplings", txt:find("Saplings %d+") ~= nil)
    check("C23: the problem and what to do", txt:find("Blocked at (0,2,0) by", 1, true) ~= nil and txt:find("Remove it", 1, true) ~= nil)
    check("C23: retry countdown", txt:find("Retrying in %ds") ~= nil)
    check("C23: 13 rows of 39", #s:screen() == 13 and #s:screen()[1] == 39 and #s.overflow == 0)
    for _, row in ipairs(s:screen()) do if #row ~= 39 then check("C23: row width", false, row) end end
end

-- Updater install --------------------------------------------------------------
if want("C24") then
    local function readHost(p)
        local f = io.open(ROOT .. "/" .. p, "rb")
        if not f then return nil end
        local x = f:read("*a"); f:close()
        return x
    end
    local function headerOf(text) return tonumber((text or ""):match("^%-%-%s*version:%s*(%d+)%s*\r?\n")) end
    -- this working tree as a release would serve it (as updater/tests/sim/boot.lua does)
    local function github(branch, path)
        local body = readHost(path)
        if path == "manifest.lua" and body then
            body = body:gsub('(path%s*=%s*"([^"]+)"%s*,%s*version%s*=%s*)%d+(%s*,%s*size%s*=%s*)%d+', function(pre, p, mid)
                local b = readHost(p) or ""
                return pre .. (headerOf(b) or 0) .. mid .. #b
            end)
            body = body:gsub('(path%s*=%s*"([^"]+)"%s*,%s*size%s*=%s*)%d+', function(pre, p) return pre .. #(readHost(p) or "") end)
        end
        return body
    end
    local c = S.CC.new({ github = github })
    c:put("startup.lua", readHost("updater/startup.lua"))
    c.inputs = { "tree_farm" }
    local r = c:boot()
    check("C24: updater boots", r == "ok", r)
    for _, f in ipairs({ { "tree_farm.lua", "tree_farm/tree_farm.lua" }, { "notify.lua", "libs/notify.lua" },
        { "tree_farm.cfg", "tree_farm/tree_farm.cfg" } }) do
        check("C24: a new tree_farm computer gets " .. f[1], c:get(f[1]) == readHost(f[2]))
    end
    check("C24: and runs tree_farm", c.runs[1] and c.runs[1].name == "tree_farm", c:output())
    local src = readHost("tree_farm/tree_farm.lua")
    check("C24: tree_farm.lua starts with -- version: 1", src:sub(1, 14) == "-- version: 1\n")
    check("C24: files are UTF-8 without BOM", src:sub(1, 3) ~= "\239\187\191"
        and readHost("tree_farm/tree_farm.cfg"):sub(1, 3) ~= "\239\187\191")
end

-- Probe ----------------------------------------------------------------------------
local WAIT = { phase = "wait_harvest", waitLeft = 1000 }
local function maxOut(s)
    local worst = "legal"
    for _, p in ipairs(s.posLog) do
        if p[4] == "other" then worst = "other" elseif p[4] == "oneOut" and worst == "legal" then worst = "oneOut" end
    end
    return worst
end
local function headingName(s, hdg) return S.FACINGS[(s.farm.f0 + hdg) % 4 + 1] end

if want("C29") then
    do
        local s = farm({ N = 1, L = 8, state = WAIT })
        s:placeTurtle(0, 5, 0, 0)
        s:setF(0, 4, 0, LEAVES); s:setF(0, 6, 0, LEAVES); s:setF(1, 5, 0, SAP)
        local r = s:boot({ untilFn = untilWaiting })
        check("C29 (0,5) leaves both sides, sapling beside: recovers", r == "until", report(s))
        check("C29 (0,5): a correct heading never leaves the farm", maxOut(s) == "legal", maxOut(s))
        clean(s, "C29 (0,5)")
    end
    -- rotated turtle at each edge
    local edges = { { "left", 0, 3 }, { "right", 6, 3 }, { "bottom", 4, 0 }, { "top", 4, 4 } }
    local wentOut = 0
    for _, e in ipairs(edges) do
        for o = 0, 3 do
            local name = ("C29 %s edge, saved heading off by %d"):format(e[1], o * 90)
            local s = farm({ N = 2, L = 3, state = { phase = "wait_harvest", waitLeft = 1000 } })
            s:placeTurtle(e[2], e[3], 0, 0)
            s:presetup({ phase = "wait_harvest", waitLeft = 1000, heading = headingName(s, o) })
            local r = s:boot({ untilFn = untilWaiting })
            local stepsBack = true
            for i, p in ipairs(s.posLog) do
                if p[4] == "oneOut" then
                    wentOut = wentOut + 1
                    if not (s.posLog[i + 1] and s.posLog[i + 1][4] == "legal") then stepsBack = false end
                end
            end
            check(name .. ": recovers", r == "until", report(s))
            check(name .. ": at most one block out, then straight back in", maxOut(s) ~= "other" and stepsBack)
            clean(s, name)
        end
    end
    check("C29: some of those probes did go outside", wentOut > 0, wentOut)
    -- a wrong heading that sends the probe out at (0,3) of the left edge
    local function outProbe(o)
        o = o or {}
        local s = farm({ N = 1, L = 6, state = WAIT, keepCmdLog = o.log ~= false })
        s:placeTurtle(0, 3, 0, 0)
        s:presetup({ phase = "wait_harvest", waitLeft = 1000, heading = headingName(s, 2) })
        s:setF(0, 2, 0, LEAVES); s:setF(0, 4, 0, LEAVES); s:setF(1, 3, 0, SAP)
        return s
    end
    do
        local s = outProbe()
        s.onCommand = function(sim, e)
            local u, v = sim:turtleFarm()
            if e.name == "back" and e.ok and u == -1 and not sim.leaf then sim.leaf = true; sim:setF(0, 3, 0, LEAVES) end
        end
        local r = s:boot({ untilFn = untilWaiting })
        check("C29 oak leaf in the way of the step back: dug, back in", r == "until" and s.leaf and maxOut(s) == "oneOut", report(s))
        clean(s, "C29 leaf in the way")
    end
    do
        local s = farm({ N = 1, L = 6, state = WAIT })
        s:placeTurtle(0, 3, 0, 0)
        s:setF(0, 2, 0, LEAVES)
        local x, y, z = s:toWorld(0, 4, 0)
        s.obstacles[S.key(x, y, z)] = true
        s:at(30, function(sim) sim.obstacles[S.key(x, y, z)] = nil end)
        local r = s:boot({ untilFn = untilWaiting })
        local failedBack, okBack
        for _, e in ipairs(s.cmdLog) do
            if e.name == "back" and not e.ok and not failedBack then failedBack = e.n end
            if e.name == "back" and e.ok and failedBack and not okBack then okBack = e.n end
        end
        check("C29 failing back() tries the next cell", r == "until" and failedBack and okBack, report(s))
        clean(s, "C29 failing back")
    end
    -- reboot at every command of probe and step back, twice in a row
    do
        local base = outProbe()
        base:boot({ untilFn = untilWaiting })
        local K0 = base.cmds
        local bad, runs, waits = nil, 0, 0
        for n1 = 1, K0 do
            for _, w1 in ipairs({ "before", "after" }) do
                for n2 = 1, 10 do
                    for _, w2 in ipairs({ "before", "after" }) do
                        local s = outProbe({ log = false })
                        local r1 = s:boot({ untilFn = untilWaiting, crashAt = { n = n1, when = w1 } })
                        if r1 == "crash" then
                            local r2 = s:boot({ untilFn = untilWaiting, crashAt = { n = s.cmds + n2, when = w2 } })
                            if r2 == "crash" then s:boot({ untilFn = untilWaiting, maxTime = 3000 }) end
                        end
                        runs = runs + 1
                        local why
                        if #s.violations > 0 then why = s.violations[1]
                        elseif s.result ~= "until" then
                            if s.pendingOther and everRaised(s, "outside", "crit") then waits = waits + 1
                            else why = "did not get home: " .. report(s) end
                        end
                        if why and not bad then bad = ("%s %d, then %s %d: %s"):format(w1, n1, w2, n2, why) end
                    end
                end
            end
        end
        check(("C29: reboot at each of %d probe commands and again in the next 10 (%d runs): ends inside, never more than one out but the 8.5 A exception (%d waited for the user)")
            :format(K0, runs, waits), bad == nil, bad)
    end
end

-- Way back with a known heading ----------------------------------------------------
local function wayBack(o)
    o = o or {}
    local s = farm({ N = 1, L = 8, state = WAIT })
    s:placeTurtle(0, 3, 0, 0)
    s:setF(0, 2, 0, COBBLE); s:setF(0, 4, 0, COBBLE); s:setF(1, 3, 0, SAP)
    for _, v in ipairs(o.closed or {}) do s:setF(0, v, 0, COBBLE) end
    local ox, oy, oz = s:toWorld(0, 3, 0)
    s.onCommand = function(sim, e)
        local u, v, h = sim:turtleFarm()
        if e.name == "back" and e.ok and u == -1 and not sim.out then
            sim.out = sim.time
            if o.player then sim.obstacles[S.key(ox, oy, oz)] = true else sim:setF(0, 3, 0, COBBLE) end
        end
        if sim.out and not sim.inAt and sim:classify(u, v, h) == "legal" then
            sim.inAt = { u, v, sim.time }
            -- open the farm again so the turtle can go home
            for vv = 1, 8 do sim:setF(0, vv, 0, nil) end
            sim.obstacles[S.key(ox, oy, oz)] = nil
        end
        if o.hook then o.hook(sim, e, u, v, h) end
    end
    return s
end

if want("C30") then
    for _, kind in ipairs({ "player-like obstacle", "cobblestone" }) do
        local name = "C30 " .. kind .. " in the origin"
        local s = wayBack({ player = kind ~= "cobblestone" })
        local r = s:boot({ untilFn = untilWaiting })
        check(name .. ": back in by itself", r == "until" and s.inAt ~= nil, report(s))
        if s.inAt then
            check(name .. ": entered within 3 of the start", s.inAt[1] == 0 and math.abs(s.inAt[2] - 3) <= 3,
                s.inAt[1] .. "," .. s.inAt[2])
        end
        check(name .. ": never past a corner, up or down", maxOut(s) == "oneOut")
        clean(s, name)
    end
    -- all ways closed
    local function closed(o)
        local s = wayBack({ player = true, closed = { 1, 5, 6 }, hook = o and o.hook })
        local r = s:boot({ untilFn = function(x) return x.out and x.time > x.out + 700 end })
        return s, r
    end
    do
        local s, r = closed()
        local t0 = s.out
        check("C30 all closed: still waiting after 700 s", r == "until" and not s.inAt, report(s))
        check("C30 all closed: outside alert", everRaised(s, "outside", "crit") ~= nil)
        check("C30 all closed: message", s:saw("Cannot get back into the farm") ~= nil)
        -- moves only during the edge searches, each ends on the start cell
        local movesBetween = s:countCmds(function(e) return (e.name == "forward" or e.name == "back") and e.ok and e.t > t0 + 30 and e.t < t0 + 290 end)
        check("C30 all closed: no move between edge searches", movesBetween == 0, movesBetween)
        local searchMoves = s:countCmds(function(e) return e.name == "forward" and e.ok and e.t > t0 + 295 and e.t < t0 + 330 end)
        check("C30 all closed: an edge search after 300 s", searchMoves > 0, searchMoves)
        local fuelA, fuelB
        for _, e in ipairs(s.cmdLog) do
            if e.t > t0 + 40 and not fuelA then fuelA = e.fuel end
            if e.t < t0 + 290 then fuelB = e.fuel end
        end
        check("C30 all closed: no fuel used between searches", fuelA == fuelB, tostring(fuelA) .. " " .. tostring(fuelB))
        local u, v = s:turtleFarm()
        check("C30 all closed: waits on the start cell again (no creep)", u == -1 and v == 3, u .. "," .. v)
        local tries = s:countCmds(function(e) return e.name == "inspect" and e.u == -1 and e.v == 3 and e.hd == 1 and e.t > t0 + 100 and e.t < t0 + 200 end)
        check("C30 all closed: tries the inward step every 5 s", tries >= 18 and tries <= 22, tries)
        local off = false
        for _, p in ipairs(s.posLog) do if p[4] == "oneOut" and (p[1] ~= -1 or p[2] < 1 or p[2] > 6) then off = true end end
        check("C30 all closed: stays beside that edge", not off)
        clean(s, "C30 all closed")
    end
    do
        local tClear
        local s, r = closed({ hook = function(sim, e)
            if sim.out and not tClear and sim.time > sim.out + 400 then
                tClear = sim.time
                local ox, oy, oz = sim:toWorld(0, 3, 0)
                sim.obstacles[S.key(ox, oy, oz)] = nil
            end
        end })
        check("C30 start's inward cell cleared: in within 5 s", s.inAt and s.inAt[3] - tClear <= 5.5 and s.inAt[2] == 3,
            s.inAt and (s.inAt[3] - tClear))
        clean(s, "C30 cleared start")
    end
    do
        local tClear
        local s, r = closed({ hook = function(sim, e)
            if sim.out and not tClear and sim.time > sim.out + 400 then
                tClear = sim.time
                sim:setF(0, 5, 0, nil)
            end
        end })
        check("C30 another way cleared: in at the next edge search", s.inAt and s.inAt[2] == 5 and s.inAt[3] > s.out + 590
            and s.inAt[3] < s.out + 640, s.inAt and (s.inAt[2] .. " at " .. (s.inAt[3] - s.out)))
        clean(s, "C30 cleared other")
    end
    do
        local s, r = closed({ hook = function(sim, e, u, v)
            if not sim.blockedBack and e.name == "forward" and e.ok and u == -1 and v == 1 then
                sim.blockedBack = true
                local x, y, z = sim:toWorld(-1, 2, 0)
                sim.obstacles[S.key(x, y, z)] = true
            end
        end })
        local u, v = s:turtleFarm()
        check("C30 way back to the start blocked: that cell becomes the start", s.blockedBack and u == -1 and v == 1, u .. "," .. v)
        local tries = s:countCmds(function(e) return e.name == "inspect" and e.u == -1 and e.v == 1 and e.hd == 1 and e.t > s.out + 100 end)
        check("C30 way back to the start blocked: tries inward from there", tries > 10, tries)
        clean(s, "C30 new start")
    end
end

-- Floating trunks ---------------------------------------------------------------------
local function trunkProbe(o)
    o = o or {}
    local s = farm({ N = 2, L = 4, state = WAIT, keepCmdLog = o.log ~= false })
    s:placeTurtle(0, 2, 0, 0)
    s:setF(0, 1, 0, COBBLE); s:setF(0, 3, 0, COBBLE); s:setF(-1, 2, 0, COBBLE)
    s:tree(1, 2, 4, { leaves = false })
    if o.pending then
        for h = 1, 3 do s:setF(4, 2, h, LOG) end
        s:presetup({ phase = "wait_harvest", waitLeft = 1000, tree = { 4, 2 } })
    end
    s.onCommand = function(sim, e)
        if e.name == "dig" and e.u == 0 and e.v == 2 and not sim.opened then
            sim.opened = true
            sim:after(1, function(x) x:setF(0, 1, 0, nil); x:setF(0, 3, 0, nil) end)
        end
    end
    return s
end

if want("C31") then
    local base = trunkProbe()
    base:boot({ untilFn = untilWaiting })
    check("C31: probe digs a neighbouring trunk: recovers", untilWaiting(base) and base.opened, report(base))
    check("C31: no floating logs", treeLogsLeft(base) == 0, select(2, base:logsInTreeSquares()))
    local digN
    for _, e in ipairs(base.cmdLog) do if e.name == "dig" and e.u == 0 and e.v == 2 and not digN then digN = e.n end end
    local bad
    for _, w in ipairs({ "before", "after" }) do
        local s = trunkProbe()
        local r1 = s:boot({ untilFn = untilWaiting, crashAt = { n = digN, when = w } })
        s:boot({ untilFn = untilWaiting })
        if r1 ~= "crash" or not untilWaiting(s) or treeLogsLeft(s) > 0 or #s.violations > 0 then
            bad = bad or (w .. ": " .. report(s) .. " logs " .. treeLogsLeft(s))
        end
    end
    check("C31: reboot before and after that dig: trunk finished", bad == nil, bad)
    -- pending tree elsewhere (teleported), reboots during step 7
    local pb = trunkProbe({ pending = true })
    pb:boot({ untilFn = untilWaiting })
    check("C31 pending tree too: recovers, every trunk finished", untilWaiting(pb) and treeLogsLeft(pb) == 0, report(pb))
    local firstUp
    for _, e in ipairs(pb.cmdLog) do if e.name == "up" and not firstUp then firstUp = e end end
    check("C31 pending tree too: tree is handled first", firstUp and firstUp.u == 4 and firstUp.v == 2,
        firstUp and (firstUp.u .. "," .. firstUp.v))
    local startN
    for _, e in ipairs(pb.cmdLog) do if not startN and e.name == "back" and e.ok then startN = e.n end end
    local bad2, runs = nil, 0
    for n = startN, pb.cmds do
        for _, w in ipairs({ "before", "after" }) do
            local s = trunkProbe({ pending = true, log = false })
            local r1 = s:boot({ untilFn = untilWaiting, crashAt = { n = n, when = w } })
            if r1 == "crash" then s:boot({ untilFn = untilWaiting }) end
            runs = runs + 1
            if not untilWaiting(s) or treeLogsLeft(s) > 0 or #s.violations > 0 then
                bad2 = bad2 or (("%s %d: %s logs %d"):format(w, n, report(s), treeLogsLeft(s)))
            end
        end
    end
    check(("C31 pending tree: reboot at each command of steps 6-8 (%d runs): every trunk finished"):format(runs), bad2 == nil, bad2)
end

-- Status hub ----------------------------------------------------------------------
if want("C32") then
    do
        local s = farm({ N = 1, L = 4 })
        s:setF(0, 3, 0, COBBLE)
        s:at(60, function(x) x:setF(0, 3, 0, nil) end)
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_plant") and x.time > 120 end })
        local _, st = hubReplay(s)
        check("C32 blocked: raised on the hub", st.blocked and st.blocked.opened and st.blocked.title == "Turtle blocked")
        check("C32 blocked: cleared on the hub", st.blocked and st.blocked.cleared)
    end
    do
        local s = homeOnce({})
        s:give(5, LOG, 10)
        s:setF(0, -1, 0, nil)
        s:at(70, function(x) x:setF(0, -1, 0, "minecraft:chest") end)
        s:boot({ untilFn = function(x) return x.nextSeen and x.time > 120 end })
        local _, st = hubReplay(s)
        check("C32 chest: raised on the hub", st.chest and st.chest.opened and st.chest.title == "No log chest behind me")
        check("C32 chest: cleared on the hub", st.chest and st.chest.cleared)
    end
    do
        local s = farm({ N = 1, L = 4, basehub = '{ channel = 4210, key = "secret" }' })
        s:setF(0, 3, 0, COBBLE)
        s:at(60, function(x) x:setF(0, 3, 0, nil) end)
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_plant") and x.time > 120 end })
        local _, st = hubReplay(s, "secret")
        check("C32 basehub.cfg key used", st.blocked and st.blocked.opened)
        local _, st2 = hubReplay(s, "")
        check("C32 a hub with another key ignores it", st2.blocked == nil)
    end
    -- the farm never waits for the hub: same commands with and without notify
    local runsCmds = {}
    for _, v in ipairs({ { "notify", {} }, { "no notify.lua", { notify = false } }, { "no modem for alerts", {}, true },
        { "no basehub.cfg", {} } }) do
        local o = { trees = REBOOT_TREES }
        for k, x in pairs(v[2]) do o[k] = x end
        local s = farm(o)
        s.transmitFails = v[3]
        local r = s:boot({ untilFn = untilCycle })
        check("C32 full cycle with " .. v[1], r == "until", report(s))
        check("C32 " .. v[1] .. ": nothing broken", #s.violations == 0 and treeLogsLeft(s) == 0)
        runsCmds[#runsCmds + 1] = s.cmds
        if v[1] == "no notify.lua" then check("C32 no notify.lua: nothing sent", #s.sent == 0) end
    end
    check("C32 a hub that never answers changes nothing (same commands either way)",
        runsCmds[1] == runsCmds[2] and runsCmds[2] == runsCmds[3], table.concat(runsCmds, ","))
end

if want("C33") then
    do
        local s = farm({})
        s.gps.up = false
        s:at(80, function(x) x.gps.up = true end)
        s:boot({ untilFn = function(x) return x.nextSeen or (phaseSeen(x, "wait_plant") and x.time > 120) end })
        local _, st = hubReplay(s)
        check("C33 gps: raised", st.gps and st.gps.opened and st.gps.title == "No GPS fix")
        check("C33 gps: cleared", st.gps and st.gps.cleared)
    end
    do
        local s = farm({ fuel = 20, logs = 0 })
        s:at(60, function(x) x:give(1, LOG, 64) end)
        s:boot({ untilFn = function(x) return phaseSeen(x, "wait_plant") and x.time > 100 end })
        local _, st = hubReplay(s)
        check("C33 fuel: raised", st.fuel and st.fuel.opened, st.fuel and st.fuel.title)
        check("C33 fuel: cleared", st.fuel and st.fuel.cleared)
    end
    do
        local s = farm({ state = WAIT })
        s:placeTurtle(-1, 2, 0, 0)
        for _, c in ipairs({ { 0, 2 }, { -1, 1 }, { -1, 3 }, { -2, 2 } }) do s:setF(c[1], c[2], 0, COBBLE) end
        s:at(60, function(x) x:setF(0, 2, 0, nil) end)
        s:boot({ untilFn = function(x) return x.nextSeen and x.time > 90 end })
        local _, st = hubReplay(s)
        check("C33 outside: raised (crit)", st.outside and st.outside.opened)
        check("C33 outside: cleared", st.outside and st.outside.cleared)
        local crit = everRaised(s, "outside", "crit")
        check("C33 outside: severity crit", crit ~= nil)
    end
end

if want("C34") then
    for _, full in ipairs({ false, true }) do
        local name = "C34 sticks in slot 1" .. (full and ", slots 4-16 full" or "")
        local s = homeOnce({ logs = 0 })
        s:give(1, STICK, 10); s:give(5, LOG, 40); s:give(6, LOG, 30)
        if full then for i = 4, 16 do if i ~= 5 and i ~= 6 then s:give(i, DIRT, 1) end end end
        local r = s:boot({ untilFn = untilWaiting })
        local out1, fill1, firstLogDrop, stickDrop
        for _, e in ipairs(s.cmdLog) do
            if e.name == "transferTo" and e.sel == 1 and not out1 then out1 = e.n end
            if e.name == "drop" and e.item == STICK and not stickDrop then stickDrop = e.n end
            if e.name == "transferTo" and e.item == LOG and not fill1 then fill1 = e.n end
            if e.name == "drop" and e.item == LOG and not firstLogDrop then firstLogDrop = e.n end
        end
        local cleared = full and stickDrop or out1
        check(name .. ": home routine done", r == "until", report(s))
        check(name .. ": slot 1 cleared first", cleared and fill1 and cleared < fill1)
        check(name .. ": refilled before logs are dropped", fill1 and firstLogDrop and fill1 < firstLogDrop)
        check(name .. ": slot 1 holds 64 logs", s:slot(1) and s:slot(1).name == LOG and s:slot(1).count == 64)
        check(name .. ": sticks in the left chest", s:chestCount(s:chestF(-1, 0), STICK) == 10)
        clean(s, name)
    end
end

if want("C35") then
    do
        local s = farm({ patch = function(src)
            local new, n = src:gsub("function G.legal%(u, v, h%)\n", "function G.legal(u, v, h)\n    if u == 0 and v == 2 then return false end\n", 1)
            assert(n == 1, "test patch did not apply")
            return new
        end })
        local r = s:boot({ maxTime = 600 })
        local into = false
        for _, p in ipairs(s.posLog) do if p[1] == 0 and p[2] == 2 then into = true end end
        local crit
        for _, m in ipairs(s:hubMessages()) do
            for _, e in ipairs(m.msg.events or {}) do if e.sev == "crit" and e.title == "tree_farm program error" then crit = e end end
        end
        check("C35 illegal move target: normal return", r == "ok", report(s))
        check("C35 illegal move target: no move there", not into)
        check("C35 illegal move target: crit sent", crit ~= nil)
        check("C35 illegal move target: message with the position", s:output():find("illegal move target (0,2,0)", 1, true) ~= nil,
            s:output())
    end
    do
        local s = farm({ patch = function(src)
            local new, n = src:gsub("local function homeRoutine%(%)\n", "local function homeRoutine()\n    error(\"boom\")\n", 1)
            assert(n == 1, "test patch did not apply")
            return new
        end })
        local r, err = s:boot({ maxTime = 600 })
        local crit
        for _, m in ipairs(s:hubMessages()) do
            for _, e in ipairs(m.msg.events or {}) do if e.sev == "crit" and e.title == "tree_farm error" then crit = e end end
        end
        check("C35 unexpected error: rethrown", r == "error" and tostring(err):find("boom", 1, true) ~= nil, tostring(err))
        check("C35 unexpected error: crit sent first", crit ~= nil and crit.detail:find("boom", 1, true) ~= nil)
    end
end

-- Start-up one block outside ------------------------------------------------------------
if want("C37") then
    local N, L = 1, 3
    local W, D = 3 * N, L + 1
    local cells = {}
    for v = 0, D do cells[#cells + 1] = { -1, v }; cells[#cells + 1] = { W + 1, v } end
    for u = 0, W do cells[#cells + 1] = { u, -1 }; cells[#cells + 1] = { u, D + 1 } end
    local function inward(u, v)
        if u == -1 then return 0, v elseif u == W + 1 then return W, v elseif v == -1 then return u, 0 end
        return u, D
    end
    local function besideEnd(u, v)
        if u == -1 or u == W + 1 then return v == 0 or v == D end
        return u == 0 or u == W
    end
    local stats = { runs = 0 }
    local bad = {}
    for _, c in ipairs(cells) do
        if not ((c[1] == -1 and c[2] == 0) or (c[1] == 0 and c[2] == -1)) then
            for real = 0, 3 do
                for off = 0, 3 do
                    for _, blocked in ipairs({ false, true }) do
                        local s = farm({ N = N, L = L, state = WAIT, keepCmdLog = false })
                        s:placeTurtle(c[1], c[2], 0, real)
                        s:presetup({ phase = "wait_harvest", waitLeft = 1000, heading = headingName(s, real + off) })
                        local iu, iv = inward(c[1], c[2])
                        if blocked then
                            s:setF(iu, iv, 0, COBBLE)
                            s.onCommand = function(sim, e)
                                local u, v, h = sim:turtleFarm()
                                if sim:classify(u, v, h) == "legal" then sim:setF(iu, iv, 0, nil) end
                            end
                        end
                        local r = s:boot({ untilFn = untilWaiting, maxTime = 3000 })
                        stats.runs = stats.runs + 1
                        local key = (off == 0 and "correct") or ((off % 2 == 1 and not blocked and not besideEnd(c[1], c[2])) and "90 easy")
                            or "other"
                        local why
                        if r ~= "until" then why = "did not get in: " .. report(s)
                        elseif #s.violations > 0 then why = s.violations[1]
                        elseif key ~= "other" and s.exceptionMoves > 0 then why = "went two out or diagonal"
                        elseif s.exceptionMoves > 1 then why = "more than one exception move" end
                        stats[key] = (stats[key] or 0) + 1
                        stats.exc = (stats.exc or 0) + s.exceptionMoves
                        if why and not bad[key] then
                            bad[key] = ("at (%d,%d) facing %d, hint off %d, inward %s: %s"):format(c[1], c[2], real, off * 90,
                                blocked and "blocked" or "open", why)
                        end
                    end
                end
            end
        end
    end
    check(("C37 correct heading, every outside cell and facing (%d): never past a corner or two out, gets in"):format(stats.correct),
        bad.correct == nil, bad.correct)
    check(("C37 90 degrees off, not beside an edge end, first direction open (%d): never two out"):format(stats["90 easy"]),
        bad["90 easy"] == nil, bad["90 easy"])
    check(("C37 90 off beside an end or blocked, and 180 off (%d): at most one exception move, reversed at once, gets in (%d exception moves in all)")
        :format(stats.other, stats.exc), bad.other == nil, bad.other)
    -- something placed in the vacated cell
    do
        local s = farm({ N = N, L = L, state = WAIT })
        s:placeTurtle(-1, 2, 0, 0)
        s:presetup({ phase = "wait_harvest", waitLeft = 1000, heading = headingName(s, 2) })
        local vx, vy, vz = s:toWorld(-1, 2, 0)
        s.onCommand = function(sim, e)
            if e.name == "forward" and e.ok and not sim.vac then
                local u, v, h = sim:turtleFarm()
                if sim:classify(u, v, h) == "other" then
                    sim.vac = sim.time
                    sim.obstacles[S.key(vx, vy, vz)] = true
                    sim:after(12, function(x) x.obstacles[S.key(vx, vy, vz)] = nil; x.freed = x.time end)
                end
            end
        end
        local r = s:boot({ untilFn = untilWaiting, maxTime = 600 })
        local raisedAt
        for _, m in ipairs(s.sent) do
            if not raisedAt and m.ch == 4210 and m.msg.conds and m.msg.conds.outside then raisedAt = m.t end
        end
        check("C37 vacated cell blocked: went two out (180 off)", s.vac ~= nil)
        check("C37 vacated cell blocked: outside raised at the first failed back()", raisedAt and s.vac and raisedAt - s.vac < 1.5,
            raisedAt and s.vac and (raisedAt - s.vac))
        check("C37 vacated cell blocked: continues once clear", r == "until", report(s))
        clean(s, "C37 vacated")
    end
    -- nothing enterable
    do
        local s = farm({ N = N, L = L, state = WAIT })
        s:placeTurtle(-1, 2, 0, 0)
        for _, c in ipairs({ { 0, 2 }, { -1, 1 }, { -1, 3 }, { -2, 2 } }) do s:setF(c[1], c[2], 0, COBBLE) end
        local fuel0 = s.turtle.fuel
        local r = s:boot({ maxTime = 100 })
        check("C37 nothing enterable: no move", movesTurns(s, 0, 1e9) - s:countCmds(function(e) return e.name:find("turn") ~= nil end) == 0)
        check("C37 nothing enterable: no fuel used", s.turtle.fuel == fuel0)
        check("C37 nothing enterable: outside raised", everRaised(s, "outside", "crit") ~= nil)
        local fw = s:countCmds(function(e) return e.name == "inspect" and e.hd == 1 and e.t > 20 and e.t < 70 end)
        check("C37 nothing enterable: retries every 5 s (plus turning)", fw >= 7 and fw <= 10, fw)
        s:setF(0, 2, 0, nil)
        local r2 = s:boot({ untilFn = untilWaiting })
        check("C37 nothing enterable: gets in once opened", r2 == "until", report(s))
    end
    -- inconsistent readings after the move
    do
        local s = farm({ N = N, L = L, state = WAIT })
        s:placeTurtle(-1, 2, 0, 0)
        local once = false
        s.gps.hook = function(sim, x, y, z)
            local u, v = sim:turtleFarm()
            if u == 0 and v == 2 and not once then once = true; return x + 3, y, z end
            return x, y, z
        end
        local r = s:boot({ untilFn = untilWaiting, maxTime = 600 })
        local backs = s:countCmds(function(e) return e.name == "back" and e.ok end)
        check("C37 inconsistent readings: message", s:saw("GPS readings inconsistent") ~= nil)
        local g = everRaised(s, "gps", "warn")
        check("C37 inconsistent readings: alert title fits the goggles ('GPS inconsistent')", g and g.title == "GPS inconsistent",
            g and g.title)
        check("C37 inconsistent readings: reversed", backs >= 1, backs)
        check("C37 inconsistent readings: recovery restarts and gets in", r == "until", report(s))
        clean(s, "C37 inconsistent")
    end
end

-- Playtest fixes (docs/playtests/tree-farm-oak.md) -------------------------------

if want("P2") then
    -- Major 2: solved problems leave the screen
    do
        local s = farm({ N = 1, L = 4, cfg = "return { plantDelay = 600, harvestDelay = 600 }" })
        local x, y, z = s:toWorld(0, 3, 0)
        s.obstacles[S.key(x, y, z)] = true
        s:at(30, function(sim) sim.obstacles[S.key(x, y, z)] = nil end)
        local r = s:boot({ untilFn = function(sim) return phaseSeen(sim, "wait_plant") and sim.time > 90 end })
        check("P2 blocked: run finished, waiting", r == "until", report(s))
        check("P2 blocked: message gone once the step succeeded", not flat(s):find("Blocked", 1, true), flat(s))
    end
    do
        local s = farm({ trees = { { 1, 1, 4 } }, cfg = "return { plantDelay = 600, harvestDelay = 600 }" })
        local c = s:chestF(0, -1)
        local tFix
        s.onCommand = function(sim, e)
            if not sim.full and e.name == "dig" then
                sim.full = true
                for i = 1, 27 do sim:chestPut(c, i, COBBLE, 64) end
            end
            if sim.full and not tFix and sim:saw("Log chest full") then
                tFix = sim.time + 20
                sim:at(tFix, function(x) x:chestPut(c, 4, nil) end)
            end
        end
        local r = s:boot({ untilFn = function(sim) return tFix and sim.time > tFix + 60 end })
        check("P2 chest: emptied, logs delivered", r == "until" and s:chestCount(c, LOG) == 4 and phaseSeen(s, "wait_plant"),
            report(s))
        check("P2 chest: message gone once the drop succeeded", not flat(s):find("chest full", 1, true), flat(s))
    end
    do
        local s = farm({ trees = { { 1, 1, 3 } } })
        local t0
        s.onCommand = function(sim, e)
            if not t0 and e.name == "forward" and e.ok and phaseSeen(sim, "harvest") and sim.trips[1] then
                local u, v = sim:turtleFarm()
                if u == 3 and v == 4 then
                    sim.gps.up = false; t0 = sim.time
                    sim:after(70, function(x) x.gps.up = true end)
                end
            end
        end
        local r = s:boot({ untilFn = function(sim) return t0 and sim.time > t0 + 85 end })
        check("P2 gps: lost and restored", r == "until" and s:saw("No GPS fix") ~= nil, report(s))
        check("P2 gps: message gone once a fix came", not flat(s):find("No GPS fix", 1, true), flat(s))
    end
end

if want("P3") then
    -- Minor 1: turtle broken 2+ blocks up in a tree, replaced at home
    for _, hb in ipairs({ 2, 4 }) do
        local name = "P3 broken at h=" .. hb
        local s = farm({ state = { phase = "wait_harvest", waitLeft = 1000, tree = { 1, 2 } } })
        s:tree(1, 2, 7, { leaves = false })
        for h = 0, hb do s:setF(1, 2, h, nil) end
        local r = s:boot({ untilFn = untilWaiting })
        check(name .. ": recovers", r == "until", report(s))
        check(name .. ": the floating trunk is finished", treeLogsLeft(s) == 0, select(2, s:logsInTreeSquares()))
        check(name .. ": saved tree cleared", s:state().tree == nil)
        clean(s, name)
    end
    -- a saved tree square that is empty: climbs to the ceiling at most, comes back
    local s = farm({ state = { phase = "wait_harvest", waitLeft = 1000, tree = { 1, 2 } } })
    local r = s:boot({ untilFn = untilWaiting })
    local maxH = 0
    for _, p in ipairs(s.posLog) do if p[3] > maxH then maxH = p[3] end end
    check("P3 empty saved tree square: stops under the ceiling", r == "until" and maxH == 9, maxH)
    clean(s, "P3 empty")
end

if want("P4") then
    -- Minor 2: setup on the wrong block / facing
    local s = setupFarm({ inputs = { "", "", "" } })
    s:placeTurtle(0, 0, 0, 2)
    s:boot({ untilFn = function(x) return x.waitingForInput and #x.inputs == 0 end, maxTime = 600 })
    check("P4 setup facing the wrong way: says to check home block and facing",
        s:output():find("home block, facing into the farm", 1, true) ~= nil, s:output():sub(-300))
    -- Ctrl+T during setup is a clean stop
    local s2 = setupFarm({ inputs = { "", "", "" } })
    s2.beforeCommand = function(sim, e) if e.name == "turnRight" and not sim.t then sim.t = true; sim:push(0.01, { "terminate", n = 1 }) end end
    local r = s2:boot({ maxTime = 600 })
    check("P4 Ctrl+T during setup: stops normally, nothing saved", r == "ok" and s2.disk:get("tree_farm_setup") == nil, report(s2))
end

if want("P5") then
    -- Minor 3: a bad square is counted once per run, even across a restart
    local s = farm({ trees = { { 4, 2, 3 }, { 5, 3, 2 } } })
    s:setF(1, 1, 0, DIRT)
    s.onCommand = function(sim, e)
        if e.name == "dig" and not sim.filled then
            sim.filled = true
            for i = 5, 15 do sim:give(i, COBBLE, 1) end
        end
    end
    local refill
    local r = s:boot({ untilFn = untilPhase("wait_plant") })
    for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refill = true end end
    check("P5 skipped once across a restock restart", r == "until" and refill and s:state().skipped == 1,
        tostring(refill) .. " " .. tostring(s:state().skipped))
    -- and across a reboot
    local s2 = farm({})
    s2:setF(1, 1, 0, DIRT)
    s2.onCommand = function(sim, e)
        if e.name == "inspect" and e.u == 0 and e.v == 2 and not sim.cut and (sim:state() or {}).skipped == 1 then
            sim.cut = true
            sim:crash()
        end
    end
    s2:boot({ untilFn = untilPhase("wait_plant") })
    s2.onCommand = nil
    local r2 = s2:boot({ untilFn = untilPhase("wait_plant") })
    check("P5 skipped once across a reboot", s2.cut and r2 == "until" and s2:state().skipped == 1, tostring(s2:state().skipped))
end

if want("P6") then
    -- Minor 4: no saplings: say why and what to do
    local s = farm({ state = { phase = "plant" }, saplings = 0, cfg = "return { plantDelay = 600, harvestDelay = 600 }" })
    local left = s:chestF(-1, 0)
    s:chestPut(left, 1, STICK, 3); s:chestPut(left, 2, SAP, 64)
    local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 30 end })
    local txt = flat(s)
    check("P6 no saplings: skipped", r == "until" and (s.counts.place or 0) == 0)
    check("P6 no saplings: names the cause", txt:find("No saplings", 1, true) and txt:find("stick", 1, true), txt)
    check("P6 no saplings: says what to do", txt:find("remove", 1, true) ~= nil, txt)
    local s2 = farm({ state = { phase = "plant" }, saplings = 0, cfg = "return { plantDelay = 600, harvestDelay = 600 }" })
    s2:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 30 end })
    local t2 = flat(s2)
    check("P6 empty chest: says to put saplings in the left chest", t2:find("No saplings", 1, true)
        and t2:find("left chest", 1, true), t2)
end

if want("P7") then
    -- Minor 5: messages that point at the cause
    do
        local s = farm({})
        s.gps.hook = function(sim, x, y, z) return x + 40, y, z end
        s:boot({ maxTime = 60 })
        check("P7 wrong GPS positions at home: mentions the GPS hosts and setup", s:saw("GPS host") ~= nil or
            flat(s):find("GPS host", 1, true) ~= nil, flat(s))
    end
    do
        local s = farm({})
        s.turtle.modem = false
        s:boot({ maxTime = 60 })
        check("P7 no modem: says so", flat(s):find("modem", 1, true) ~= nil, flat(s))
    end
    do
        local s = setupFarm({ inputs = { "", "", "" } })
        s.gps.up = false
        s:boot({ maxTime = 25 })
        check("P7 setup with GPS down: counts down", flat(s):find("Retrying in 1%ds") ~= nil or flat(s):find("Retrying in %ds") ~= nil,
            flat(s))
    end
    do
        local s = farm({})
        s.gps.up = false
        s:boot({ maxTime = 20 })
        check("P7 before the first fix: position shown as unknown", flat(s):find("Pos unknown", 1, true) ~= nil, flat(s))
    end
end

if want("P8") then
    -- Minor 6: at most one restock return per plant phase
    local s = farm({ state = { phase = "plant" }, saplings = 0 })
    s:give(2, SAP, 3)
    s.onCommand = function(sim, e)
        if e.name == "place" and not sim.more then
            sim.more = true
            sim:chestPut(sim:chestF(-1, 0), 1, SAP, 3)
        end
    end
    local r = s:boot({ untilFn = untilPhase("wait_harvest") })
    local refills = 0
    for _, e in ipairs(s.stateLog) do if e.returning == "refill" then refills = refills + 1 end end
    local planted = 0
    for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 0) == SAP then planted = planted + 1 end end
    check("P8 short twice: phase ends", r == "until", report(s))
    check("P8 short twice: one restock return", refills == 1, refills)
    check("P8 short twice: 6 planted, the rest left for next cycle", planted == 6, planted)
    check("P8 short twice: says so", flat(s):find("next cycle", 1, true) ~= nil, flat(s))
    clean(s, "P8")
end

if want("P9") then
    -- Oak leaves grown into the gap below the rest of a trunk: recovery climbs dig
    -- through them (felling does not).
    local WAITST = { phase = "wait_harvest", waitLeft = 1000 }
    local function noLogs(s, name)
        check(name .. ": no log left in the trunk", treeLogsLeft(s) == 0, select(2, s:logsInTreeSquares()))
    end
    -- saved tree, turtle broken at h=2 and replaced at home, leaves at h=1 and h=2
    local function brokenHigh(o)
        o = o or {}
        local st = { phase = "wait_harvest", waitLeft = 1000, tree = { 1, 2 } }
        local s = farm({ state = st, keepCmdLog = o.log ~= false })
        s:tree(1, 2, 7, { leaves = false })
        for h = 0, 2 do s:setF(1, 2, h, nil) end
        s:setF(1, 2, 1, LEAVES); s:setF(1, 2, 2, LEAVES)
        return s
    end
    do
        local s = brokenHigh()
        local r = s:boot({ untilFn = untilWaiting })
        check("P9 saved tree, leaves in the gap: recovers", r == "until", report(s))
        noLogs(s, "P9 saved tree, leaves in the gap")
        check("P9 saved tree: saved tree cleared after", s:state().tree == nil)
        clean(s, "P9 saved tree")
    end
    -- reboot at every command of that recovery: the logs above are never lost
    do
        local base = brokenHigh()
        base:boot({ untilFn = untilWaiting })
        local bad, runs = nil, 0
        for n = 1, base.cmds do
            for _, w in ipairs({ "before", "after" }) do
                local s = brokenHigh({ log = false })
                local r1 = s:boot({ untilFn = untilWaiting, crashAt = { n = n, when = w } })
                if r1 == "crash" then s:boot({ untilFn = untilWaiting }) end
                runs = runs + 1
                if not untilWaiting(s) or treeLogsLeft(s) > 0 or #s.violations > 0 then
                    bad = bad or (("%s %d: %s logs %d"):format(w, n, report(s), treeLogsLeft(s)))
                end
            end
        end
        check(("P9 saved tree: reboot at each of %d recovery commands (%d runs): logs above never lost"):format(base.cmds, runs),
            bad == nil, bad)
    end
    -- "once": an ordinary reboot with the turtle in the trunk, a leaf in the one-block gap above it
    do
        local s = farm({ state = WAITST })
        s:tree(2, 2, 6, { leaves = false })
        s:setF(2, 2, 0, nil); s:setF(2, 2, 1, LEAVES)
        s:placeTurtle(2, 2, 0, 0)
        local r = s:boot({ untilFn = untilWaiting })
        check("P9 turtle in the trunk, leaf in the gap above: recovers", r == "until", report(s))
        noLogs(s, "P9 turtle in the trunk")
        clean(s, "P9 once")
    end
    -- checkTree from probeLogs: probe dug the base, a leaf sits in the gap above it
    do
        local s = farm({ N = 2, L = 4, state = WAITST })
        s:placeTurtle(0, 2, 0, 0)
        s:setF(0, 1, 0, COBBLE); s:setF(0, 3, 0, COBBLE); s:setF(-1, 2, 0, COBBLE)
        s:tree(1, 2, 5, { leaves = false })
        s:setF(1, 2, 1, LEAVES)
        s.onCommand = function(sim, e)
            if e.name == "dig" and e.u == 0 and e.v == 2 and not sim.opened then
                sim.opened = true
                sim:after(1, function(x) x:setF(0, 1, 0, nil); x:setF(0, 3, 0, nil) end)
            end
        end
        local r = s:boot({ untilFn = untilWaiting })
        check("P9 probe neighbour, leaf in the gap: recovers", r == "until" and s.opened, report(s))
        noLogs(s, "P9 probe neighbour")
        check("P9 probe neighbour: probeLogs cleared", s:state().probeLogs == nil)
        clean(s, "P9 probeLogs")
    end
    -- still stops at cobblestone and anything else, and normal felling does not dig leaves upward
    do
        local s = brokenHigh()
        s:setF(1, 2, 1, COBBLE)
        local r = s:boot({ untilFn = untilWaiting })
        check("P9 cobblestone in the gap: not dug, climb stops", r == "until" and s:getF(1, 2, 1) == COBBLE)
        clean(s, "P9 cobble")
        local f = farm({ ceiling = 14 })
        f:tree(1, 1, 3, { leaves = false })
        f:setF(1, 1, 3, LEAVES); f:setF(1, 1, 4, LOG)
        local r2 = f:boot({ untilFn = untilPhase("wait_plant") })
        check("P9 normal felling: stops at leaves above the trunk", r2 == "until" and f:getF(1, 1, 3) == LEAVES
            and f:getF(1, 1, 4) == LOG)
    end
end

-- "Out of saplings" (merged-hud-alerts.md 3.4): raised when planting is skipped
-- or runs short; harvested saplings alone never clear it; a top-up from the
-- left chest (16+ in slots 2 and 3) or a full planting route does.
if want("C38") then
    local function phaseAfter(s, ph, from) return phaseSeen(s, ph, from) end
    do
        local s = farm({ state = { phase = "plant" }, saplings = 0 })
        local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 20 end })
        local c = everRaised(s, "saplings", "warn")
        check("C38 no saplings: 'Out of saplings' warn", r == "until" and c and c.title == "Out of saplings"
            and c.detail == "Put oak saplings in the left chest.", c and c.detail)
        local _, st = hubReplay(s)
        check("C38 no saplings: open on the hub", st.saplings and st.saplings.opened and not st.saplings.cleared)
    end
    do -- run short after the one restock (X.SHORT)
        local s = farm({ state = { phase = "plant" }, saplings = 3 })
        s.onCommand = function(sim, e)
            if e.name == "place" and not sim.restocked then
                sim.restocked = true
                sim:chestPut(sim:chestF(-1, 0), 5, SAP, 1) -- the restock brings too few
            end
        end
        local r = s:boot({ untilFn = function(x) return phaseSeen(x, "wait_harvest") and x.time > 20 end })
        check("C38 ran short: raised", r == "until" and everRaised(s, "saplings", "warn") ~= nil, report(s))
    end
    do -- only harvested saplings: stays raised
        local s = farm({ state = { phase = "plant" }, saplings = 0, trees = REBOOT_TREES })
        s.onCommand = function(sim)
            if phaseSeen(sim, "harvest") and not sim.given then
                sim.given = true
                sim:give(6, SAP, 40) -- as if dropped by leaves during the harvest
            end
        end
        local r = s:boot({ untilFn = function(x)
            local h = phaseSeen(x, "harvest")
            local w = h and phaseAfter(x, "wait_plant", h)
            if w and not x.seenWait then x.seenWait = x.time end
            return x.seenWait and x.time > x.seenWait + 15
        end })
        local held = s:countT(SAP, 2, 3)
        check("C38 harvested saplings only: still raised at the next countdown", r == "until" and held >= 16
            and lastCond(s, "saplings") ~= nil, "held=" .. tostring(held) .. " " .. report(s))
    end
    do -- a top-up from the left chest clears it at the next home visit
        local s = farm({ state = { phase = "plant" }, saplings = 0, trees = REBOOT_TREES })
        s.onCommand = function(sim)
            if phaseSeen(sim, "wait_harvest") and not sim.stocked then
                sim.stocked = true
                sim:chestPut(sim:chestF(-1, 0), 1, SAP, 64)
            end
        end
        local r = s:boot({ untilFn = function(x)
            local h = phaseSeen(x, "harvest")
            if h and not x.tHarvest then x.tHarvest = x.time end
            return x.tHarvest and x.time > x.tHarvest + 20
        end })
        local _, st = hubReplay(s)
        local planted = phaseSeen(s, "plant", (phaseSeen(s, "harvest") or 0) + 1)
        check("C38 restocked: cleared by the top-up, before any planting", r == "until" and st.saplings
            and st.saplings.opened and st.saplings.cleared and not planted, report(s))
    end
    do -- a full planting route clears it
        local s = farm({ state = { phase = "plant" }, saplings = 0 })
        s.onCommand = function(sim, e)
            -- 64 saplings arrive only in slot 4 as if harvested: put them there, not in the chest
            if phaseSeen(sim, "wait_harvest") and not sim.given then
                sim.given = true
                sim:give(4, SAP, 64)
            end
        end
        local r = s:boot({ untilFn = function(x)
            local p = phaseSeen(x, "plant", (phaseSeen(x, "harvest") or math.huge) + 1)
            local w = p and phaseSeen(x, "wait_harvest", p + 1)
            if w and not x.tDone then x.tDone = x.time end
            return x.tDone and x.time > x.tDone + 20
        end })
        local _, st = hubReplay(s)
        local planted = 0
        for _, c in ipairs(treeSquares(s)) do if s:getF(c[1], c[2], 0) == SAP then planted = planted + 1 end end
        check("C38 full planting: every square planted, then cleared", r == "until" and planted == #treeSquares(s)
            and st.saplings and st.saplings.opened and st.saplings.cleared, report(s) .. " planted=" .. planted)
    end
end

print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
