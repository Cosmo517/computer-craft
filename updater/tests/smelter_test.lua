-- smelter_test.lua: super_smelter.lua's base alerts (merged-hud-alerts.md 3.1)
-- and the distributeFuel reset, on a simulated computer with stub chests and
-- furnaces (furnaces never smelt: items stay in them). notify is a recording
-- stub, so the conditions are checked as the program sets them (the real
-- notify adds its own 10 s hold on clears). Run with updater/tests/run.py.
local ROOT = assert(ROOT, "run through updater/tests/run.py")
local Sim = dofile(ROOT .. "/updater/tests/sim/ccsim.lua")

local pass, fail = 0, 0
local function check(name, cond, detail)
    if cond then pass = pass + 1; print("PASS " .. name)
    else fail = fail + 1; print("FAIL " .. name .. (detail ~= nil and ("  (" .. tostring(detail) .. ")") or "")) end
end
local function readRepo(path)
    local f = assert(io.open(ROOT .. "/" .. path, "rb"), path)
    local s = f:read("*a"); f:close()
    return s
end
local PROG = readRepo("super_smelter/super_smelter.lua")

local CFG = [[return {
    itemInput = "in", fuelInput = "fuel", output = "out",
    sleepInterval = 1, waitAlertSec = 10, stuckTimeoutSec = 600, outputWarnSlots = 6,
    fuelValues = { ["minecraft:coal"] = 8 },
    ores = { "ore" }, food = {}, notSmeltable = {}, emptyContainers = { "bucket" },
}]]

------------------------------------------------------------------
-- stub world
------------------------------------------------------------------
local function inventory(size, slots)
    local inv = { size = size, slots = slots or {} }
    return inv
end
local function stack(name, count) return { name = name, count = count } end
local function fill(n, name) local t = {} for i = 1, n do t[i] = stack(name or "minecraft:stone", 64) end return t end

