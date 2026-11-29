-- playerinfo_test.lua: player_info.lua finding its peripherals and reading
-- player_info.cfg. Runs the real program on a simulated computer with stub
-- Advanced Peripherals devices, up to parallel.waitForAny, then reads its locals.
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
local PROG = readRepo("player_info/player_info.lua")
local CFG = readRepo("player_info/player_info.cfg")

-- devices: { [name] = { types = { ... }, at = seconds (attached later) } }
-- opts: cfg (text), ctrlT (seconds)
local function start(devices, opts)
    opts = opts or {}
    local c = Sim.new()
    if opts.cfg then c:put("player_info.cfg", opts.cfg) end
    local env = c:makeEnv()
    local wrapped = {}
    local function visible(name) local d = devices[name]; return d and (d.at or 0) <= c.time end
    rawset(env, "peripheral", {
        getNames = function()
            local r = {}
            for name in pairs(devices) do if visible(name) then r[#r + 1] = name end end
            table.sort(r)
            return r
        end,
        getType = function(name)
            if not visible(name) then return nil end
            return (unpack or table.unpack)(devices[name].types)
        end,
        isPresent = function(name) return visible(name) and true or false end,
        wrap = function(name)
            if not visible(name) then return nil end
            wrapped[#wrapped + 1] = name
            return { name = name }
        end,
        find = function() error("player_info must not use peripheral.find (it cannot tell several apart)") end,
    })
    -- a recording notify stub (r.notify), or none at all (opts.noNotify)
    local rec = { events = {}, conds = {}, raised = {}, cleared = {}, ticks = 0 }
    function rec.setup(name) rec.source = name end
    for _, sev in ipairs({ "info", "warn", "crit" }) do
        rec[sev] = function(title, detail) rec.events[#rec.events + 1] = { t = c.time, sev = sev, title = title, detail = detail } end
    end
    function rec.raise(key, sev, title, detail)
        if not rec.conds[key] then rec.raised[#rec.raised + 1] = { t = c.time, key = key, sev = sev, title = title, detail = detail } end
        rec.conds[key] = { sev = sev, title = title, detail = detail }
    end
    function rec.clear(key)
        if rec.conds[key] then rec.cleared[#rec.cleared + 1] = { t = c.time, key = key } end
        rec.conds[key] = nil
    end
    function rec.tick() rec.ticks = rec.ticks + 1 end
    rec.loop = function() end
    rawset(env, "require", function(name)
        if name == "notify" and not opts.noNotify then return rec end
        error("module '" .. tostring(name) .. "' not found", 2)
    end)
    local got
    rawset(env, "parallel", { waitForAny = function(...)
        -- the program's locals: the first caller level that has them (the
        -- call is wrapped in pcall, which is a level of its own)
        for level = 2, 5 do
            local vars, i = {}, 1
            while true do
                local n, v = debug.getlocal(level, i)
                if not n then break end
                vars[n] = v; i = i + 1
            end
            if vars.chatbox then got = vars break end
        end
        got = got or {}
        got.parallelArgs = { ... }
        error("STOP", 0)
    end })
    for name, d in pairs(devices) do
        if d.at then c:push(d.at, { "peripheral", name }) end
    end
    if opts.ctrlT then c:push(opts.ctrlT, { "terminate" }) end
    local f = assert(loadstring(PROG, "@player_info.lua"))
    setfenv(f, env)
    c.dead = false
    local ok, err = pcall(f)
    local text = table.concat(c.out, "\n")
    local wide = {}
    for _, l in ipairs(c.out) do if #l > 51 then wide[#wide + 1] = l end end
    if err == "STOP" and got then
        return { running = true, vars = got, text = text, wide = wide, time = c.time, wrapped = wrapped, notify = rec }
    end
    return { stopped = ok, err = err, text = text, wide = wide, time = c.time, wrapped = wrapped, notify = rec }
end

local function has(r, s) return r.text:find(s, 1, true) ~= nil end
local AP_NEW = { chat = { types = { "chat_box" } }, det = { types = { "player_detector" } } }

-- auto-detection
local r = start({ left = AP_NEW.chat, back = AP_NEW.det })
check("finds chat_box and player_detector on any side", r.running and r.vars.chatbox and r.vars.chatbox.name == "left"
    and r.vars.detector.name == "back", r.err)
r = start({ chatBox_0 = { types = { "chatBox" } }, playerDetector_3 = { types = { "playerDetector" } } })
check("finds older camelCase types over a wired network", r.running and r.vars.chatbox.name == "chatBox_0"
    and r.vars.detector.name == "playerDetector_3", r.err)
r = start({ chat_box_1 = { types = { "chat_box", "peripheral_hub" } }, top = { types = { "modem" } },
    player_detector_0 = { types = { "player_detector" } } })
check("matches any of a peripheral's types, ignores other devices", r.running and r.vars.chatbox.name == "chat_box_1")

-- defaults when there is no player_info.cfg
check("no player_info.cfg: default chat settings", r.vars and r.vars.chat_prefix == "Player Info" and r.vars.chat_brackets == "[]"
    and r.vars.chat_bracket_color == nil and r.vars.chat_range == nil and r.vars.chat_utf_support == nil
    and r.vars.track_interval == 30)
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = CFG })
check("the shipped player_info.cfg: the same generic defaults, peripherals auto-detected", r.running
    and r.vars.chat_prefix == "Player Info" and r.vars.chat_range == nil and r.vars.track_interval == 30
    and r.vars.chatbox.name == "left")
local shipped = assert(loadstring(CFG))()
check("the shipped player_info.cfg names no peripheral or side", shipped.chatBox == "" and shipped.playerDetector == "")
check("player_info.lua no longer wraps a fixed side", not PROG:find('peripheral.wrap("left")', 1, true)
    and not PROG:find('peripheral.wrap("right")', 1, true))

-- settings from player_info.cfg
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { chatPrefix = "Base", chatBracketColor = "&a", '
    .. 'chatRange = 64, chatUtf = true, trackInterval = 10, chatBrackets = "<>" }' })
check("settings are used", r.running and r.vars.chat_prefix == "Base" and r.vars.chat_bracket_color == "&a"
    and r.vars.chat_range == 64 and r.vars.chat_utf_support == true and r.vars.track_interval == 10
    and r.vars.chat_brackets == "<>", r.err)

-- chatBrackets: "" means the Advanced Peripherals default (nil is passed, AP uses "[]")
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { chatBrackets = "" }' })
check('chatBrackets = "": runs, passes nil (the default)', r.running and r.vars.chat_brackets == nil, r.text)
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { chatUtf = true, chatBrackets = "\194\171\194\187" }' })
check("chatBrackets of 2 UTF-8 characters with chatUtf: accepted", r.running and r.vars.chat_brackets == "\194\171\194\187", r.text)
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { chatUtf = true, chatBrackets = "\227\128\144\227\128\145" }' })
check("chatBrackets of 2 three-byte characters with chatUtf: accepted", r.running, r.text)
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { chatUtf = true, chatBrackets = "\240\159\148\165" }' })
check("chatBrackets of one emoji with chatUtf (2 UTF-16 units, as Advanced Peripherals counts): accepted",
    r.running and r.vars.chat_brackets == "\240\159\148\165", r.text)

-- several of a kind
local two = { cb_a = { types = { "chat_box" } }, cb_b = { types = { "chat_box" } }, det = AP_NEW.det }
r = start(two)
check("two chat boxes, none named: stops cleanly, lists them, says what to set", r.stopped == true
    and has(r, "2 Chat Boxes found") and has(r, "cb_a, cb_b") and has(r, 'chatBox = "<name>"')
    and has(r, "player_info.cfg"), r.text)
r = start(two, { cfg = 'return { chatBox = "cb_b" }' })
check("two chat boxes, one named in player_info.cfg: that one", r.running and r.vars.chatbox.name == "cb_b")
r = start(two, { cfg = 'return { chatBox = "det" }' })
check("named peripheral of the wrong type: stops cleanly, says so", r.stopped == true and has(r, "det is not a Chat Box"))

-- missing peripherals: a plain message, then a wait (no crash, no restart loop)
r = start({ left = AP_NEW.chat, back = { types = { "player_detector" }, at = 12 } })
check("no Player Detector: says so and waits", has(r, "no Player Detector found") and has(r, "Waiting for it (Ctrl+T to stop)."))
check("...then starts once one is attached", r.running and r.vars.detector.name == "back" and r.time >= 12)
r = start({ left = AP_NEW.chat }, { ctrlT = 30 })
check("no Player Detector, Ctrl+T: stops with a normal exit", r.stopped == true and has(r, "player_info stopped."), r.err)
r = start({}, { ctrlT = 5 })
check("nothing attached: names the Chat Box", r.stopped == true and has(r, "no Chat Box found"))
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { playerDetector = "pd_9" }', ctrlT = 5 })
check("named peripheral missing: names it, waits, Ctrl+T stops cleanly", r.stopped == true
    and has(r, "no peripheral named pd_9") and has(r, "playerDetector"))

-- broken player_info.cfg: a clear message and a clean stop, before any peripheral is used
local broken = {
    { "syntax error", "return { chatPrefix = ", "player_info.cfg is broken:" },
    { "not a table", "return 5", "it must return a table" },
    { "unknown setting (typo)", 'return { chatPrefx = "x" }', "unknown setting chatPrefx" },
    { "wrong type", 'return { trackInterval = "30" }', "trackInterval must be a number" },
    { "bad range", "return { chatRange = -1 }", "chatRange must be 0 or more" },
    { "zero interval", "return { trackInterval = 0 }", "trackInterval must be more than 0" },
    -- Advanced Peripherals rejects brackets that are not 2 characters (and sends nothing)
    { "one bracket", 'return { chatBrackets = "[" }', 'chatBrackets must be 2 characters' },
    { "three brackets", 'return { chatBrackets = "[[]" }', 'chatBrackets must be 2 characters' },
    { "a space", 'return { chatBrackets = " " }', 'chatBrackets must be 2 characters' },
    { "UTF-8 brackets without chatUtf", 'return { chatBrackets = "\194\171\194\187" }', 'chatBrackets must be 2 characters' },
    { "4 UTF-8 characters with chatUtf", 'return { chatUtf = true, chatBrackets = "\194\171\194\187\194\171\194\187" }',
      'chatBrackets must be 2 characters' },
    -- an emoji is 2 UTF-16 units for Advanced Peripherals: two of them are 4
    { "two emoji with chatUtf", 'return { chatUtf = true, chatBrackets = "\240\159\148\165\240\159\148\165" }',
      'chatBrackets must be 2 characters' },
}
for _, case in ipairs(broken) do
    r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = case[2] })
    check("broken player_info.cfg (" .. case[1] .. "): clean stop with the reason", r.stopped == true and has(r, case[3])
        and has(r, "edit player_info.cfg") and #r.wrapped == 0, r.text)
end

-- every message fits the 51-column terminal
local all = {}
for _, devs in ipairs({ {}, two }) do
    local x = start(devs, { ctrlT = 5 })
    for _, l in ipairs(x.wide) do all[#all + 1] = l end
end
local x = start(two, { cfg = 'return { chatBox = "det" }' })
for _, l in ipairs(x.wide) do all[#all + 1] = l end
x = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = 'return { playerDetector = "pd_9" }', ctrlT = 5 })
for _, l in ipairs(x.wide) do all[#all + 1] = l end
check("messages fit 51 columns", #all == 0, table.concat(all, " | "))

-- base alerts (merged-hud-alerts.md 3.3)
local function titled(res, title)
    local list = {}
    for _, e in ipairs(res.notify.events) do if e.title == title then list[#list + 1] = e end end
    return list
end
r = start({ left = AP_NEW.chat, right = AP_NEW.det })
check("alerts: notify.setup(\"players\"), notify.loop in the main parallel.waitForAny", r.notify.source == "players"
    and r.vars.parallelArgs and #r.vars.parallelArgs == 5 and r.vars.parallelArgs[5] == r.notify.loop)
check("running: no alert before the main loop", #titled(r, "Player Info stopped") == 0 and #r.notify.raised == 0)
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = "return 5" })
local st = titled(r, "Player Info stopped")
check("broken config: one 'Player Info stopped' crit with the reason", #st == 1 and st[1].sev == "crit"
    and st[1].detail:find("it must return a table", 1, true), st[1] and st[1].detail)
r = start(two)
st = titled(r, "Player Info stopped")
check("several chat boxes: 'Player Info stopped' crit naming them", #st == 1 and st[1].detail:find("cb_a, cb_b", 1, true),
    st[1] and st[1].detail)
r = start({ left = AP_NEW.chat }, { ctrlT = 50 })
local dv = r.notify.raised[1]
check("device missing 30 s: 'Device missing' warn", dv and dv.key == "devices" and dv.sev == "warn"
    and dv.title == "Device missing" and dv.t >= 30 and dv.t <= 35
    and dv.detail:find("no Player Detector found", 1, true), dv and (dv.t .. " " .. dv.detail))
check("device missing: notify.tick() every 5 s", r.notify.ticks >= 9, r.notify.ticks)
check("device missing, Ctrl+T: stops cleanly, no event", r.stopped == true and has(r, "player_info stopped.")
    and #r.notify.events == 0)
r = start({ left = AP_NEW.chat }, { ctrlT = 25 })
check("device missing under 30 s: no alert", #r.notify.raised == 0)
r = start({ left = AP_NEW.chat, back = { types = { "player_detector" }, at = 42 } })
check("device attached after the alert: cleared, then it runs", r.running and r.notify.raised[1]
    and r.notify.cleared[1] and r.notify.cleared[1].key == "devices" and not r.notify.conds.devices)
-- without notify.lua: as before
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { noNotify = true })
check("no notify.lua: finds its peripherals and runs", r.running and r.vars.chatbox.name == "left", r.err)
r = start({ left = AP_NEW.chat, right = AP_NEW.det }, { cfg = "return 5", noNotify = true })
check("no notify.lua, broken config: the same clean stop", r.stopped == true and has(r, "it must return a table"))
r = start({ left = AP_NEW.chat }, { ctrlT = 40, noNotify = true })
check("no notify.lua, device missing: waits, Ctrl+T stops", r.stopped == true and has(r, "player_info stopped."))
check("join/leave are info events; the main loop is protected",
    PROG:find('notify.info(tostring(username) .. " joined"', 1, true) and PROG:find('notify.info(tostring(username) .. " left"', 1, true)
    and PROG:find('notify.crit("Player Info crashed"', 1, true) and PROG:find('print("player_info stopped.")\n        return', 1, true))

print(pass .. " passed, " .. fail .. " failed")
if fail == 0 then print("ALL TESTS PASSED") end
