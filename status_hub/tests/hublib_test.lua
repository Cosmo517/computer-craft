-- hublib_test.lua: every hub rule (status_hub/README.md), Active rules, title colour,
-- eviction, persistence, junk, goggle line selection. Fed with real notify.lua
-- snapshots (SIM.newSender) wherever a sender can produce the case.
dofile(package.path:match("^(.-)/%?%.lua") .. "/simlib.lua")
local H = require("hublib")
local check = SIM.check
local KEY = "k1"
local CFG = '{ channel = 4210, key = "k1" }'
local MIN = 60000

local function sender(name, cid)
    local S = SIM.newSender({ cid = cid or 1, cfg = CFG })
    S.notify.setup(name)
    return S
end
local function feed(h, S)
    local changed = false
    for _, m in ipairs(S.take()) do
        if H.ingest(h, m, SIM.now, KEY) then changed = true end
    end
    return changed
end
-- advance `secs` seconds; `running` senders tick (like notify.loop) and are fed each second
local function step(h, running, secs)
    for _ = 1, secs do
        SIM.now = SIM.now + 1000
        for _, S in ipairs(running) do S.notify.tick(); feed(h, S) end
        H.tick(h, SIM.now)
    end
end
local function gap() SIM.now = SIM.now + 1500 end
local function find(h, title, kind)
    local best
    for _, r in ipairs(h.state.records) do
        if r.title == title and (not kind or r.kind == kind) and (not best or r.id > best.id) then best = r end
    end
    return best
end
local function countTitle(h, title)
    local n = 0
    for _, r in ipairs(h.state.records) do if r.title == title then n = n + 1 end end
    return n
end
local function nrec(h) return #h.state.records end
local function nsrc(h) local n = 0 for _ in pairs(h.state.sources) do n = n + 1 end return n end
local function isActive(h, r) return H.isActive(h, r, SIM.now) end
local function deepEq(a, b)
    if type(a) ~= type(b) then return false end
    if type(a) ~= "table" then return a == b end
    for k, v in pairs(a) do if not deepEq(v, b[k]) then return false end end
    for k in pairs(b) do if a[k] == nil then return false end end
    return true
end
local function roundTrip(h)
    local text = textutils.serialise(H.export(h))
    return H.import(textutils.unserialise(text), SIM.now)
end

-- Duplicate snapshot ----------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("smelter", 5)
    S.notify.warn("Jam cleared: furnace")
    local m = S.last()
    check("first snapshot accepted", H.ingest(h, m, SIM.now, KEY) == true and nrec(h) == 1)
    local ch, why = H.ingest(h, SIM.copy(m), SIM.now, KEY)
    check("duplicate n ignored", ch == false and why == "duplicate" and nrec(h) == 1 and h.state.records[1].count == 1)
    gap(); S.notify.info("x"); local m2 = S.last()
    H.ingest(h, m2, SIM.now, KEY)
    local m1 = SIM.copy(m); m1.events = { { seq = 99, sev = "crit", title = "late", age = 0 } }
    check("older n for the same boot ignored", select(2, H.ingest(h, m1, SIM.now, KEY)) == "duplicate" and not find(h, "late"))
end

