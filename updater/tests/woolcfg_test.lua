-- woolcfg_test.lua: wool_farm.lua reading its special chest names from wool.cfg.
-- Runs the real wool_farm.lua on a simulated computer up to its first
-- peripheral call, then reads the chest names from its locals. A stopped
-- farm must return normally (so the updater does not restart it) before any
-- peripheral is used or any data file is read.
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
local FARM = readRepo("wool_farm/wool_farm.lua")
local CFG = readRepo("wool_farm/wool.cfg")
local DATA = { "chest_wool_data", "activity_log.dat", "ui_state.dat" }

-- The network: name -> { types = {...}, at = seconds (attached later) }.
local CHEST = { "minecraft:chest", "inventory" }
local NET = { ["a:1"] = { types = CHEST }, ["a:2"] = { types = CHEST }, ["a:3"] = { types = CHEST } }

-- Runs the farm. Returns { names = {r, d, s}, vars } if it got to the
-- peripherals, or { stopped = true, out = lines, touched = what it touched }.
-- Only peripheral.isPresent/getType may be used before it starts.
-- opts: devices (default NET), ctrlT (seconds), noNotify (no notify.lua)
-- A recording notify stub (r.notify): events, raised/cleared conditions, ticks.
local function recorder(c)
    local n = { events = {}, conds = {}, raised = {}, cleared = {}, ticks = 0 }
    function n.setup(name) n.source = name end
    for _, sev in ipairs({ "info", "warn", "crit" }) do
        n[sev] = function(title, detail) n.events[#n.events + 1] = { t = c.time, sev = sev, title = title, detail = detail } end
    end
    function n.raise(key, sev, title, detail)
        if not n.conds[key] then n.raised[#n.raised + 1] = { t = c.time, key = key, sev = sev, title = title, detail = detail } end
        n.conds[key] = { sev = sev, title = title, detail = detail }
    end
    function n.clear(key)
        if n.conds[key] then n.cleared[#n.cleared + 1] = { t = c.time, key = key } end
        n.conds[key] = nil
    end
    function n.tick() n.ticks = n.ticks + 1 end
    function n.loop() error("notify.loop is not reached in this test") end
    return n
end

local function start(cfgText, opts)
    opts = opts or {}
    local devices = opts.devices or NET
    local c = Sim.new()
    if cfgText then c:put("wool.cfg", cfgText) end
    for _, d in ipairs(DATA) do c:put(d, "data") end
    local env = c:makeEnv()
    local got, touched = nil, {}
    local function visible(name) local d = devices[name]; return d and (d.at or 0) <= c.time end
    for name, d in pairs(devices) do
        if d.at and not d.silent then c:push(d.at, { "peripheral", name }) end
    end
    if opts.ctrlT then c:push(opts.ctrlT, { "terminate" }) end
    local rec = recorder(c)
    rawset(env, "require", function(name)
        if name == "notify" then
            if opts.noNotify then error("module 'notify' not found", 2) end
            return rec
        end
        return {}
    end)
    rawset(env, "peripheral", setmetatable({
        isPresent = function(name) return visible(name) and true or false end,
        getType = function(name)
            if not visible(name) then return nil end
            return (unpack or table.unpack)(devices[name].types)
        end,
        find = function()
            local vars, i = {}, 1
            while true do
                local n, v = debug.getlocal(2, i)
                if not n then break end
                vars[n] = v; i = i + 1
            end
            got = vars
            error("STOP", 0)
        end,
    }, { __index = function(_, k) touched[#touched + 1] = "peripheral." .. k; return function() end end }))
    local open = env.fs.open
    env.fs.open = function(p, mode)
        for _, d in ipairs(DATA) do if p == d then touched[#touched + 1] = d end end
        return open(p, mode)
    end
    local f = assert(loadstring(FARM, "@wool_farm.lua"))
    setfenv(f, env)
    c.dead = false
    local ok, err = pcall(f)
    if err == "STOP" and got then
        return { names = { got.retrieveChestName, got.depositChestName, got.shearsChestName }, vars = got,
            time = c.time, text = table.concat(c.out, "\n"), out = c.out, touched = touched, notify = rec }
    end
    local same = true
    for _, d in ipairs(DATA) do if c:get(d) ~= "data" then same = false end end
    return { stopped = ok, err = err, out = c.out, text = table.concat(c.out, "\n"), touched = touched, dataSame = same,
        time = c.time, notify = rec }
end

local function stopsCleanly(label, r, mustSay, reasonLine)
    check(label .. ": stops with a normal exit (no restart loop)", r.stopped == true, tostring(r.err))
    check(label .. ": before touching any chest or data", r.touched and #r.touched == 0 and r.dataSame,
        r.touched and table.concat(r.touched, ","))
    for _, s in ipairs(mustSay) do
        check(label .. ": says " .. s, r.text and r.text:find(s, 1, true) ~= nil, r.text)
    end
    local wide = {}
    -- (a broken file's reason line is Lua's own error text; CC wraps it)
    for i, l in ipairs(r.out or {}) do if #l > 51 and not (reasonLine and i == 2) then wide[#wide + 1] = l end end
    check(label .. ": every line of its own fits 51 columns", #wide == 0, table.concat(wide, " | "))
end

-- shipped and missing: no built-in chest names anywhere
check("the shipped wool.cfg names no chest", not CFG:find("minecraft:chest", 1, true) or
    not CFG:match('=%s*"minecraft:chest_%d+"'))
check("wool_farm.lua has no fallback chest names", not FARM:find('"minecraft:chest_4"', 1, true)
    and not FARM:find('"minecraft:chest_5"', 1, true) and not FARM:find('"minecraft:chest_38"', 1, true))
stopsCleanly("shipped wool.cfg (all blank)", start(CFG),
    { "set these chests in wool.cfg first", "retrieve", "deposit", "shears", "edit wool.cfg" })
stopsCleanly("no wool.cfg", start(nil), { "wool.cfg not found", "edit wool.cfg", "retrieve", "deposit", "shears" })
local one = start('return { retrieve = "a:1", deposit = "a:2", shears = "" }')
stopsCleanly("one chest blank", one, { "shears" })
check("one chest blank: only that one is listed", one.text and not one.text:find("  retrieve:", 1, true))
stopsCleanly("one chest missing", start('return { retrieve = "a:1", deposit = "a:2" }'), { "shears" })

-- a complete file is used
local r = start('return { retrieve = "a:1", deposit = "a:2", shears = "a:3" }')
check("complete wool.cfg is used", r.names and table.concat(r.names, ",") == "a:1,a:2,a:3")
local ig = r.vars and r.vars.ignore_chests
check("its chests are kept out of wool storage", ig and ig["a:1"] and ig["a:2"] and ig["a:3"])
check("all chests present: starts at once, says nothing", r.time == 0 and r.text == "", r.text)

-- F2: how to find a name, and that a modem click disconnects a connected chest
local blank = start(CFG)
check("the stop message leads with the modem right-click, peripherals second", blank.text
    and blank.text:find("right-click the chest's wired modem", 1, true)
    and blank.text:find("peripherals lists them", 1, true)
    and blank.text:find("wired modem", 1, true) < blank.text:find("peripherals", 1, true), blank.text)
check("the stop message says a second modem click reconnects", blank.text and blank.text:find("turns it OFF", 1, true)
    and blank.text:find("right-click it again to\nreconnect", 1, true), blank.text)
check("wool.cfg says the same, modem first", CFG:find('"peripherals"', 1, true) and CFG:find("DISCONNECTS", 1, true)
    and CFG:find("right-click it again", 1, true) and CFG:find("wired", 1, true) < CFG:find("peripherals", 1, true))
-- N2: nothing in the shipped configs is cut off in CC's 51-column edit
for _, f in ipairs({ "wool_farm/wool.cfg", "player_info/player_info.cfg" }) do
    local wideLines = {}
    for l in readRepo(f):gmatch("[^\n]*") do if #l > 51 then wideLines[#wideLines + 1] = l end end
    check(f .. ": every line fits 51 columns", #wideLines == 0, table.concat(wideLines, " | "))
end

-- F3: every name must be a connected inventory before anything is used
local function waits(label, r, mustSay)
    check(label .. ": waits, then Ctrl+T stops with a normal exit", r.stopped == true and r.text:find("wool_farm stopped.", 1, true)
        and r.time >= 30, tostring(r.err) .. " t=" .. tostring(r.time))
    check(label .. ": nothing but names and types read, no data", #r.touched == 0 and r.dataSame, table.concat(r.touched or {}, ","))
    for _, s in ipairs(mustSay) do check(label .. ": says " .. s, r.text:find(s, 1, true) ~= nil, r.text) end
    local wide, count = {}, 0
    for _, l in ipairs(r.out) do if #l > 51 then wide[#wide + 1] = l end end
    check(label .. ": fits 51 columns", #wide == 0, table.concat(wide, " | "))
    local _, shown = r.text:gsub("waiting for these chests in wool.cfg:", "")
    check(label .. ": the message is shown once, not every check", shown == 1, shown)
    check(label .. ": fits 19 rows", #r.out <= 19, #r.out)
end
local typo = 'return { retrieve = "a:1", deposit = "a:22", shears = "a:3" }'
waits("misspelled name", start(typo, { ctrlT = 30 }),
    { "deposit = a:22: not found", "Ctrl+T, edit wool.cfg", "run wool_farm again", "Checking every 5 s",
      "peripherals lists them", "right-click it again to" })
local notChest = { ["a:1"] = { types = CHEST }, ["a:2"] = { types = CHEST }, ["a:3"] = { types = { "monitor" } } }
waits("a name that is not a chest", start('return { retrieve = "a:1", deposit = "a:2", shears = "a:3" }',
    { devices = notChest, ctrlT = 30 }), { "shears = a:3: not a chest" })
local all3 = start('return { retrieve = "x:1", deposit = "x:2", shears = "x:3" }', { devices = {}, ctrlT = 30 })
waits("none present", all3, { "retrieve = x:1: not found", "deposit = x:2: not found", "shears = x:3: not found" })
check("none present: the other settings are not named", not all3.text:find("a:1", 1, true))
-- a chest missing for a while (chunk or server restart): starts once it is there
local late = { ["a:1"] = { types = CHEST }, ["a:2"] = { types = CHEST, at = 23 }, ["a:3"] = { types = CHEST } }
r = start('return { retrieve = "a:1", deposit = "a:2", shears = "a:3" }', { devices = late })
check("chest attached later: starts once it appears", r.names and r.names[2] == "a:2" and r.time >= 23 and r.time < 30,
    tostring(r.err) .. " t=" .. tostring(r.time))
check("chest attached later: said it was waiting, then that it starts", r.text and r.text:find("deposit = a:2: not found", 1, true)
    and r.text:find("all chests found, starting", 1, true), r.text)
check("chest attached later: nothing touched while waiting", r.touched and #r.touched == 0)
-- a chest that comes back without a peripheral event is found by the periodic check
local quiet = { ["a:1"] = { types = CHEST }, ["a:2"] = { types = CHEST }, ["a:3"] = { types = CHEST } }
r = start('return { retrieve = "a:1", deposit = "a:2", shears = "a:3" }',
    { devices = { ["a:1"] = quiet["a:1"], ["a:2"] = quiet["a:2"], ["a:3"] = { types = CHEST, at = 12, silent = true } } })
check("chest back without an event: found by the 5 s recheck", r.names and r.time >= 12 and r.time <= 17,
    tostring(r.err) .. " t=" .. tostring(r.time))

-- broken files: a clear message, the same clean stop
local cases = {
    { "syntax error", "return { retrieve = ", "wool.cfg is broken:" },
    { "not a table", "return 5", "it must return a table" },
    { "runtime error", "return { retrieve = nil .. 1 }", "wool.cfg is broken:" },
    { "unknown key (typo)", 'return { retrieve = "a", deposit = "b", shears = "c", sheers = "d" }', "unknown setting sheers" },
    { "number instead of a name", 'return { retrieve = 4, deposit = "b", shears = "c" }', "retrieve must be a chest name" },
    { "empty file", "", "it must return a table" },
    { "cannot touch the computer", 'fs.delete("chest_wool_data") return {}', "wool.cfg is broken:" },
}
for _, case in ipairs(cases) do
    stopsCleanly("broken wool.cfg (" .. case[1] .. ")", start(case[2]), { case[3], "edit wool.cfg" }, true)
end
-- base alerts (merged-hud-alerts.md 3.2)
local function titled(res, title)
    local list = {}
    for _, e in ipairs(res.notify.events) do if e.title == title then list[#list + 1] = e end end
    return list
end
r = start(CFG)
check("alerts: notify.setup(\"wool\")", r.notify.source == "wool")
local nc = titled(r, "Wool farm not configured")
check("not configured: one 'Wool farm not configured' crit with the first lines", #nc == 1 and nc[1].sev == "crit"
    and nc[1].detail:find("set these chests in wool.cfg first", 1, true), nc[1] and nc[1].detail)
r = start("return 5")
nc = titled(r, "Wool farm not configured")
check("broken wool.cfg: 'Wool farm not configured' names the problem", #nc == 1
    and nc[1].detail:find("it must return a table", 1, true), nc[1] and nc[1].detail)
r = start(typo, { ctrlT = 50 })
local ch = r.notify.raised[1]
check("chests missing 30 s: 'Wool farm waiting for chests' crit with the problem lines", ch and ch.key == "chests"
    and ch.sev == "crit" and ch.t >= 30 and ch.t <= 35 and ch.detail:find("deposit = a:22: not found", 1, true),
    ch and (ch.t .. " " .. ch.detail))
check("chests missing: notify.tick() at each wake", r.notify.ticks >= 9, r.notify.ticks)
check("chests missing, Ctrl+T: stops cleanly, no event sent", r.stopped == true and #r.notify.events == 0)
r = start(typo, { ctrlT = 25 })
check("chests missing under 30 s: no alert", #r.notify.raised == 0)
local later = { ["a:1"] = { types = CHEST }, ["a:2"] = { types = CHEST, at = 41 }, ["a:3"] = { types = CHEST } }
r = start('return { retrieve = "a:1", deposit = "a:2", shears = "a:3" }', { devices = later })
check("chest found after the alert: the condition is cleared", r.names and r.notify.raised[1] and r.notify.cleared[1]
    and r.notify.cleared[1].key == "chests" and r.notify.cleared[1].t >= 41 and not r.notify.conds.chests)
-- without notify.lua: exactly as before
local plain = start(CFG, { noNotify = true })
stopsCleanly("no notify.lua, shipped wool.cfg", plain, { "set these chests in wool.cfg first" })
check("no notify.lua: the same screen", plain.text == start(CFG).text)
local plainWait = start(typo, { ctrlT = 40, noNotify = true })
check("no notify.lua: waits for chests, Ctrl+T stops cleanly", plainWait.stopped == true
    and plainWait.text:find("wool_farm stopped.", 1, true))
r = start('return { retrieve = "a:1", deposit = "a:2", shears = "a:3" }', { noNotify = true })
check("no notify.lua: starts with all chests", r.names and table.concat(r.names, ",") == "a:1,a:2,a:3")

-- Unit tests of wool_farm.lua's own functions, cut out of the real file and
-- compiled after stub locals of the same names (the full farm needs a monitor,
-- ButtonManager and a chest network: harness deferred, see the playtest rulings).
local function cut(fromText, toText)
    local a = assert(FARM:find(fromText, 1, true), "not found: " .. fromText)
    local b = assert(FARM:find(toText, a, true), "not found: " .. toText)
    return FARM:sub(a, b - 1)
end
local ALERT_SRC = cut("local alert = {", "local chestConfig, configProblem")
local REBALANCE_SRC = cut("local function rebalanceColor(itemName)", "-- Unassigns any backup chest")
    .. cut("local function rebalanceAllColors()", "-- Always running via parallel.waitForAny, same as refillShearsLoop.")
local REPORT_SRC = cut("local function reportError(labelId, what, err)", "------------------------------------------------------------------\n-- DISPLAY REFRESH HELPERS")

-- w: { lists = chest_wool_data, chests = chestsByName, full = { [name] = true }, errs = { [name] = true } }
local function woolUnit(w)
    local rec = recorder({ time = 0 })
    local env = setmetatable({ W = w, REC = rec }, { __index = _G })
    local src = [[
local notify = REC
local WOOL_COLORS = { { name = "White", itemName = "minecraft:white_wool" }, { name = "Red", itemName = "minecraft:red_wool" } }
local WOOL_ITEM_TO_INFO = {}
for _, e in ipairs(WOOL_COLORS) do WOOL_ITEM_TO_INFO[e.itemName] = e end
local chest_wool_data, chestsByName = W.lists, W.chests
local function logMessage(title, detail) W.logged = (W.logged or 0) + 1 end
local function unassignEmptyBackups() return 0 end
local function isChestNearlyFull(chest)
    if W.errs[chest.name] then error("chest " .. chest.name .. " failed") end
    return W.full[chest.name] == true
end
local function relieveMainChest(itemName, lists, chestName, sourceChest) return 0, true end -- no spare chest
local ButtonManager = { setText = function() end }
]] .. ALERT_SRC .. REBALANCE_SRC .. REPORT_SRC .. "\nreturn alert, rebalanceAllColors, reportError\n"
    local f = assert(loadstring(src, "=wool_farm.lua (cut)"))
    setfenv(f, env)
    local alert, rebalanceAll, reportError = f()
    return rec, alert, rebalanceAll, reportError
end

do -- B1: a removed full main chest no longer keeps "Wool storage full" raised
    local white = { main = { "c1" }, backup = {} }
    local w = { lists = { ["minecraft:white_wool"] = white }, chests = { c1 = { name = "c1" } }, full = { c1 = true }, errs = {} }
    local rec, _, rebalanceAll = woolUnit(w)
    rebalanceAll()
    check("B1 storage: blocked colour raises 'Wool storage full'", rec.conds.storage and rec.conds.storage.sev == "crit"
        and rec.conds.storage.detail:find("White", 1, true))
    w.chests.c1 = nil                         -- the full chest is broken off
    w.chests.c2 = { name = "c2" }             -- a new chest, scanned in
    white.main[#white.main + 1] = "c2"
    rebalanceAll()
    check("B1 storage: one clean pass after the removal keeps it", rec.conds.storage ~= nil)
    rebalanceAll()
    check("B1 storage: two clean passes clear it (the missing chest is skipped)", rec.conds.storage == nil)
    -- a chest that errors still counts as unknown: nothing clears
    w = { lists = { ["minecraft:white_wool"] = { main = { "c1", "c3" }, backup = {} } },
          chests = { c1 = { name = "c1" }, c3 = { name = "c3" } }, full = { c1 = true }, errs = {} }
    rec, _, rebalanceAll = woolUnit(w)
    rebalanceAll()
    w.full.c1 = nil
    w.errs.c3 = true
    rebalanceAll(); rebalanceAll(); rebalanceAll()
    check("B1 storage: a main chest that errors leaves it raised", rec.conds.storage ~= nil)
    w.errs.c3 = nil
    rebalanceAll(); rebalanceAll()
    check("B1 storage: clears after two clean passes once the error is gone", rec.conds.storage == nil)
end

do -- B3: Ctrl+T during a button action sends nothing and stops
    local rec, _, _, reportError = woolUnit({ lists = {}, chests = {}, full = {}, errs = {} })
    local ok, err = pcall(reportError, "depositStatus", "Deposit", "Terminated")
    check("B3 reportError with Terminated: raised again, nothing sent", not ok and err == "Terminated" and #rec.events == 0,
        tostring(err) .. " events=" .. #rec.events)
    ok = pcall(reportError, "depositStatus", "Deposit", "chest gone")
    check("B3 reportError with another error: 'Wool deposit failed' sent, no raise", ok and #rec.events == 1
        and rec.events[1].title == "Wool deposit failed" and rec.events[1].sev == "warn")
end

print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
