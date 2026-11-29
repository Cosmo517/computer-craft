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
    S.notify.tick() -- like loop: from now on the 1 s gap applies
    SIM.now = SIM.now + 1500
    S.notify.info("a")
    SIM.now = SIM.now + 500
    S.notify.warn("b")
    check("second change within 1 s is held", #S.sent == 2)
    SIM.now = SIM.now + 499
    S.notify.tick()
    check("still held at 999 ms", #S.sent == 2)
    SIM.now = SIM.now + 1
    S.notify.tick()
    check("sent at 1000 ms with both events", #S.sent == 3 and #S.last().events == 2)
    SIM.now = SIM.now + 100
    S.notify.crit("c")
    check("crit ignores the gap", #S.sent == 4 and S.last().events[3].sev == "crit")
    check("hb = 10 after tick", S.last().hb == 10)
    check("n counts up", S.last().n == 4)
end

-- D2a: before loop/tick every change is sent at once ----------------------------------------
do
    local S = SIM.newSender({ cfg = CFG })
    S.notify.setup("job")
    S.notify.warn("Step 1 failed")
    S.notify.warn("Step 2 failed")
    S.notify.info("done")
    check("D2a: one-shot script: three events in the same ms make three sends", #S.sent == 3
        and #S.last().events == 3 and S.last().events[3].title == "done")
    S.notify.raise("k", "warn", "One-shot condition")
    check("D2a: a raise before loop/tick is sent at once too", #S.sent == 4 and S.last().conds.k ~= nil)
    S.notify.clear("k")
    SIM.now = SIM.now + 60000
    check("D2b: without loop/tick a clear is never sent", #S.sent == 4)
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
    check("missing file: defaults, found = false, no problem", c.channel == 4210 and c.key == "" and c.found == false and c.problem == nil)
    c = cfgOf("{{{ garbage")
    check("B5: garbage file: defaults, found, problem reported", c.channel == 4210 and c.key == "" and c.found == true
        and c.problem and c.problem:find("braces", 1, true), c.problem)
    c = cfgOf("channel = 4300, key = [[secret]]")
    check("B5: braces forgotten: found, not a table", c.found and c.problem and c.problem:find("not a", 1, true) and c.channel == 4210)
    c = cfgOf('{ channel = 70000, key = 5 }')
    check("out of range channel and non-string key: defaults", c.channel == 4210 and c.key == "" and c.found == true)
    check("B5: both problems named", c.problem and c.problem:find("channel must be", 1, true) and c.problem:find("key must be", 1, true), c.problem)
    c = cfgOf("{ channel = [[4300]], Key = [[secret]] }")
    check("B5: string channel and misspelt Key reported", c.channel == 4210 and c.key == "" and c.problem
        and c.problem:find("channel must be", 1, true) and c.problem:find("unknown setting Key", 1, true), c.problem)
    c = cfgOf('{ channel = 12.5 }')
    check("fractional channel: default", c.channel == 4210)
    c = cfgOf('{ channel = -1 }')
    check("negative channel: default", c.channel == 4210)
    c = cfgOf('{ channel = 65534, key = "abc" }')
    check("valid config read, no problem", c.channel == 65534 and c.key == "abc" and c.found and c.problem == nil)
    c = cfgOf('{ channel = 4210, key = mykey }')
    check("A2: unquoted key is a problem, not 'no key'", c.key == "" and c.channel == 4210 and c.problem
        and c.problem:find("key must be text in quotes", 1, true), c.problem)
    c = cfgOf('{ channel = 4210, key=mykey }')
    check("A2: ... also without spaces", c.problem and c.problem:find("key must be text in quotes", 1, true), c.problem)
    c = cfgOf('{ channel = 4210 }')
    check("A2: no key at all is still fine", c.problem == nil and c.key == "")
    c = cfgOf('"just a string"')
    check("non-table file: defaults, problem", c.channel == 4210 and c.found and c.problem ~= nil)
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

    -- a tiny event queue for loop(): timers fire after their delay unless dropped
    local function eventSource(opt)
        local timers, nextId, pulls = {}, 0, 0
        local q = {}
        local src = {}
        function src.startTimer(d) nextId = nextId + 1; timers[#timers + 1] = { id = nextId, at = SIM.now + d * 1000 }; return nextId end
        function src.pullEvent()
            pulls = pulls + 1
            if pulls > opt.maxPulls then error("Terminated", 0) end
            if #q > 0 then return unpack(table.remove(q, 1)) end
            table.sort(timers, function(a, b) return a.at < b.at end)
            local t = table.remove(timers, 1)
            if not t then -- nothing pending: only other events (if any) can wake the loop
                if opt.other then SIM.now = SIM.now + opt.other; return "modem_message" end
                error("Terminated", 0)
            end
            if t.at > SIM.now then SIM.now = t.at end
            if opt.drop and opt.drop(t) then return src.pullEvent() end
            return "timer", t.id
        end
        function src.push(...) q[#q + 1] = { ... } end
        src.pulls = function() return pulls end
        return src
    end

    local E = eventSource({ maxPulls = 25 })
    local L = SIM.newSender({ cfg = CFG, sides = {}, startTimer = E.startTimer, pullEvent = E.pullEvent })
    L.notify.setup("t")
    local ok2, err = pcall(L.notify.loop)
    check("loop with no modem never returns; Terminated propagates", not ok2 and err == "Terminated" and E.pulls() == 26)

    local E2 = eventSource({ maxPulls = 21 })
    local L2 = SIM.newSender({ cfg = CFG, startTimer = E2.startTimer, pullEvent = E2.pullEvent })
    L2.notify.setup("t")
    local t0 = SIM.now
    pcall(L2.notify.loop)
    check("loop sends heartbeats with hb = 10", #L2.sent == 3 and L2.sent[3].msg.hb == 10
        and L2.sent[2].t - L2.sent[1].t == 10000 and L2.sent[1].t == t0)

    -- B2: the loop's timer event is lost (CC drops events past 256 queued); any later event recovers it
    local dropped = 0
    local E3 = eventSource({ maxPulls = 200, other = 500, drop = function() dropped = dropped + 1; return dropped == 3 end })
    local L3 = SIM.newSender({ cfg = CFG, startTimer = E3.startTimer, pullEvent = E3.pullEvent })
    L3.notify.setup("t")
    local t3 = SIM.now
    pcall(L3.notify.loop)
    check("B2: after a lost timer event, other events keep the heartbeat going",
        #L3.sent >= 8 and L3.sent[#L3.sent].t - t3 >= 70000, #L3.sent .. " sends over " .. (SIM.now - t3) .. " ms")
    local E4 = eventSource({ maxPulls = 400, other = 300 })
    local L4 = SIM.newSender({ cfg = CFG, startTimer = E4.startTimer, pullEvent = E4.pullEvent })
    L4.notify.setup("t")
    for _ = 1, 50 do E4.push("modem_message") end
    local t4 = SIM.now
    pcall(L4.notify.loop)
    local gaps = true
    for i = 2, #L4.sent do if L4.sent[i].t - L4.sent[i - 1].t < 10000 then gaps = false end end
    check("B2: a flood of other events does not make it send more than its heartbeat", gaps and #L4.sent >= 2)
end

-- deliver: snapshots go to a function instead of the modems --------------------------------------
do
    local S = SIM.newSender({ cid = 7, cfg = '{ channel = 4210, key = "k" }' })
    S.notify.setup("navhud")
    local got = {}
    S.notify.deliver(function(msg) got[#got + 1] = msg end)
    S.notify.warn("Save failed: nav.db", "disk full")
    check("deliver: the snapshot goes to the function", #got == 1 and got[1].src == "navhud" and got[1].cid == 7
        and got[1].key == "k" and got[1].events[1].title == "Save failed: nav.db")
    check("deliver: nothing sent on the modems", #S.sent == 0)
    S.notify.tick()
    SIM.now = SIM.now + 10000
    S.notify.tick()
    check("deliver: heartbeats too", #got >= 2 and got[#got].hb > 0 and #S.sent == 0)
    S.notify.deliver(function() error("boom") end)
    local ok = pcall(S.notify.crit, "x")
    check("deliver: an error in the function never escapes", ok)
    S.notify.deliver("not a function")
    S.notify.crit("y")
    check("deliver: a non-function is ignored", #S.sent == 0)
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
