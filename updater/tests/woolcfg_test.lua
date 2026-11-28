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
-- opts: devices (default NET), ctrlT (seconds)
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
    rawset(env, "require", function() return {} end)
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
            time = c.time, text = table.concat(c.out, "\n"), out = c.out, touched = touched }
    end
    local same = true
    for _, d in ipairs(DATA) do if c:get(d) ~= "data" then same = false end end
    return { stopped = ok, err = err, out = c.out, text = table.concat(c.out, "\n"), touched = touched, dataSame = same,
        time = c.time }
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
print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
