-- version: 2
-- notify.lua: post base status notifications to the status hub.
--
-- Include in every program (works even when this file is missing):
--   local ok, notify = pcall(require, "notify")
--   if not ok then
--       notify = setmetatable({ loop = function() while true do sleep(3600) end end },
--           { __index = function() return function() end end })
--   end
--   notify.setup("smelter")
--
-- API (see status_hub/README.md):
--   notify.info/warn/crit(title, detail, opts)   events; opts = { hud = false }
--   notify.raise(key, "warn"|"crit", title, detail), notify.clear(key)   conditions
--   notify.loop()  never returns (add to parallel.waitForAny), or notify.tick() at least every 1 s
--   notify.config(dir) -> { channel, key, found }
--   notify.deliver(fn)  from then on every snapshot goes to fn(msg) instead of
--                       the modems (NavHUD uses it for its own alerts: a
--                       computer does not hear its own modem messages)
--
-- Rules: never errors, never prints, never yields (except inside loop).
-- Sends the raw modem API only, on modems directly on a side of the computer.
-- Until loop/tick is first called (a one-shot script), every change is sent at
-- once; after that, at most one change-triggered send per second (crit at once).
-- A condition raised by a script that never calls loop/tick never clears:
-- only Forget on the hub removes it.

local notify = {}

-- Tunables -------------------------------------------------------------------
local HEARTBEAT_MS  = 10000  -- full snapshot at least this often (once loop/tick runs)
local MIN_GAP_MS    = 1000   -- at most one change-triggered send per gap (crit ignores it)
local CLEAR_HOLD_MS = 10000  -- clear() waits this long; raise() cancels it
local MAX_EVENTS    = 8      -- events kept in every snapshot
local EVENT_AGE_MS  = 600000 -- ... for at most 10 min
local MAX_CONDS     = 10     -- an 11th condition key is ignored
local SRC_LEN, KEY_LEN, TITLE_LEN, DETAIL_LEN = 16, 32, 40, 200
local DEFAULT_CHANNEL = 4210
local CFG_NAME = "basehub.cfg"
-------------------------------------------------------------------------------

local function now() return os.epoch("utc") end

local src = "unnamed"
local boot = now()
local counter = 0      -- n: send counter for this boot
local seq = 0          -- event sequence for this boot
local hb = 0           -- 0 until loop/tick is called
local conds = {}       -- key -> { sev, title, detail }
local clearAt = {}     -- key -> time clear() was called
local events = {}      -- { seq, sev, title, detail, t, hud }
local pending = false  -- a change is waiting to be sent
local critPending = false
local lastSend = nil
local cfg = nil
local deliverTo = nil  -- notify.deliver: snapshots go here instead of the modems

local function clean(v, max)
    if v == nil then return "" end
    local s = tostring(v):gsub("%c", " ")
    return s:sub(1, max)
end

local function validChannel(c)
    return type(c) == "number" and c == math.floor(c) and c >= 0 and c <= 65534
end

local function programDir()
    if type(shell) == "table" and shell.getRunningProgram then
        local ok, p = pcall(shell.getRunningProgram)
        if ok and type(p) == "string" then return fs.getDir(p) end
    end
    return "" -- the updater puts everything in the computer's root
end

