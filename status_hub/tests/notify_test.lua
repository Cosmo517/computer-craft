-- notify_test.lua: unit tests for libs/notify.lua (fake peripheral, redstone, fs, shell, os.epoch).
dofile(package.path:match("^(.-)/%?%.lua") .. "/simlib.lua")
local check = SIM.check
local CFG = '{ channel = 4300, key = "k1" }'

local function count(t) local n = 0 for _ in pairs(t) do n = n + 1 end return n end

-- basic send -------------------------------------------------------------------------
do
    local S = SIM.newSender({ cid = 7, cfg = CFG })
    S.notify.setup("smelter")
    S.notify.warn("Jam cleared: x", "detail here")
    check("one-shot event is sent at once", #S.sent == 1)
    local r, m = S.sent[1], S.sent[1].msg
    check("sent on configured channel, reply = channel", r.ch == 4300 and r.reply == 4300, r.ch)
    check("message tag, version, kind, key", m.p == "basehub" and m.v == 1 and m.kind == "snap" and m.key == "k1")
    check("src, cid, boot, n", m.src == "smelter" and m.cid == 7 and m.boot == SIM.now and m.n == 1)
    check("hb = 0 before loop/tick", m.hb == 0)
    check("event fields", #m.events == 1 and m.events[1].seq == 1 and m.events[1].sev == "warn"
        and m.events[1].title == "Jam cleared: x" and m.events[1].detail == "detail here"
        and m.events[1].age == 0 and m.events[1].hud == true)
    check("conds empty table", type(m.conds) == "table" and count(m.conds) == 0)
    check("never prints", S.printed == 0)
end

-- send gap and crit ---------------------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup("t")
    S.notify.info("a")
    SIM.now = SIM.now + 500
    S.notify.warn("b")
    check("second change within 1 s is held", #S.sent == 1)
    SIM.now = SIM.now + 499
    S.notify.tick()
    check("still held at 999 ms", #S.sent == 1)
    SIM.now = SIM.now + 1
    S.notify.tick()
    check("sent at 1000 ms with both events", #S.sent == 2 and #S.last().events == 2)
    SIM.now = SIM.now + 100
    S.notify.crit("c")
    check("crit ignores the gap", #S.sent == 3 and S.last().events[3].sev == "crit")
    check("hb = 10 after tick", S.last().hb == 10)
    check("n counts up", S.last().n == 3)
end

-- heartbeat --------------------------------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup("t")
    for _ = 1, 31 do S.notify.tick(); SIM.now = SIM.now + 1000 end
    check("heartbeat every 10 s (4 sends in 31 ticks)", #S.sent == 4, #S.sent)
    S.notify.raise("k", "warn", "Low", "d1")
    check("new condition sent at once", #S.sent == 5 and S.last().conds.k.title == "Low")
    SIM.now = SIM.now + 2000
    S.notify.raise("k", "warn", "Low", "d2")
    check("detail-only change waits for the heartbeat", #S.sent == 5)
    for _ = 1, 8 do SIM.now = SIM.now + 1000; S.notify.tick() end
    check("heartbeat carries new detail", #S.sent == 6 and S.last().conds.k.detail == "d2")
    SIM.now = SIM.now + 2000
    S.notify.raise("k", "warn", "Lower", "d2")
    check("title change sent at once", #S.sent == 7 and S.last().conds.k.title == "Lower")
    SIM.now = SIM.now + 2000
    S.notify.raise("k", "crit", "Lower", "d2")
    check("severity change sent at once", #S.sent == 8 and S.last().conds.k.sev == "crit")
end

-- clear hold -----------------------------------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup("t")
    S.notify.tick()
    S.notify.raise("fuel", "crit", "Out of fuel")
    local n = #S.sent
    S.notify.clear("fuel")
    check("clear does not send at once", #S.sent == n)
    for _ = 1, 9 do SIM.now = SIM.now + 1000; S.notify.tick() end
    SIM.now = SIM.now + 900; S.notify.tick()
    check("condition still in snapshots during the 10 s hold", S.last().conds.fuel ~= nil)
    SIM.now = SIM.now + 100; S.notify.tick()
    check("removed and sent at once after 10 s", S.last().conds.fuel == nil and #S.sent == n + 1, #S.sent - n)
    S.notify.raise("fuel", "crit", "Out of fuel")
    S.notify.clear("fuel")
    SIM.now = SIM.now + 5000; S.notify.tick()
    S.notify.raise("fuel", "crit", "Out of fuel")
    SIM.now = SIM.now + 6000; S.notify.tick()
    SIM.now = SIM.now + 10000; S.notify.tick()
    check("raise cancels a pending clear", S.last().conds.fuel ~= nil)
end

-- conditions: limits and bad severity ---------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup("t")
    S.notify.raise("x", "info", "bad")
    S.notify.raise("y", "bogus", "bad")
    check("raise only accepts warn or crit", #S.sent == 0)
    for i = 1, 11 do SIM.now = SIM.now + 2000; S.notify.raise("c" .. i, "warn", "C" .. i) end
    check("an 11th condition key is ignored", count(S.last().conds) == 10 and S.last().conds.c11 == nil)
end

-- event buffer -------------------------------------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup("t")
    for i = 1, 10 do SIM.now = SIM.now + 1000; S.notify.info("e" .. i) end
    local ev = S.last().events
    check("keeps the last 8 events", #ev == 8 and ev[1].seq == 3 and ev[8].seq == 10, #ev)
    SIM.now = SIM.now + 10000
    S.notify.tick()
    check("age in seconds", S.last().events[8].age == 10 and S.last().events[1].age == 17, S.last().events[8].age)
    SIM.now = SIM.now + 600000
    S.notify.tick()
    check("events older than 10 min are dropped", #S.last().events == 0)
    SIM.now = SIM.now + 2000
    S.notify.warn("w", nil, { hud = false })
    check("opts.hud = false is sent", S.last().events[1].hud == false)
end

-- truncation and junk arguments ----------------------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup(string.rep("s", 30))
    S.notify.warn(string.rep("t", 100), string.rep("d", 300) .. "\n\tx")
    local m = S.last()
    check("src cut to 16", #m.src == 16)
    check("title cut to 40", #m.events[1].title == 40)
    check("detail cut to 200", #m.events[1].detail == 200)
    SIM.now = SIM.now + 2000
    S.notify.warn("a\nb\0c")
    check("control characters replaced", S.last().events[2].title == "a b c", S.last().events[2].title)
    SIM.now = SIM.now + 2000
    local ok = pcall(function()
        S.notify.warn(123, {}, "notatable")
        S.notify.crit(nil)
        S.notify.raise(nil, "warn", nil, nil)
        S.notify.clear(nil)
        S.notify.clear({})
        S.notify.setup(nil)
        S.notify.setup({})
        S.notify.tick()
    end)
    check("junk arguments never raise", ok)
    check("number title tostring-ed", S.sent[3] and S.sent[3].msg.events[3].title == "123")
    check("never prints", S.printed == 0)
end

-- no modem, throwing transmit, modem sides --------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG, sides = {} })
    S.notify.setup("t")
    local ok = pcall(function() S.notify.warn("x"); S.notify.raise("k", "crit", "y"); S.notify.tick() end)
    check("no modem: nothing sent, no error", ok and #S.sent == 0)
    S.sides.left = "modem"
    SIM.now = SIM.now + 10000
    S.notify.tick()
    check("modem attached later is used (checked at each send)", #S.sent == 1 and S.sent[1].side == "left"
        and #S.last().events == 1 and S.last().conds.k ~= nil)

    local S2 = SIM.newSender({ cfg = CFG })
    S2.notify.setup("t")
    S2.throw = true
    ok = pcall(function() S2.notify.crit("x"); S2.notify.tick() end)
    check("throwing transmit is swallowed", ok)

    local S3 = SIM.newSender({ cfg = CFG, sides = { left = "modem", right = "modem", top = "monitor" } })
    S3.notify.setup("t")
    S3.notify.warn("x")
    check("transmits on every side modem, not other peripherals", #S3.sent == 2)
end

-- config ----------------------------------------------------------------------------------------------
do
    local function cfgOf(text)
        local S = SIM.newSender({ cfg = text })
        return S.notify.config(), S
    end
    local c = cfgOf(nil)
    check("missing file: defaults, found = false", c.channel == 4210 and c.key == "" and c.found == false)
    c = cfgOf("{{{ garbage")
    check("garbage file: defaults", c.channel == 4210 and c.key == "" and c.found == false)
    c = cfgOf('{ channel = 70000, key = 5 }')
    check("out of range channel and non-string key: defaults", c.channel == 4210 and c.key == "" and c.found == true)
    c = cfgOf('{ channel = 12.5 }')
    check("fractional channel: default", c.channel == 4210)
    c = cfgOf('{ channel = -1 }')
    check("negative channel: default", c.channel == 4210)
    c = cfgOf('{ channel = 65534, key = "abc" }')
    check("valid config read", c.channel == 65534 and c.key == "abc" and c.found)
    c = cfgOf('"just a string"')
    check("non-table file: defaults", c.channel == 4210 and not c.found)
    local _, S = cfgOf(nil)
    S.fsData.files["sub/basehub.cfg"] = '{ channel = 99, key = "z" }'
    c = S.notify.config("sub")
    check("config(dir) reads that folder", c.channel == 99 and c.key == "z")
    local S2 = SIM.newSender({ cfg = '{ channel = 5, key = "r" }', shell = false })
    c = S2.notify.config()
    check("no shell: falls back to the root folder", c.channel == 5 and c.key == "r")
    S2.fsData.files["basehub.cfg"] = nil
    S2.fsData.dirs["basehub.cfg"] = true
    c = S2.notify.config()
    check("a folder named basehub.cfg is ignored", c.channel == 4210 and not c.found)
    local S3 = SIM.newSender({ cfg = '{ key = "kk" }' })
    S3.notify.setup("t")
    S3.notify.warn("x")
    check("sender uses the key and default channel", S3.sent[1].ch == 4210 and S3.sent[1].msg.key == "kk")
end

-- never yields; loop --------------------------------------------------------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    local co = coroutine.create(function()
        S.notify.setup("t")
        S.notify.warn("a"); S.notify.raise("k", "warn", "b"); S.notify.clear("k"); S.notify.tick()
        return "done"
    end)
    local ok, r = coroutine.resume(co)
    check("API calls never yield", ok and r == "done" and coroutine.status(co) == "dead")

    local sleeps = 0
    local L = SIM.newSender({ cfg = CFG, sides = {}, sleep = function(s)
        sleeps = sleeps + 1
        SIM.now = SIM.now + s * 1000
        if sleeps >= 25 then error("Terminated", 0) end
    end })
    L.notify.setup("t")
    local ok2, err = pcall(L.notify.loop)
    check("loop with no modem never returns; Terminated propagates", not ok2 and err == "Terminated" and sleeps == 25)

    local L2
    L2 = SIM.newSender({ cfg = CFG, sleep = function(s)
        SIM.now = SIM.now + s * 1000
        if #L2.sent >= 3 then error("Terminated", 0) end
    end })
    L2.notify.setup("t")
    pcall(L2.notify.loop)
    check("loop sends heartbeats with hb = 10", #L2.sent == 3 and L2.sent[3].msg.hb == 10
        and L2.sent[3].t - L2.sent[2].t == 10000)
end

-- the stub include -----------------------------------------------------------------------------------------
do
    local savedPath, savedLoaded = package.path, package.loaded.notify
    package.path = "./nothing_here/?.lua"
    package.loaded.notify = nil
    local ok, notify = pcall(require, "notify")
    if not ok then
        notify = setmetatable({ loop = function() while true do sleep(3600) end end },
            { __index = function() return function() end end })
    end
    package.path, package.loaded.notify = savedPath, savedLoaded
    check("require fails without notify.lua", not ok)
    local ok2 = pcall(function()
        notify.setup("x"); notify.info("a"); notify.warn("b", "c", { hud = false }); notify.crit("d")
        notify.raise("k", "crit", "t"); notify.clear("k"); notify.tick()
    end)
    check("stub: every call is a no-op", ok2)
    check("stub: config returns nil", notify.config() == nil)
    local slept
    local oldSleep = sleep
    sleep = function(s) slept = s; error("Terminated", 0) end
    local ok3, e3 = pcall(notify.loop)
    sleep = oldSleep
    check("stub: loop sleeps instead of returning", not ok3 and e3 == "Terminated" and slept == 3600)
end

SIM.done()