-- opts: cfg, state (smelter_state text), world = { [name] = { type, inv } },
-- script = { { t, fn(w) } }, ctrlT (seconds), noFurnaces
local function run(opts)
    local c = Sim.new()
    c:put("smelter.cfg", opts.cfg or CFG)
    if opts.state then c:put("smelter_state", opts.state) end
    local env = c:makeEnv()
    local w = { c = c, dev = opts.world, events = {}, conds = {}, raised = {}, cleared = {}, log = {} }
    -- recording notify
    local n = {}
    function n.setup(name) w.source = name end
    function n.raise(key, sev, title, detail)
        local old = w.conds[key]
        if not old or old.sev ~= sev or old.title ~= title then
            w.log[#w.log + 1] = { t = c.time, op = "raise", key = key, sev = sev, title = title, detail = detail }
            w.raised[key] = w.raised[key] or {}
            table.insert(w.raised[key], { t = c.time, sev = sev, title = title, detail = detail })
        end
        w.conds[key] = { sev = sev, title = title, detail = detail }
    end
    function n.clear(key)
        if w.conds[key] then
            w.log[#w.log + 1] = { t = c.time, op = "clear", key = key }
            w.cleared[key] = w.cleared[key] or {}
            table.insert(w.cleared[key], c.time)
        end
        w.conds[key] = nil
    end
    for _, sev in ipairs({ "info", "warn", "crit" }) do
        n[sev] = function(title, detail) w.events[#w.events + 1] = { t = c.time, sev = sev, title = title, detail = detail } end
    end
    n.tick = function() end
    n.loop = function() error("notify.loop must not run in this test") end
    rawset(env, "require", function(name)
        if name == "notify" then return n end
        error("module '" .. tostring(name) .. "' not found")
    end)
    if opts.noNotify then rawset(env, "require", function(name) error("module '" .. tostring(name) .. "' not found") end) end
    -- scripted world changes run before any peripheral call
    local script = {}
    for _, s in ipairs(opts.script or {}) do script[#script + 1] = s end
    table.sort(script, function(a, b) return a[1] < b[1] end)
    local function due()
        while script[1] and script[1][1] <= c.time do table.remove(script, 1)[2](w) end
    end
    w.due = due
    local function present(name) local d = w.dev[name]; return d and not d.gone end
    local wrapped = {}
    local function wrapDev(name)
        if wrapped[name] then return wrapped[name] end
        local d = w.dev[name]
        local function live() due(); if not present(name) then error("peripheral " .. name .. " is not attached", 2) end return d.inv end
        local p = {}
        function p.list()
            local inv = live()
            if d.listError then error("list failed") end
            local r = {}
            for i = 1, inv.size do if inv.slots[i] then r[i] = stack(inv.slots[i].name, inv.slots[i].count) end end
            return r
        end
        function p.size() return live().size end
        function p.getItemDetail(slot) local s = live().slots[slot]; return s and stack(s.name, s.count) end
        function p.pushItems(to, fromSlot, count, toSlot)
            local inv = live()
            if d.pushFails then return 0 end
            local s = inv.slots[fromSlot]
            if not s or not present(to) then return 0 end
            local target = w.dev[to].inv
            count = math.min(count or s.count, s.count)
            local slot = toSlot
            if not slot then
                for i = 1, target.size do
                    local t = target.slots[i]
                    if not t or (t.name == s.name and t.count < 64) then slot = i break end
                end
                if not slot then return 0 end
            end
            local t = target.slots[slot]
            if t and t.name ~= s.name then return 0 end
            local room = 64 - (t and t.count or 0)
            count = math.min(count, room)
            if count <= 0 then return 0 end
            target.slots[slot] = stack(s.name, (t and t.count or 0) + count)
            s.count = s.count - count
            if s.count == 0 then inv.slots[fromSlot] = nil end
            return count
        end
        wrapped[name] = p
        return p
    end
    rawset(env, "peripheral", {
        getNames = function()
            due()
            if w.getNamesError then w.getNamesError = false; error("simulated getNames failure") end
            local r = {}
            for name in pairs(w.dev) do if present(name) then r[#r + 1] = name end end
            table.sort(r)
            return r
        end,
        getType = function(name) due(); return present(name) and w.dev[name].type or nil end,
        isPresent = function(name) due(); return present(name) and true or false end,
        wrap = function(name) due(); return present(name) and wrapDev(name) or nil end,
        find = function() return nil end, -- no monitor
        getMethods = function() return {} end,
        call = function(name, m, ...) return wrapDev(name)[m](...) end,
    })
    rawset(env, "term", setmetatable({ getSize = function() return 51, 19 end }, { __index = function() return function() end end }))
    rawset(env, "printError", function(...) env.print(...) end)
    rawset(env, "loadfile", function(p)
        local s = c:get(p)
        if not s then return nil, "no file" end
        local f, e = loadstring(s, "@" .. p)
        if f then setfenv(f, env) end
        return f, e
    end)
    env.os.date = function() return "2026-11-28 12:00:00" end
    env.os.sleep = env.sleep
    -- parallel: run only mainLoop (uiLoop just waits for a key; notify is the stub)
    rawset(env, "parallel", { waitForAny = function(main)
        w.mainLoop = main
        for level = 2, 6 do
            local i = 1
            while true do
                local name, v = debug.getlocal(level, i)
                if not name then break end
                if name == "fuelCommitted" then w.fuelCommitted = v end
                i = i + 1
            end
        end
        w.runs = (w.runs or 0) + 1
        main()
    end })
    -- pausing = the PAUSE button: set the upvalue mainLoop shares with the rest
    function w.setPaused(v)
        local i = 1
        while true do
            local name = debug.getupvalue(w.mainLoop, i)
            if not name then error("mainLoop has no upvalue 'paused'") end
            if name == "paused" then debug.setupvalue(w.mainLoop, i, v) return end
            i = i + 1
        end
    end
    c:push(opts.ctrlT or 120, { "terminate" })
    local f = assert(loadstring(PROG, "@super_smelter.lua"))
    setfenv(f, env)
    c.dead = false
    local ok, err = pcall(f)
    w.ok, w.err, w.text, w.time = ok, err, table.concat(c.out, "\n"), c.time
    return w
end

local function firstRaise(w, key) return w.raised[key] and w.raised[key][1] end
local function eventsTitled(w, title)
    local r = {}
    for _, e in ipairs(w.events) do if e.title == title then r[#r + 1] = e end end
    return r
end
local function world(extra)
    local d = {
        ["in"] = { type = "minecraft:chest", inv = inventory(27) },
        fuel = { type = "minecraft:chest", inv = inventory(27) },
        out = { type = "minecraft:chest", inv = inventory(27) },
        furnace_0 = { type = "minecraft:furnace", inv = inventory(3) },
        furnace_1 = { type = "minecraft:furnace", inv = inventory(3) },
    }
    for k, v in pairs(extra or {}) do d[k] = v end
    return d
end

------------------------------------------------------------------
-- 1. no fuel with items queued: crit in 10-20 s; refuel clears
------------------------------------------------------------------
do
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 20)
    local w = run({ world = d, ctrlT = 80, script = {
        { 40, function(x) x.dev.fuel.inv.slots[1] = stack("minecraft:coal", 64) end },
    } })
    check("smelter: runs and stops on Ctrl+T without an alert", w.ok and w.text:find("Super Smelter", 1, true)
        and #eventsTitled(w, "Smelter error, restarting") == 0 and #eventsTitled(w, "Smelter failed to start") == 0, w.err)
    check("smelter: notify.setup(\"smelter\")", w.source == "smelter")
    local r = firstRaise(w, "fuel")
    check("no fuel, items queued: 'Out of fuel' crit after 10-20 s", r and r.sev == "crit" and r.title == "Out of fuel"
        and r.t >= 10 and r.t <= 20, r and r.t)
    check("no fuel: detail names the queue", r and r.detail:find("20 items queued", 1, true), r and r.detail)
    local cl = w.cleared.fuel and w.cleared.fuel[1]
    check("refuel clears it within one check", cl and cl >= 40 and cl <= 46, cl)
    check("no fuel: no chest, output or waiting alert", not w.raised.chest and not w.raised.output and not w.raised.waiting)
    check("refuel: items and fuel then move into the furnaces", d.furnace_0.inv.slots[1] and d.furnace_0.inv.slots[2])
end

------------------------------------------------------------------
-- 2. a disconnected fuel chest: 'Chest missing', never 'Out of fuel'
------------------------------------------------------------------
do
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 20)
    local w = run({ world = d, ctrlT = 60, script = {
        { 2, function(x) x.dev.fuel.gone = true; x.c:push(0, { "peripheral_detach", "fuel" }) end },
    } })
    local r = firstRaise(w, "chest")
    check("fuel chest detached: 'Chest missing' crit after the hold", r and r.sev == "crit" and r.t >= 10 and r.t <= 22
        and r.detail:find("fuel fuel", 1, true), r and (r.t .. " " .. r.detail))
    check("fuel chest detached: no 'Out of fuel'", not w.raised.fuel)
    -- a chest that is there but does not answer
    d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 20)
    d.out.listError = true
    w = run({ world = d, ctrlT = 40 })
    r = firstRaise(w, "chest")
    check("output chest list() fails: 'Chest missing'", r and r.detail:find("output out", 1, true), r and r.detail)
    check("output chest list() fails: no fuel/output alert", not w.raised.fuel and not w.raised.output)
    -- comes back: cleared
    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    w = run({ world = d, ctrlT = 70, script = {
        { 2, function(x) x.dev.out.gone = true; x.c:push(0, { "peripheral_detach", "out" }) end },
        { 40, function(x) x.dev.out.gone = false; x.c:push(0, { "peripheral", "out" }) end },
    } })
    check("chest back: 'Chest missing' raised, then cleared", firstRaise(w, "chest") and w.cleared.chest
        and w.cleared.chest[1] >= 40 and w.cleared.chest[1] <= 46, w.cleared.chest and w.cleared.chest[1])
end

------------------------------------------------------------------
-- 3. furnaces fuelless while the fuel chest has fuel: 'waiting'
------------------------------------------------------------------
do
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 16)
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.fuel.pushFails = true -- fuel never reaches the furnaces
    local w = run({ world = d, ctrlT = 60 })
    local r = firstRaise(w, "waiting")
    check("fuel not reaching furnaces: 'waiting' warn within waitAlertSec + 10 s", r and r.sev == "warn"
        and r.title == "Furnaces waiting for fuel" and r.t >= 10 and r.t <= 20, r and r.t)
    check("waiting: detail is the count", r and r.detail:find("^2 furnaces"), r and r.detail)
    check("waiting: no 'Out of fuel' (the chest has fuel)", not w.raised.fuel)
end

------------------------------------------------------------------
-- 4. paused: no fuel or output crit, no waiting; full output is a warn
------------------------------------------------------------------
do
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 20)
    d.out.inv.slots = fill(27)
    local w = run({ world = d, ctrlT = 70, script = { { 0.5, function(x) x.setPaused(true) end } } })
    check("paused with items queued and no fuel: no 'Out of fuel'", w.runs == 1 and not w.raised.fuel,
        w.raised.fuel and w.raised.fuel[1].t)
    local r = firstRaise(w, "output")
    check("paused, output full: a warn, never a crit", r and r.sev == "warn" and r.title == "Output chest full"
        and #w.raised.output == 1, r and r.sev)
    check("paused: no waiting", not w.raised.waiting)
    -- pausing clears a raised 'Out of fuel'
    d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 20)
    w = run({ world = d, ctrlT = 60, script = { { 30, function(x) x.setPaused(true) end } } })
    check("pausing clears 'Out of fuel'", firstRaise(w, "fuel") and w.cleared.fuel and w.cleared.fuel[1] >= 30
        and w.cleared.fuel[1] <= 36, w.cleared.fuel and w.cleared.fuel[1])
end

------------------------------------------------------------------
-- 5. output chest full (crit with input, warn without) and low
------------------------------------------------------------------
do
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 20)
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.out.inv.slots = fill(27)
    local w = run({ world = d, ctrlT = 40 })
    local r = firstRaise(w, "output")
    check("output full with items queued: crit after 10-20 s", r and r.sev == "crit" and r.title == "Output chest full"
        and r.t >= 10 and r.t <= 20, r and (r.sev .. " " .. r.t))
    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.out.inv.slots = fill(27)
    w = run({ world = d, ctrlT = 40 })
    r = firstRaise(w, "output")
    check("output full, nothing queued: warn", r and r.sev == "warn" and r.title == "Output chest full", r and r.sev)
    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.out.inv.slots = fill(22) -- 5 free <= 6
    w = run({ world = d, ctrlT = 70, script = { { 40, function(x) x.dev.out.inv.slots[22] = nil; x.dev.out.inv.slots[21] = nil end } } })
    r = firstRaise(w, "output")
    check("output low: 'Output chest low' warn", r and r.sev == "warn" and r.title == "Output chest low"
        and r.detail == "5 of 27 slots free", r and r.detail)
    check("output low: clears when room is made", w.cleared.output and w.cleared.output[1] >= 40)
    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.out.inv.slots = fill(22)
    w = run({ world = d, ctrlT = 40, cfg = CFG:gsub("outputWarnSlots = 6", "outputWarnSlots = 0") })
    check("outputWarnSlots = 0: no low warning", not w.raised.output)
    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.out.inv = inventory(5, fill(1))
    w = run({ world = d, ctrlT = 40 })
    check("outputWarnSlots >= chest size: no low warning", not w.raised.output)
    -- a short blip is not raised (held 10 s)
    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    d.out.inv.slots = fill(27)
    w = run({ world = d, ctrlT = 40, script = { { 6, function(x) x.dev.out.inv.slots[27] = nil; x.dev.out.inv.slots[26] = nil
        for i = 1, 20 do x.dev.out.inv.slots[i] = nil end end } } })
    check("output full for under 10 s: not raised", not w.raised.output)
end

------------------------------------------------------------------
-- 6. distributeFuel: an idle furnace resets a stale commitment even with
--    the fuel chest empty, so a furnace loaded by hand later is seen
------------------------------------------------------------------
do
    local d = world()
    local w = run({ world = d, ctrlT = 60, state = '{ savedAt = 0, fuelCommitted = { furnace_0 = 8, furnace_1 = 8 } }',
        script = {
            { 3, function(x) x.committedAt3 = x.fuelCommitted and x.fuelCommitted.furnace_0 end },
            { 5, function(x) x.dev.furnace_0.inv.slots[1] = stack("minecraft:iron_ore", 8) end },
        } })
    check("restored commitment is reset while idle and the fuel chest is empty", w.committedAt3 == 0, w.committedAt3)
    local r = firstRaise(w, "fuel")
    check("a hand-loaded furnace without fuel then raises 'Out of fuel'", r and r.sev == "crit" and r.t >= 15 and r.t <= 30
        and r.detail:find("1 furnaces waiting", 1, true), r and (r.t .. " " .. r.detail))
end

------------------------------------------------------------------
-- 7. events
------------------------------------------------------------------
do
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 16)
    d.fuel.inv.slots[1] = stack("minecraft:mystery_fuel", 64)
    local w = run({ world = d, ctrlT = 40, cfg = CFG:gsub("stuckTimeoutSec = 600", "stuckTimeoutSec = 10") })
    local uf = eventsTitled(w, "Unknown fuel")
    check("'Unknown fuel' once per item", #uf == 1 and uf[1].sev == "warn" and uf[1].detail == "minecraft:mystery_fuel", #uf)
    local jam = eventsTitled(w, "Jam cleared")
    check("'Jam cleared' after an eject, with type, item, furnace and count", #jam >= 1 and jam[1].sev == "warn"
        and jam[1].detail:find("regular can't smelt minecraft:iron_ore", 1, true) and jam[1].detail:find("8 items", 1, true),
        jam[1] and jam[1].detail)

    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    w = run({ world = d, ctrlT = 30, script = {
        { 5, function(x) x.dev.furnace_1.gone = true; x.c:push(0, { "peripheral_detach", "furnace_1" }) end },
        { 15, function(x) x.dev.furnace_1.gone = false; x.c:push(0, { "peripheral", "furnace_1" }) end },
    } })
    local dc = eventsTitled(w, "Furnaces disconnected")
    check("'Furnaces disconnected' only when the count drops", #dc == 1 and dc[1].detail == "was 2, now 1", #dc)

    d = world()
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    w = run({ world = d, ctrlT = 30, script = {
        { 5, function(x) x.getNamesError = true; x.c:push(0, { "peripheral", "x" }) end },
    } })
    local er = eventsTitled(w, "Smelter error, restarting")
    check("main loop error: 'Smelter error, restarting' crit, then it restarts", #er == 1 and er[1].sev == "crit"
        and er[1].detail:find("simulated getNames failure", 1, true) and w.runs == 2, (#er) .. " runs=" .. tostring(w.runs))
    check("Ctrl+T in the main loop: no alert", #eventsTitled(w, "Smelter failed to start") == 0 and #er == 1)

    w = run({ world = { ["in"] = d["in"], fuel = d.fuel, out = d.out }, ctrlT = 60 })
    local fs_ = eventsTitled(w, "Smelter failed to start")
    check("no furnaces: 'Smelter failed to start' crit", #fs_ == 1 and fs_[1].sev == "crit"
        and fs_[1].detail:find("No furnaces found", 1, true), #fs_)
    w = run({ world = { ["in"] = d["in"], fuel = d.fuel, out = d.out }, ctrlT = 3 })
    check("Ctrl+T while starting: no alert", #w.events == 0, #w.events)
end

------------------------------------------------------------------
-- 8. without notify.lua the program behaves as before
------------------------------------------------------------------
do
    local src = PROG
    check("loads notify with the stub from notify.lua's header", src:find('pcall(require, "notify")', 1, true)
        and src:find('notify.setup("smelter")', 1, true))
    check("notify.loop is in the main parallel.waitForAny", src:find("parallel.waitForAny, mainLoop, uiLoop, notify.loop", 1, true))
    local d = world()
    d["in"].inv.slots[1] = stack("minecraft:iron_ore", 16)
    d.fuel.inv.slots[1] = stack("minecraft:coal", 64)
    local w = run({ world = d, ctrlT = 30, noNotify = true })
    check("no notify.lua: runs, moves items and fuel, stops on Ctrl+T", w.ok and #w.events == 0
        and d.furnace_0.inv.slots[1] and d.furnace_0.inv.slots[2] and w.text:find("Super Smelter", 1, true), w.err)
end

print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