-- found: the file exists. problem: nil, or what is wrong with it (the
-- defaults are used for anything wrong).
local function readConfig(dir)
    local out = { channel = DEFAULT_CHANNEL, key = "", found = false }
    if dir == nil then dir = programDir() end
    local path = fs.combine(tostring(dir), CFG_NAME)
    if not fs.exists(path) or fs.isDir(path) then return out end
    out.found = true
    local h = fs.open(path, "r")
    if not h then out.problem = "cannot be read" return out end
    local text = h.readAll()
    h.close()
    local t = textutils.unserialise(text or "")
    if type(t) ~= "table" then
        out.problem = "is not a { ... } table (check the braces and quotes)"
        return out
    end
    local problems = {}
    if t.channel ~= nil then
        if validChannel(t.channel) then out.channel = t.channel
        else problems[#problems + 1] = "channel must be a whole number 0-65534" end
    end
    if t.key ~= nil then
        if type(t.key) == "string" then out.key = t.key
        else problems[#problems + 1] = "key must be text in quotes" end
    elseif text:find("key%s*=") then -- key = mykey (no quotes) reads as nil: not "no key"
        problems[#problems + 1] = "key must be text in quotes"
    end
    for k in pairs(t) do
        if k ~= "channel" and k ~= "key" then problems[#problems + 1] = "unknown setting " .. tostring(k) end
    end
    if #problems > 0 then out.problem = table.concat(problems, "; ") end
    return out
end

function notify.config(dir)
    local ok, r = pcall(readConfig, dir)
    if ok and type(r) == "table" then return r end
    return { channel = DEFAULT_CHANNEL, key = "", found = false, problem = "cannot be read" }
end

local function sideModems()
    local list = {}
    for _, side in ipairs(redstone.getSides()) do
        if peripheral.getType(side) == "modem" then list[#list + 1] = side end
    end
    return list
end

local function pruneEvents(t)
    while #events > MAX_EVENTS do table.remove(events, 1) end
    while events[1] and t - events[1].t > EVENT_AGE_MS do table.remove(events, 1) end
end

local function snapshot(t)
    local c = {}
    for k, v in pairs(conds) do c[k] = { sev = v.sev, title = v.title, detail = v.detail } end
    local ev = {}
    for i, e in ipairs(events) do
        ev[i] = { seq = e.seq, sev = e.sev, title = e.title, detail = e.detail,
                  age = math.max(0, math.floor((t - e.t) / 1000)), hud = e.hud }
    end
    return { p = "basehub", v = 1, kind = "snap", key = cfg.key, src = src, cid = os.getComputerID(),
             boot = boot, n = counter, hb = hb, conds = c, events = ev }
end

local function send(t)
    if not cfg then cfg = notify.config() end
    pruneEvents(t)
    counter = counter + 1
    lastSend, pending, critPending = t, false, false
    if deliverTo then
        pcall(deliverTo, snapshot(t))
        return
    end
    local sides = sideModems()
    if #sides == 0 then return end -- the next snapshot carries the full state anyway
    local msg = snapshot(t)
    for _, side in ipairs(sides) do
        pcall(peripheral.call, side, "transmit", cfg.channel, cfg.channel, msg)
    end
end

local function flush(t)
    -- hb == 0: loop/tick never ran (a one-shot script), so nothing would send a held change later
    if pending and (critPending or hb == 0 or lastSend == nil or t - lastSend >= MIN_GAP_MS) then
        send(t)
    elseif hb > 0 and (lastSend == nil or t - lastSend >= HEARTBEAT_MS) then
        send(t)
    end
end

local function post(sev, title, detail, opts)
    local t = now()
    seq = seq + 1
    events[#events + 1] = { seq = seq, sev = sev, title = clean(title, TITLE_LEN), detail = clean(detail, DETAIL_LEN),
                            t = t, hud = not (type(opts) == "table" and opts.hud == false) }
    pruneEvents(t)
    pending = true
    if sev == "crit" then critPending = true end
    flush(t)
end

local function raise(key, sev, title, detail)
    if sev ~= "warn" and sev ~= "crit" then return end
    key, title, detail = clean(key, KEY_LEN), clean(title, TITLE_LEN), clean(detail, DETAIL_LEN)
    clearAt[key] = nil
    local c = conds[key]
    if not c then
        local n = 0
        for _ in pairs(conds) do n = n + 1 end
        if n >= MAX_CONDS then return end
        conds[key] = { sev = sev, title = title, detail = detail }
        pending = true
        if sev == "crit" then critPending = true end
    else
        if c.sev ~= sev or c.title ~= title then
            pending = true
            if sev == "crit" then critPending = true end
        end
        c.sev, c.title, c.detail = sev, title, detail -- detail-only changes wait for the heartbeat
    end
    flush(now())
end

local function clear(key)
    key = clean(key, KEY_LEN)
    if conds[key] and not clearAt[key] then clearAt[key] = now() end
end

local function tick()
    local t = now()
    hb = HEARTBEAT_MS / 1000
    for k, t0 in pairs(clearAt) do
        if t - t0 >= CLEAR_HOLD_MS then
            conds[k], clearAt[k] = nil, nil
            pending = true
        end
    end
    flush(t)
end

function notify.setup(name)
    pcall(function()
        src = clean(name, SRC_LEN)
        if src == "" then src = "unnamed" end
        cfg = notify.config()
    end)
end

function notify.deliver(fn)
    if type(fn) == "function" then deliverTo = fn end
end

function notify.info(title, detail, opts) pcall(post, "info", title, detail, opts) end
function notify.warn(title, detail, opts) pcall(post, "warn", title, detail, opts) end
function notify.crit(title, detail, opts) pcall(post, "crit", title, detail, opts) end
function notify.raise(key, severity, title, detail) pcall(raise, key, severity, title, detail) end
function notify.clear(key) pcall(clear, key) end
function notify.tick() pcall(tick) end

-- Ticks every second. It does not rely on the timer event alone: CC drops
-- events when a computer has 256 queued, and a lost timer would stop the
-- heartbeat for good. So any event arriving after the tick was due also ticks.
function notify.loop()
    local timer, due
    local function arm()
        timer = os.startTimer(1)
        due = now() + 1000
    end
    pcall(tick)
    arm()
    while true do
        local ev, id = os.pullEvent() -- Terminated propagates from here
        if (ev == "timer" and id == timer) or now() >= due then
            pcall(tick)
            arm()
        end
    end
end

return notify