-- Events: seq ---------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("wool", 2)
    S.notify.warn("A"); feed(h, S)
    gap(); S.notify.warn("B"); local m = S.last()
    check("snapshot repeats the buffer", #m.events == 2)
    feed(h, S)
    check("only seq > last is accepted", nrec(h) == 2 and find(h, "A").count == 1 and find(h, "B").count == 1)
end

-- Repeated event ---------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("smelter", 3)
    S.notify.crit("Smelter error, restarting", "attempt 1"); feed(h, S)
    gap(); S.notify.crit("Smelter error, restarting", "attempt 2"); feed(h, S)
    local r = find(h, "Smelter error, restarting")
    check("repeat merges: one record, count 2, detail updated", nrec(h) == 1 and r.count == 2 and r.detail == "attempt 2")
    H.ack(h, r.id, SIM.now)
    check("acked crit event leaves Active", not isActive(h, r))
    gap(); S.notify.crit("Smelter error, restarting", "attempt 3"); feed(h, S)
    check("repeated crit removes the ack (crash loop returns to Active)", r.count == 3 and not r.acked and isActive(h, r))
    H.ack(h, r.id, SIM.now)
    SIM.now = SIM.now + 3 * MIN
    S.notify.crit("Smelter error, restarting"); feed(h, S)
    check("acked and last seen over 2 min ago: new record", countTitle(h, "Smelter error, restarting") == 2)

    S.notify.info("Steve joined"); feed(h, S)
    SIM.now = SIM.now + MIN
    S.notify.info("Steve joined"); feed(h, S)
    check("info repeat within 2 min merges", find(h, "Steve joined").count == 2)
    SIM.now = SIM.now + 3 * MIN
    S.notify.info("Steve joined"); feed(h, S)
    check("info repeat after 2 min: new record", countTitle(h, "Steve joined") == 2)

    gap(); S.notify.warn("Unknown fuel"); feed(h, S)
    SIM.now = SIM.now + 30 * MIN
    S.notify.warn("Unknown fuel"); feed(h, S)
    check("unacked warn still Active after 30 min: merges", countTitle(h, "Unknown fuel") == 1 and find(h, "Unknown fuel").count == 2)
    gap(); S.notify.crit("Unknown fuel"); feed(h, S)
    check("different severity: separate record", countTitle(h, "Unknown fuel") == 2)

    local h2 = H.new(SIM.now)
    local S2 = sender("smelter", 4)
    S2.notify.tick(); S2.notify.raise("fuel", "crit", "Out of fuel"); feed(h2, S2)
    gap(); S2.notify.crit("Out of fuel"); feed(h2, S2)
    check("event never merges into a condition with the same title",
        countTitle(h2, "Out of fuel") == 2 and find(h2, "Out of fuel", "cond").count == 1 and find(h2, "Out of fuel", "event"))
end

-- Order time (heartbeats do not change it) ------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("wool", 2)
    S.notify.tick(); gap()
    S.notify.raise("shears", "warn", "Shears low"); feed(h, S)
    local c = find(h, "Shears low")
    local t0 = c.order
    step(h, { S }, 30)
    check("heartbeat does not change order time", c.order == t0 and c.last > t0)
    gap(); S.notify.warn("Wool save failed"); feed(h, S)
    local a = H.activeList(h, SIM.now)
    check("newer event sorts before an older standing condition", a[1].title == "Wool save failed" and a[2] == c)
    local hl = H.hudLines(h, SIM.now)
    check("goggle lines use the same order", hl.lines[1].text == "#" .. a[1].id .. " wool: Wool save failed"
        and hl.lines[2].text == "#" .. c.id .. " wool: Shears low" and hl.lines[2].id == c.id, hl.lines[1].text)
end

-- Condition reopen and ack ----------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("smelter", 1)
    S.notify.tick(); gap()
    S.notify.raise("output", "warn", "Output chest low"); feed(h, S)
    local r = find(h, "Output chest low")
    H.ack(h, r.id, SIM.now)
    check("acked condition stays Active", H.isAcked(r) and isActive(h, r))
    S.notify.clear("output")
    step(h, { S }, 9)
    check("not cleared during the sender's 10 s hold", not r.cleared)
    step(h, { S }, 2)
    check("condition absent, hb > 0, same boot: cleared", r.cleared ~= nil and not isActive(h, r))
    local row = H.formatRow(h, r, SIM.now, 79, 0)
    check("history row says resolved after", row:find("resolved after 10s", 1, true) ~= nil, row)
    step(h, { S }, 30)
    S.notify.raise("output", "warn", "Output chest low"); feed(h, S)
    check("re-raised within 2 min: same record reopened, ack kept", nrec(h) == 1 and not r.cleared and H.isAcked(r) and r.count == 2)
    S.notify.raise("output", "crit", "Output chest full"); feed(h, S)
    check("escalation above the acked severity removes the ack", not H.isAcked(r) and r.order == SIM.now)
    H.ack(h, r.id, SIM.now)
    gap(); S.notify.raise("output", "warn", "Output chest low"); feed(h, S)
    check("de-escalation stays acked (acked at crit)", H.isAcked(r) and r.ackSev == "crit")
    S.notify.clear("output")
    step(h, { S }, 12)
    step(h, { S }, 125)
    S.notify.raise("output", "warn", "Output chest low"); feed(h, S)
    local r2 = find(h, "Output chest low")
    check("re-raised after 2 min: new, unacked record", nrec(h) == 2 and r2.id ~= r.id and not H.isAcked(r2))
end

-- Newer boot: 90 s grace; smelter restart reuses the record ------------------------------------------
do
    local h = H.new(SIM.now)
    local S1 = sender("smelter", 9)
    S1.notify.tick()
    S1.notify.raise("waiting", "warn", "Furnaces waiting for fuel")
    S1.notify.raise("fuel", "crit", "Out of fuel"); step(h, { S1 }, 5)
    local w, f = find(h, "Furnaces waiting for fuel"), find(h, "Out of fuel")
    SIM.now = SIM.now + 5000
    local S2 = sender("smelter", 9) -- restarted program: new boot
    S2.notify.tick(); feed(h, S2)
    step(h, { S2 }, 80)
    check("newer boot within 90 s: old conditions kept", not w.cleared and not f.cleared)
    S2.notify.raise("fuel", "crit", "Out of fuel"); feed(h, S2)
    step(h, { S2 }, 12)
    check("re-raised by the new boot: same record, no second record", not f.cleared and countTitle(h, "Out of fuel") == 1 and f.count == 1)
    check("waiting cleared once the new boot reported for 90 s", w.cleared ~= nil)
    step(h, { S2 }, 60)
    check("re-raised condition belongs to the new boot", not f.cleared)
end

-- hb = 0 snapshots never clear; failed restart raises offline --------------------------------------------
do
    local h = H.new(SIM.now)
    local S1 = sender("smelter", 11)
    S1.notify.tick()
    S1.notify.raise("fuel", "crit", "Out of fuel"); step(h, { S1 }, 3)
    local f = find(h, "Out of fuel")
    SIM.now = SIM.now + 5000
    local S2 = sender("smelter", 11) -- failed restart: one crit event, never loops
    S2.notify.crit("Smelter failed to start"); feed(h, S2)
    check("hb = 0 snapshot delivers events", find(h, "Smelter failed to start") ~= nil)
    step(h, {}, 44)
    check("hb = 0 snapshot never clears conditions", not f.cleared)
    check("source still monitored after hb = 0 snapshot", h.state.sources["11:smelter"].monitored == true)
    step(h, {}, 2)
    local off = find(h, "offline")
    check("failed restart: offline raised after 45 s", off and off.sev == "warn" and off.kind == "cond" and isActive(h, off))
    check("old condition still in place and stale", not f.cleared and H.isStale(h, f))
    step(h, {}, 200)
    check("still not cleared much later", not f.cleared)

    local h2 = H.new(SIM.now)
    local T = sender("hubsend", 12)
    T.notify.warn("Test", "Hello"); feed(h2, T)
    step(h2, {}, 100)
    check("hb = 0 only source is not monitored: never offline", not find(h2, "offline")
        and H.sourceState(h2, "12:hubsend") == "not monitored")
    local m = T.last(); m = SIM.copy(m); m.n = 50; m.conds = { x = { sev = "warn", title = "Added by hb0" } }
    H.ingest(h2, m, SIM.now, KEY)
    check("hb = 0 snapshot may add conditions", find(h2, "Added by hb0") and not find(h2, "Added by hb0").cleared)
end

-- Source silent -----------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("wool", 21)
    S.notify.tick(); S.notify.raise("storage", "crit", "Wool storage full"); feed(h, S)
    local st = find(h, "Wool storage full")
    step(h, { S }, 20)
    step(h, {}, 44)
    check("no offline at 44 s", not find(h, "offline"))
    step(h, {}, 1)
    local off = find(h, "offline")
    check("offline at 45 s after the last message", off ~= nil and H.sourceState(h, "21:wool") == "offline")
    check("other conditions stay, marked stale", not st.cleared and H.isStale(h, st))
    check("offline itself is not stale", not H.isStale(h, off))
    S.notify.tick(); feed(h, S)
    check("any snapshot clears offline", off.cleared ~= nil and not H.isStale(h, st) and H.sourceState(h, "21:wool") == "online")
    step(h, {}, 50)
    check("silent again within 2 min: offline record reopened", find(h, "offline") == off and not off.cleared and off.count == 2)
end

-- Hub restart -----------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("smelter", 31)
    local P = sender("players", 32)
    S.notify.tick(); P.notify.tick()
    S.notify.raise("fuel", "crit", "Out of fuel")
    S.notify.warn("Jam cleared: x")
    step(h, { S, P }, 3)
    local f, j = find(h, "Out of fuel"), find(h, "Jam cleared: x")
    H.ack(h, f.id, SIM.now); H.ack(h, j.id, SIM.now)
    local saved = textutils.serialise(H.export(h))
    -- hub is down for 5 minutes; both senders keep running; one event happens meanwhile
    for _ = 1, 300 do SIM.now = SIM.now + 1000; S.notify.tick(); P.notify.tick() end
    S.notify.warn("Furnaces disconnected"); S.take(); P.take()
    local h2 = H.import(textutils.unserialise(saved), SIM.now)
    check("restored", h2 ~= nil and nrec(h2) == 2)
    local f2, j2 = find(h2, "Out of fuel"), find(h2, "Jam cleared: x")
    check("acks restored", H.isAcked(f2) and j2.acked)
    check("conditions stale until the source reports", H.isStale(h2, f2))
    check("no sources heard yet after restart: not green", H.summary(h2, SIM.now).color == "crit")
    step(h2, {}, 44)
    check("45 s offline timer starts at hub boot", not find(h2, "offline"))
    S.notify.tick(); P.notify.tick(); feed(h2, S); feed(h2, P)
    check("not stale once reported", not H.isStale(h2, f2))
    check("event sent while the hub was down arrives once", countTitle(h2, "Furnaces disconnected") == 1)
    step(h2, { S, P }, 30)
    check("no duplicates from the re-sent buffer", nrec(h2) == 3 and j2.count == 1 and find(h2, "Furnaces disconnected").count == 1)
    check("no offline for senders still running", not find(h2, "offline") and not find(h2, "offline"))

    local h3 = H.import(textutils.unserialise(saved), SIM.now)
    step(h3, {}, 45)
    check("source that never reports after restart goes offline at 45 s", find(h3, "offline") ~= nil)
end

-- Flood -----------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("spam", 41)
    for i = 1, 40 do
        SIM.now = SIM.now + 1100
        S.notify.warn("Event " .. i); feed(h, S)
    end
    check("over 30 new event records per minute dropped", nrec(h) == 30, nrec(h))
    gap(); S.notify.raise("c", "warn", "Cond during flood"); feed(h, S)
    check("conditions not limited by the flood rule", find(h, "Cond during flood") ~= nil)
    SIM.now = SIM.now + 30000
    S.notify.warn("After flood"); feed(h, S)
    check("accepted again a minute later", find(h, "After flood") ~= nil)
    gap(); S.notify.warn("Event 1"); feed(h, S)
    check("repeats still merge while flooded", find(h, "Event 1").count == 2)
end

-- 21st source --------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    for i = 1, 20 do local S = sender("s" .. i, 100 + i); S.notify.info("hi"); feed(h, S) end
    check("20 sources known", nsrc(h) == 20)
    local X = sender("extra", 200)
    X.notify.warn("from 21st"); feed(h, X)
    check("21st source ignored", nsrc(h) == 20 and not find(h, "from 21st") and h.full)
    local sum = H.summary(h, SIM.now)
    check("header: SOURCES FULL, not green", sum.full and sum.color == "none" and sum.text == "SOURCES FULL")
    H.forget(h, "101:s1", SIM.now)
    check("forgetting one clears the flag", not h.full and nsrc(h) == 19)
    gap(); X.notify.warn("from 21st again"); feed(h, X)
    check("then the new source is accepted", nsrc(h) == 20 and find(h, "from 21st again") ~= nil)
end

-- 11th condition ----------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local conds = {}
    for i, k in ipairs({ "a", "b", "c", "d", "e", "f", "g", "h", "i", "j", "k" }) do
        conds[k] = { sev = "warn", title = "Cond " .. k, detail = "" }
    end
    H.ingest(h, { p = "basehub", v = 1, kind = "snap", key = KEY, src = "many", cid = 50, boot = 1, n = 1, hb = 10,
        conds = conds, events = {} }, SIM.now, KEY)
    check("11th condition from a source ignored", nrec(h) == 10 and not find(h, "Cond k"))
end

-- Active rules ------------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("x", 60)
    S.notify.crit("Crit event"); feed(h, S)
    gap(); S.notify.warn("Warn event"); feed(h, S)
    gap(); S.notify.info("Info event"); feed(h, S)
    local c, w, i = find(h, "Crit event"), find(h, "Warn event"), find(h, "Info event")
    check("info is never Active", not isActive(h, i))
    SIM.now = SIM.now + 59 * MIN
    check("unacked warn event Active at 59 min", isActive(h, w))
    SIM.now = SIM.now + 1 * MIN
    check("unacked warn event not Active at 60 min", not isActive(h, w))
    SIM.now = SIM.now + 60 * MIN
    check("unacked crit event still Active after 2 h (no expiry)", isActive(h, c))
    H.ack(h, c.id, SIM.now)
    check("acked event not Active", not isActive(h, c))
    check("ack of an inactive record does nothing", H.ack(h, w.id, SIM.now) == false)
end

-- Active view order ---------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("x", 61)
    S.notify.crit("C old"); feed(h, S)
    gap(); S.notify.warn("W new"); feed(h, S)
    gap(); S.notify.crit("C acked"); feed(h, S)
    H.ack(h, find(h, "C acked").id, SIM.now)
    S.notify.tick(); gap(); S.notify.raise("k", "warn", "W cond acked"); feed(h, S)
    H.ack(h, find(h, "W cond acked").id, SIM.now)
    gap(); S.notify.crit("C new"); feed(h, S)
    local a = H.activeList(h, SIM.now)
    local titles = {}
    for n, r in ipairs(a) do titles[n] = r.title end
    check("Active: unacked first, then severity, then newest",
        table.concat(titles, ",") == "C new,C old,W new,W cond acked", table.concat(titles, ","))
    local hist = H.historyList(h)
    check("History: newest first", hist[1].title == "C new" and hist[#hist].title == "C old")
end

-- Title colour --------------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local s = H.summary(h, SIM.now)
    check("new hub: grey 'No sources heard'", s.color == "none" and s.text == "No sources heard")
    local S = sender("x", 70)
    S.notify.info("hello"); feed(h, S)
    s = H.summary(h, SIM.now)
    check("heard a source, nothing Active: green 'All clear'", s.color == "clear" and s.text == "All clear")
    local h2 = roundTrip(h)
    check("restarted hub, nothing heard yet: grey", H.summary(h2, SIM.now).color == "none")
    S.notify.tick(); gap(); S.notify.raise("w", "warn", "W"); feed(h, S)
    check("Active warn: orange", H.summary(h, SIM.now).color == "warn")
    H.ackAll(h, SIM.now)
    check("acked Active warn: still orange", H.summary(h, SIM.now).color == "warn")
    S.notify.raise("c", "crit", "C"); feed(h, S)
    H.ackAll(h, SIM.now)
    s = H.summary(h, SIM.now)
    check("acked Active crit: red", s.color == "crit" and s.crit == 1 and s.warn == 1)
    check("counts are Active records", s.known == 1 and s.online == 1)
end

-- Eviction --------------------------------------------------------------------------------------------------------------
do
    local saved = H.T.MAX_RECORDS
    H.T.MAX_RECORDS = 10
    local h = H.new(SIM.now)
    local seq = 0
    local function ev(src, sev, title)
        seq = seq + 1
        SIM.now = SIM.now + 3000
        H.ingest(h, { p = "basehub", v = 1, kind = "snap", key = KEY, src = src, cid = 1, boot = 1, n = seq, hb = 0,
            conds = (src == "c") and { k = { sev = "crit", title = "Cond" } } or nil,
            events = title and { { seq = seq, sev = sev, title = title, age = 0 } } or {} }, SIM.now, KEY)
    end
    ev("c") -- one uncleared condition, oldest of all
    ev("e", "crit", "E1"); ev("e", "warn", "W1"); ev("e", "warn", "A1"); ev("e", "info", "I1"); ev("e", "info", "I2")
    ev("e", "crit", "E2"); ev("e", "warn", "W2"); ev("e", "warn", "A2"); ev("e", "info", "I3")
    H.ack(h, find(h, "A1").id, SIM.now); H.ack(h, find(h, "A2").id, SIM.now)
    check("eviction setup: 10 records", nrec(h) == 10)
    local order = {}
    for i = 3, 11 do
        local before = {}
        for _, r in ipairs(h.state.records) do before[r.title] = true end
        ev("e", "crit", "E" .. i)
        for t in pairs(before) do if not find(h, t) then order[#order + 1] = t end end
    end
    check("eviction order: inactive info, other inactive, Active warn, Active crit (oldest first)",
        table.concat(order, ",") == "I1,I2,I3,A1,A2,W1,W2,E1,E2", table.concat(order, ","))
    check("uncleared condition never evicted", find(h, "Cond") ~= nil and nrec(h) == 10)
    H.T.MAX_RECORDS = 2
    local h2 = H.new(SIM.now)
    H.ingest(h2, { p = "basehub", v = 1, kind = "snap", key = KEY, src = "c", cid = 1, boot = 1, n = 1, hb = 0,
        conds = { a = { sev = "warn", title = "A" }, b = { sev = "warn", title = "B" }, c = { sev = "warn", title = "C" } } },
        SIM.now, KEY)
    check("only uncleared conditions: cap may be exceeded", nrec(h2) == 3)
    H.T.MAX_RECORDS = saved
end

-- Persistence -----------------------------------------------------------------------------------------------------------
do
    local t = {}
    check("shim rejects a table stored twice", not pcall(textutils.serialise, { a = t, b = t }))
    local h = H.new(SIM.now)
    local S = sender("smelter", 80)
    S.notify.tick(); S.notify.raise("fuel", "crit", "Out of fuel", "d"); S.notify.warn("Jam", "x")
    step(h, { S }, 2)
    H.ack(h, find(h, "Jam").id, SIM.now)
    local ok, text = pcall(textutils.serialise, H.export(h))
    check("export serialises (no repeated tables)", ok, text)
    local h2 = H.import(textutils.unserialise(text), SIM.now)
    local s1 = H.export(h)
    s1.nextId = s1.nextId + H.T.ID_GAP
    check("round trip keeps the state (nextId + ID_GAP)", h2 and deepEq(H.export(h2), s1))
    check("export is a copy", H.export(h).records[1] ~= h.state.records[1])
    local bad = { nil, "x", 5, {}, { v = 2, nextId = 1, records = {}, sources = {} },
        { v = 1, nextId = 1, records = { { id = "x" } }, sources = {} },
        { v = 1, nextId = 1, records = {}, sources = { ["1:a"] = { src = 1 } } },
        { v = 1, nextId = "1", records = {}, sources = {} } }
    local allNil = true
    for i = 1, 8 do if H.import(bad[i], SIM.now) ~= nil then allNil = false end end
    check("junk saved state is refused", allNil)
    local s2 = H.export(h); s2.nextId = 1
    local h3 = H.import(s2, SIM.now)
    check("nextId repaired from records", h3.state.nextId > 2)
    local h4 = H.import(H.export(h), SIM.now)
    check("load adds ID_GAP to nextId (numbers never reused after a crash)", h4.state.nextId == h.state.nextId + 100)
    S.notify.crit("After restart"); feed(h4, S)
    check("a new record after a restart gets a number past the gap", find(h4, "After restart").id == h.state.nextId + 100)
end

-- Junk input ---------------------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("good", 90)
    S.notify.warn("ok"); feed(h, S)
    local before = textutils.serialise(H.export(h))
    local good = S.last()
    local function mut(f) local m = SIM.copy(good); m.n = 1000; f(m); return m end
    local deep = {}
    local cur = deep
    for _ = 1, 200 do cur.x = {}; cur = cur.x end
    local junk = {
        nil, 1, "string", true, function() end, {}, deep,
        mut(function(m) m.p = "other" end), mut(function(m) m.v = 2 end), mut(function(m) m.kind = "hud" end),
        mut(function(m) m.key = "wrong" end), mut(function(m) m.key = nil end), mut(function(m) m.src = 5 end),
        mut(function(m) m.src = "" end), mut(function(m) m.src = "\0\1" end), mut(function(m) m.cid = -1 end),
        mut(function(m) m.cid = 1.5 end), mut(function(m) m.cid = 0 / 0 end), mut(function(m) m.cid = math.huge end),
        mut(function(m) m.boot = "x" end), mut(function(m) m.n = nil end), mut(function(m) m.hb = "10" end),
    }
    local allOk = true
    for i = 1, #junk + 2 do
        local ok, ch = pcall(H.ingest, h, junk[i], SIM.now, KEY)
        if not ok or ch then allOk = false; print("junk " .. i .. " -> " .. tostring(ch)) end
    end
    pcall(H.tick, h, SIM.now)
    check("junk messages never crash and change nothing", allOk and textutils.serialise(H.export(h)) == before)
    local bigEvents = {}
    for i = 1, 1000 do bigEvents[i] = { seq = 1000 + i, sev = "warn", title = "Big " .. i } end
    local m = mut(function(x)
        x.events = { { seq = 500, sev = "info" }, { seq = 501, sev = "nope", title = "t" }, "str", 7,
            { seq = "x", sev = "warn", title = "t" }, { seq = 502, sev = "warn", title = { "tbl" } },
            { seq = 503, sev = "warn", title = string.rep("T", 500) .. "\n", detail = 42, age = -5, hud = "yes" } }
        x.conds = { [1] = { sev = "warn", title = "list cond" }, bad = "str", nosev = { title = "t" },
            infosev = { sev = "info", title = "t" }, notitle = { sev = "warn" },
            ok = { sev = "crit", title = "Okay\tcond\0", detail = string.rep("D", 999) },
            [string.rep("K", 100)] = { sev = "warn", title = "long key" } }
    end)
    local ok = pcall(H.ingest, h, m, SIM.now, KEY)
    local big = find(h, string.rep("T", 40))
    check("junk entries inside a valid message are skipped", ok and big ~= nil and nrec(h) == 4)
    check("strings truncated, control characters stripped", big and #big.title == 40 and big.detail == ""
        and find(h, "Okay cond ") ~= nil and #find(h, "Okay cond ").detail == 200)
    check("negative age treated as 0", big and big.order == SIM.now)
    check("long condition key truncated", find(h, "long key") and #find(h, "long key").key == 32)
    local m2 = mut(function(x) x.n = 2000; x.events = bigEvents end)
    ok = pcall(H.ingest, h, m2, SIM.now, KEY)
    check("huge event list: only the first 16 are looked at", ok and find(h, "Big 16") and not find(h, "Big 17"))
    local W = SIM.newSender({ cid = 91, cfg = '{ key = "other" }' }); W.notify.setup("w"); W.notify.crit("forged")
    local ch, why = H.ingest(h, W.last(), SIM.now, KEY)
    check("wrong key dropped", ch == false and why == "wrong key" and not find(h, "forged"))
end

-- Goggle line selection -------------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("smelter", 95)
    local N = sender("navhud", 96)
    S.notify.tick()
    S.notify.raise("fuel", "crit", "Out of fuel"); feed(h, S)
    gap(); S.notify.warn("Old warn"); feed(h, S)
    gap(); N.notify.warn("Intruder: Bob", nil, { hud = false }); feed(h, N)
    gap(); S.notify.info("Info only"); feed(h, S)
    gap(); S.notify.crit("Acked crit"); feed(h, S)
    H.ack(h, find(h, "Acked crit").id, SIM.now)
    gap(); S.notify.warn("Newest warn with a long title here!!"); feed(h, S)
    gap(); S.notify.crit("Newer crit"); feed(h, S)
    local hl = H.hudLines(h, SIM.now)
    local texts = {}
    for i, l in ipairs(hl.lines) do texts[i] = l.sev .. ":" .. (l.text:gsub("^#%d+ ", "")) end
    check("crit first, then newest; 3 lines; more counts the rest",
        #hl.lines == 3 and texts[1] == "crit:smelter: Newer crit" and texts[2] == "crit:smelter: Out of fuel"
        and texts[3]:find("^warn:smelter: Newest warn with a long") and hl.more == 1,
        string.format("%q", table.concat(texts, " | ") .. " more=" .. hl.more))
    check("lines clipped to 40 chars, #id included", #hl.lines[3].text == 40
        and hl.lines[3].text:sub(1, #("#" .. hl.lines[3].id .. " ")) == "#" .. hl.lines[3].id .. " ", hl.lines[3].text)
    check("each line carries its record id", hl.lines[2].id == find(h, "Out of fuel").id)
    H.ackAll(h, SIM.now)
    hl = H.hudLines(h, SIM.now)
    check("acked records leave the goggles", #hl.lines == 0 and hl.more == 0)
    local h2 = H.import(H.export(h), SIM.now)
    gap(); S.notify.raise("waiting", "warn", "Furnaces waiting"); feed(h, S)
    local saved = H.export(h)
    local h3 = H.import(saved, SIM.now)
    local l3 = H.hudLines(h3, SIM.now)
    check("stale records are still candidates", #l3.lines == 1 and H.isStale(h3, find(h3, "Furnaces waiting")))
    check("info and hud = false never shown", h2 and #H.hudLines(h2, SIM.now).lines == 0)
end

-- Forget ----------------------------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("wool", 97)
    S.notify.tick(); S.notify.raise("storage", "crit", "Wool storage full"); S.notify.crit("Wool farm crashed"); feed(h, S)
    check("forget", H.forget(h, "97:wool", SIM.now) and nsrc(h) == 0)
    check("forget clears its conditions and acks its events", find(h, "Wool storage full").cleared and find(h, "Wool farm crashed").acked)
    check("nothing Active after forget", #H.activeList(h, SIM.now) == 0)
    step(h, {}, 100)
    check("forgotten source does not go offline", not find(h, "offline"))
    S.notify.tick(); feed(h, S)
    check("returns when it sends again", nsrc(h) == 1 and not find(h, "Wool storage full").cleared)
end

-- Formatting ----------------------------------------------------------------------------------------------------------------------
do
    local h = H.new(SIM.now)
    local S = sender("smelter", 98)
    S.notify.crit("Out of fuel"); feed(h, S); gap(); S.notify.crit("Out of fuel"); feed(h, S); gap(); S.notify.crit("Out of fuel"); feed(h, S)
    local r = find(h, "Out of fuel")
    H.ack(h, r.id, SIM.now)
    local row, col = H.formatRow(h, r, SIM.now, 79, 0)
    check("row is exactly the list width", #row == 79, #row)
    check("row layout", row:match("^%d%d:%d%d CRIT smelter          Out of fuel%s+x3 ACK$") ~= nil, row)
    check("acked row is grey", col == "grey")
    check("clock with time zone offset", H.clock(0, 3600000) == "01:00" and H.clock(90061000, 0, true) == "01:01:01")
    check("durations", H.duration(5000) == "5s" and H.duration(12 * MIN) == "12m" and H.duration(65 * MIN) == "1h05m")
    local w = H.wrap("short " .. string.rep("x", 25) .. " end", 10)
    check("wrap splits long words", #w == 4 and w[1] == "short" and w[2] == string.rep("x", 10) and w[4] == "xxxxx end", table.concat(w, "|"))
    local d = H.recordDetail(h, r, SIM.now, 79, 0)
    check("detail lines", d[1][1] == "Source: smelter (computer 98)" and d[2][1]:find("CRIT", 1, true) and d[4][1] == "Out of fuel")
end

-- Playtest 1 rulings -------------------------------------------------------------------------------------
do -- D1: crit never flood-limited; info and warn have separate budgets
    local h = H.new(SIM.now)
    local S = sender("flood", 11)
    for i = 1, 32 do SIM.now = SIM.now + 1050; S.notify.info("Info " .. i); feed(h, S) end
    check("D1: 30 info records kept, 2 dropped", countTitle(h, "Info 31") == 0 and find(h, "Info 30") ~= nil)
    S.notify.crit("CRIT AFTER FLOOD"); feed(h, S)
    check("D1: a crit after 32 info within a minute is Active", find(h, "CRIT AFTER FLOOD") and isActive(h, find(h, "CRIT AFTER FLOOD")))
    S.notify.warn("Warn after info flood"); feed(h, S)
    check("D1: info does not use up the warn budget", find(h, "Warn after info flood") ~= nil)
    for i = 1, 35 do S.notify.crit("Crit " .. i); feed(h, S) end
    check("D1: 35 crits in one minute are all kept", find(h, "Crit 35") ~= nil and find(h, "Crit 1") ~= nil)
    for i = 1, 31 do SIM.now = SIM.now + 100; S.notify.warn("W " .. i); feed(h, S) end
    check("D1: warn has its own 30-per-minute budget", find(h, "W 29") ~= nil and not find(h, "W 31"))
end

do -- D3: header counts online/monitored
    local h = H.new(SIM.now)
    local T1 = sender("hubsend", 12); T1.notify.warn("Test"); feed(h, T1)
    local s = H.summary(h, SIM.now)
    check("D3: a hubsend-only source is not counted", s.online == 0 and s.monitored == 0 and s.known == 1)
    local L = sender("loop", 13); L.notify.tick(); feed(h, L)
    s = H.summary(h, SIM.now)
    check("D3: a looping source is counted", s.online == 1 and s.monitored == 1 and s.known == 2)
end

do -- D6b: a condition cleared by Forget never reopens
    local h = H.new(SIM.now)
    local S = sender("wool", 14)
    S.notify.tick(); gap()
    S.notify.raise("storage", "crit", "Wool storage full"); feed(h, S)
    local r = find(h, "Wool storage full")
    H.ack(h, r.id, SIM.now)
    H.forget(h, "14:wool", SIM.now)
    step(h, { S }, 11)
    local r2 = find(h, "Wool storage full")
    check("D6b: forgotten running source's condition returns as a new, unacked record",
        r2 and r2.id ~= r.id and not r2.cleared and not H.isAcked(r2) and r.cleared and r.forgotten)
    local hl = H.hudLines(h, SIM.now)
    check("D6b: ... and is back in the goggles", hl.lines[1] and hl.lines[1].text == "#" .. r2.id .. " wool: Wool storage full")
    local h2 = roundTrip(h)
    check("D6b: forgotten flag survives a restart", find(h2, "Wool storage full", "cond") and h2.state.records[1].forgotten == true)
end

do -- D10a: stale rows keep their colour unless acked, and end in STALE / ACK STALE
    local h = H.new(SIM.now)
    local S = sender("smelter", 15)
    S.notify.tick(); S.notify.raise("fuel", "crit", "Out of fuel")
    gap(); S.notify.raise("output", "warn", "Output chest low"); step(h, { S }, 2)
    H.ack(h, find(h, "Output chest low").id, SIM.now)
    local h2 = roundTrip(h) -- restarted hub: conditions stale until the source reports
    local row, col = H.formatRow(h2, find(h2, "Out of fuel"), SIM.now, 79, 0)
    check("D10a: stale unacked crit stays red", col == "crit" and row:match(" STALE$") ~= nil, row)
    row, col = H.formatRow(h2, find(h2, "Output chest low"), SIM.now, 79, 0)
    check("D10a: stale acked row is grey and ends ACK STALE", col == "grey" and row:match(" ACK STALE$") ~= nil, row)
end

do -- B9: saved records with wrong field types are refused
    local h = H.new(SIM.now)
    local S = sender("x", 16); S.notify.crit("A", "d"); feed(h, S)
    local function with(f) local st = H.export(h); f(st.records[1]); return H.import(st, SIM.now) end
    check("B9: detail = {} refused", with(function(r) r.detail = {} end) == nil)
    check("B9: cleared = 'x' refused", with(function(r) r.cleared = "x" end) == nil)
    check("B9: acked = 1 refused", with(function(r) r.acked = 1 end) == nil)
    check("B9: ackSev = 'big' refused", with(function(r) r.ackSev = "big" end) == nil)
    check("B9: a good state still loads", with(function() end) ~= nil)
end

do -- D9a helper: sender description for the wrong-key line
    local c, s = H.describeSender({ cid = 12, src = "smel\nter" })
    local c2, s2 = H.describeSender({ cid = -1, src = {} })
    check("D9a: cid and src sanitised, ? when invalid", c == "12" and s == "smel ter" and c2 == "?" and s2 == "?")
end

SIM.done()
