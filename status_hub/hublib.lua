-- version: 2
-- hublib.lua: pure logic of the base status hub (no peripherals, no clock:
-- every function that needs the time takes `now`, in epoch milliseconds).
-- Rules: as described in status_hub/README.md ("Using the monitor"). Runs inside
-- NavHUD (hubapp.lua); the record ids are the #numbers of !alerts and !ack.
local M = {}

-- Tunables -------------------------------------------------------------------
M.T = {
    OFFLINE_MS     = 45000,   -- monitored source silent this long -> "<src> offline"
    GRACE_MS       = 90000,   -- a new boot must report this long before it can clear old conditions
    MERGE_MS       = 120000,  -- repeat merge / condition reopen window
    WARN_ACTIVE_MS = 3600000, -- unacked warn events stay Active for 60 min
    FLOOD_PER_MIN  = 30,      -- new event records per source per minute
    MAX_RECORDS    = 150,
    MAX_SOURCES    = 20,
    MAX_CONDS      = 10,
    SRC_LEN = 16, KEY_LEN = 32, TITLE_LEN = 40, DETAIL_LEN = 200,
    MAX_EVENTS_IN  = 16,      -- events looked at per snapshot (senders send 8)
    MAX_AGE_S      = 600,
    HUD_LINES = 3, HUD_CHARS = 40, -- goggle panel lines, characters per line ("#id " included)
    ID_GAP         = 100,     -- added to nextId on load: covers records made after the last save
}
-------------------------------------------------------------------------------
local T = M.T
local RANK = { info = 1, warn = 2, crit = 3 }
local OFFLINE = "__offline"
M.OFFLINE_KEY = OFFLINE

local function clean(s, max)
    if type(s) ~= "string" then return nil end
    return (s:gsub("%c", " ")):sub(1, max)
end

local function isNum(v) return type(v) == "number" and v == v and v > -math.huge and v < math.huge end
local function isInt(v) return isNum(v) and v == math.floor(v) end

local function count(t)
    local n = 0
    for _ in pairs(t) do n = n + 1 end
    return n
end

-- Hub object ----------------------------------------------------------------
-- h.state is what gets saved (records, sources, counters). Everything else
-- on h only lives for this run of the hub.
local function wrap(state, now)
    return { state = state, bootAt = now, heard = {}, heardAt = {}, heardAny = false, full = false, flood = {} }
end

function M.new(now)
    return wrap({ v = 1, nextId = 1, records = {}, sources = {} }, now)
end

function M.findRecord(h, id)
    for _, r in ipairs(h.state.records) do
        if r.id == id then return r end
    end
end

function M.isAcked(rec)
    if rec.kind == "event" then return rec.acked == true end
    return rec.ackSev ~= nil and RANK[rec.sev] <= RANK[rec.ackSev]
end

function M.isActive(h, rec, now)
    if rec.kind == "cond" then return not rec.cleared end
    if rec.acked then return false end
    if rec.sev == "crit" then return true end
    if rec.sev == "warn" then return now - rec.last < T.WARN_ACTIVE_MS end
    return false
end

function M.isOffline(h, skey)
    local s = h.state.sources[skey]
    return s ~= nil and s.open[OFFLINE] ~= nil
end

function M.isStale(h, rec)
    if rec.kind ~= "cond" or rec.cleared then return false end
    if not h.heard[rec.skey] then return true end
    return rec.key ~= OFFLINE and M.isOffline(h, rec.skey)
end

-- Eviction --------------------------------------------------------------------
local function evictClass(h, rec, now)
    if rec.kind == "cond" and not rec.cleared then return nil end -- never evicted
    if rec.kind == "event" and rec.sev == "info" then return 1 end
    if not M.isActive(h, rec, now) then return 2 end
    if rec.sev == "warn" then return 3 end
    return 4
end

local function evict(h, now)
    local recs = h.state.records
    while #recs > T.MAX_RECORDS do
        local bi, bc
        for i, r in ipairs(recs) do
            local c = evictClass(h, r, now)
            if c and (not bc or c < bc or (c == bc and (r.order < recs[bi].order
                or (r.order == recs[bi].order and r.id < recs[bi].id)))) then
                bi, bc = i, c
            end
        end
        if not bi then return end -- only uncleared conditions left
        table.remove(recs, bi)
    end
end

local function addRecord(h, rec, now)
    rec.id = h.state.nextId
    h.state.nextId = h.state.nextId + 1
    table.insert(h.state.records, rec)
    evict(h, now)
    return rec
end

-- Conditions ------------------------------------------------------------------
local function openCond(h, s, skey, key, c, boot, now)
    local rec = s.open[key] and M.findRecord(h, s.open[key])
    if rec then
        local changed = rec.sev ~= c.sev or rec.title ~= c.title or rec.detail ~= c.detail
        if RANK[c.sev] > RANK[rec.sev] then rec.order = now end -- escalated
        rec.sev, rec.title, rec.detail, rec.last, rec.boot = c.sev, c.title, c.detail, now, boot
        return changed
    end
    local best
    for _, r in ipairs(h.state.records) do
        if r.kind == "cond" and r.skey == skey and r.key == key and r.cleared and not r.forgotten
            and now - r.cleared < T.MERGE_MS
            and (not best or r.cleared > best.cleared) then
            best = r
        end
    end
    if best then -- reopen, keeping its acked severity
        best.cleared = nil
        best.sev, best.title, best.detail, best.boot = c.sev, c.title, c.detail, boot
        best.order, best.raised, best.last = now, now, now
        best.count = best.count + 1
        s.open[key] = best.id
        return true
    end
    local rec2 = addRecord(h, { kind = "cond", skey = skey, src = s.src, cid = s.cid, key = key,
        sev = c.sev, title = c.title, detail = c.detail, boot = boot, first = now, last = now,
        order = now, raised = now, count = 1, hud = true }, now)
    s.open[key] = rec2.id
    return true
end

local function clearCond(h, s, key, now, forgotten)
    local rec = s.open[key] and M.findRecord(h, s.open[key])
    if rec then
        rec.cleared = now
        if forgotten then rec.forgotten = true end -- never reopened (Forget is not an ack)
    end
    s.open[key] = nil
end

local function openCount(s)
    local n = 0
    for k in pairs(s.open) do if k ~= OFFLINE then n = n + 1 end end
    return n
end

-- Events ------------------------------------------------------------------------
local function addEvent(h, s, skey, e, now)
    local t = now - e.age * 1000
    local best
    for _, r in ipairs(h.state.records) do
        if r.kind == "event" and r.skey == skey and r.sev == e.sev and r.title == e.title
            and (M.isActive(h, r, now) or now - r.last < T.MERGE_MS)
            and (not best or r.order > best.order or (r.order == best.order and r.id > best.id)) then
            best = r
        end
    end
    if best then
        best.count = best.count + 1
        best.detail = e.detail
        best.last = math.max(best.last, t)
        best.order = math.max(best.order, t)
        if e.sev ~= "info" then best.acked = false end
        return true
    end
    if e.sev ~= "crit" then -- crit is never flood-limited; info and warn have separate budgets
        local fkey = skey .. "|" .. e.sev
        local fl = h.flood[fkey] or {}
        h.flood[fkey] = fl
        while fl[1] and now - fl[1] >= 60000 do table.remove(fl, 1) end
        if #fl >= T.FLOOD_PER_MIN then return false end
        fl[#fl + 1] = now
    end
    addRecord(h, { kind = "event", skey = skey, src = s.src, cid = s.cid, sev = e.sev, title = e.title,
        detail = e.detail, first = t, last = t, order = t, raised = t, count = 1, acked = false,
        hud = e.hud }, now)
    return true
end

-- Message validation --------------------------------------------------------------
local function validEvents(list)
    local out = {}
    if type(list) ~= "table" then return out end
    for i = 1, T.MAX_EVENTS_IN do
        local e = list[i]
        if type(e) == "table" and isInt(e.seq) and RANK[e.sev] and type(e.title) == "string" then
            local age = isNum(e.age) and math.max(0, math.min(T.MAX_AGE_S, math.floor(e.age))) or 0
            out[#out + 1] = { seq = e.seq, sev = e.sev, title = clean(e.title, T.TITLE_LEN),
                detail = clean(e.detail, T.DETAIL_LEN) or "", age = age, hud = e.hud ~= false }
        end
    end
    table.sort(out, function(a, b) return a.seq < b.seq end)
    return out
end

local function validConds(tbl)
    local out, keys = {}, {}
    if type(tbl) ~= "table" then return out, keys end
    local n = 0
    for k, c in pairs(tbl) do
        n = n + 1
        if n > 64 then break end
        local key = clean(k, T.KEY_LEN)
        if key and key ~= "" and key ~= OFFLINE and type(c) == "table"
            and (c.sev == "warn" or c.sev == "crit") and type(c.title) == "string" and not out[key] then
            out[key] = { sev = c.sev, title = clean(c.title, T.TITLE_LEN), detail = clean(c.detail, T.DETAIL_LEN) or "" }
            keys[#keys + 1] = key
        end
    end
    table.sort(keys)
    return out, keys
end

-- Returns changed, reason. `changed` means records or sources changed
-- (worth saving); reason says why a message was dropped.
function M.ingest(h, msg, now, key)
    if type(msg) ~= "table" then return false, "not a table" end
    if msg.p ~= "basehub" or msg.v ~= 1 or msg.kind ~= "snap" then return false, "wrong tag" end
    if type(key) ~= "string" or msg.key ~= key then return false, "wrong key" end
    local src = clean(msg.src, T.SRC_LEN)
    src = src and src:match("^%s*(.-)%s*$")
    if not src or src == "" then return false, "bad src" end
    if not (isInt(msg.cid) and msg.cid >= 0) or not isNum(msg.boot) or not isNum(msg.n) or not isNum(msg.hb) then
        return false, "bad field"
    end
    local skey = msg.cid .. ":" .. src
    local st = h.state
    local s = st.sources[skey]
    local changed = false
    if not s then
        if count(st.sources) >= T.MAX_SOURCES then h.full = true; return false, "sources full" end
        s = { src = src, cid = msg.cid, boot = msg.boot, lastSeq = 0, bootFirst = now, lastHeard = now,
              monitored = false, open = {} }
        st.sources[skey] = s
        changed = true
    elseif s.boot ~= msg.boot then
        s.boot, s.n, s.lastSeq, s.bootFirst = msg.boot, nil, 0, now
        changed = true
    end
    if s.n and msg.n <= s.n then return changed, "duplicate" end
    s.n = msg.n
    s.lastHeard = now
    h.heard[skey], h.heardAt[skey], h.heardAny = true, now, true
    if msg.hb > 0 and not s.monitored then s.monitored = true; changed = true end
    if s.open[OFFLINE] then clearCond(h, s, OFFLINE, now); changed = true end

    for _, e in ipairs(validEvents(msg.events)) do
        if e.seq > s.lastSeq then
            s.lastSeq = e.seq
            addEvent(h, s, skey, e, now)
            changed = true
        end
    end

    local conds, keys = validConds(msg.conds)
    for _, k in ipairs(keys) do
        if s.open[k] or openCount(s) < T.MAX_CONDS then
            if openCond(h, s, skey, k, conds[k], msg.boot, now) then changed = true end
        end
    end
    if msg.hb > 0 then
        local gone = {}
        for k, id in pairs(s.open) do
            if k ~= OFFLINE and not conds[k] then
                local rec = M.findRecord(h, id)
                if not rec or rec.boot == msg.boot or now - s.bootFirst >= T.GRACE_MS then gone[#gone + 1] = k end
            end
        end
        for _, k in ipairs(gone) do clearCond(h, s, k, now); changed = true end
    end
    return changed
end

-- Called every second. Returns true if something changed.
function M.tick(h, now)
    local changed = false
    for skey, s in pairs(h.state.sources) do
        local heardAt = h.heardAt[skey] or h.bootAt
        if s.monitored and not s.open[OFFLINE] and now - heardAt >= T.OFFLINE_MS then
            openCond(h, s, skey, OFFLINE, { sev = "warn", title = "offline", -- the source is shown in front of it
                detail = "No message for " .. math.floor(T.OFFLINE_MS / 1000) .. " s" }, s.boot, now)
            changed = true
        end
    end
    return changed
end

-- Buttons -------------------------------------------------------------------------
function M.ack(h, id, now)
    local rec = M.findRecord(h, id)
    if not rec or not M.isActive(h, rec, now) or M.isAcked(rec) then return false end
    if rec.kind == "event" then rec.acked = true else rec.ackSev = rec.sev end
    return true
end

function M.ackAll(h, now)
    local changed = false
    for _, r in ipairs(h.state.records) do
        if M.ack(h, r.id, now) then changed = true end
    end
    return changed
end

function M.forget(h, skey, now)
    local s = h.state.sources[skey]
    if not s then return false end
    local keys = {}
    for k in pairs(s.open) do keys[#keys + 1] = k end
    for _, k in ipairs(keys) do clearCond(h, s, k, now, true) end
    for _, r in ipairs(h.state.records) do
        if r.kind == "event" and r.skey == skey then r.acked = true end
    end
    h.state.sources[skey] = nil
    h.heard[skey], h.heardAt[skey] = nil, nil
    h.flood[skey .. "|info"], h.flood[skey .. "|warn"] = nil, nil
    h.full = false
    return true
end

-- Views ----------------------------------------------------------------------------
function M.activeList(h, now)
    local out = {}
    for _, r in ipairs(h.state.records) do
        if M.isActive(h, r, now) then out[#out + 1] = r end
    end
    table.sort(out, function(a, b)
        local ua, ub = not M.isAcked(a), not M.isAcked(b)
        if ua ~= ub then return ua end
        if a.sev ~= b.sev then return RANK[a.sev] > RANK[b.sev] end
        if a.order ~= b.order then return a.order > b.order end
        return a.id > b.id
    end)
    return out
end

function M.historyList(h)
    local out = {}
    for _, r in ipairs(h.state.records) do out[#out + 1] = r end
    table.sort(out, function(a, b)
        if a.order ~= b.order then return a.order > b.order end
        return a.id > b.id
    end)
    return out
end

function M.sourceState(h, skey)
    local s = h.state.sources[skey]
    if not s.monitored then return "not monitored" end
    if s.open[OFFLINE] then return "offline" end
    if not h.heard[skey] then return "waiting" end
    return "online"
end

function M.sourceList(h, now)
    local out = {}
    for skey, s in pairs(h.state.sources) do
        local active = 0
        for _, r in ipairs(h.state.records) do
            if r.skey == skey and M.isActive(h, r, now) then active = active + 1 end
        end
        out[#out + 1] = { skey = skey, src = s.src, cid = s.cid, state = M.sourceState(h, skey),
                          lastHeard = s.lastHeard, active = active }
    end
    table.sort(out, function(a, b)
        if a.src ~= b.src then return a.src < b.src end
        return a.cid < b.cid
    end)
    return out
end

-- Header: counts and title bar state.
function M.summary(h, now)
    local crit, warn = 0, 0
    for _, r in ipairs(h.state.records) do
        if M.isActive(h, r, now) then
            if r.sev == "crit" then crit = crit + 1 elseif r.sev == "warn" then warn = warn + 1 end
        end
    end
    local known, monitored, online = 0, 0, 0 -- the header shows online/monitored
    for skey, s in pairs(h.state.sources) do
        known = known + 1
        if s.monitored then monitored = monitored + 1 end
        if M.sourceState(h, skey) == "online" then online = online + 1 end
    end
    local color, text
    if crit > 0 then color = "crit"
    elseif warn > 0 then color = "warn"
    elseif h.heardAny and not h.full then color, text = "clear", "All clear"
    else color, text = "none", h.full and "SOURCES FULL" or "No sources heard" end
    return { crit = crit, warn = warn, known = known, monitored = monitored, online = online, color = color, text = text, full = h.full }
end

-- Goggle lines: the unacknowledged warnings and critical alerts NavHUD shows,
-- each { id, sev, text = "#id src: title" }.
function M.hudLines(h, now)
    local cand = {}
    for _, r in ipairs(h.state.records) do
        if r.sev ~= "info" and r.hud ~= false and M.isActive(h, r, now) and not M.isAcked(r) then
            cand[#cand + 1] = r
        end
    end
    table.sort(cand, function(a, b)
        if a.sev ~= b.sev then return a.sev == "crit" end
        if a.order ~= b.order then return a.order > b.order end
        return a.id > b.id
    end)
    local lines = {}
    for i = 1, math.min(T.HUD_LINES, #cand) do
        local r = cand[i]
        lines[i] = { id = r.id, sev = r.sev, text = ("#" .. r.id .. " " .. r.src .. ": " .. r.title):sub(1, T.HUD_CHARS) }
    end
    return { lines = lines, more = math.max(0, #cand - T.HUD_LINES) }
end

-- Formatting (pure; offsetMs = local time minus UTC) ---------------------------------
function M.clock(ms, offsetMs, seconds)
    local s = math.floor((ms + (offsetMs or 0)) / 1000) % 86400
    if seconds then
        return string.format("%02d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
    end
    return string.format("%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60)
end

function M.duration(ms)
    local s = math.max(0, math.floor(ms / 1000))
    if s < 60 then return s .. "s" end
    if s < 3600 then return math.floor(s / 60) .. "m" end
    return string.format("%dh%02dm", math.floor(s / 3600), math.floor(s / 60) % 60)
end

local function pad(s, w)
    s = s:sub(1, w)
    return s .. string.rep(" ", w - #s)
end
M.pad = pad

local SEVTEXT = { info = "INFO", warn = "WARN", crit = "CRIT" }

-- One list row and its colour: "crit", "warn", "info" or "grey".
function M.formatRow(h, rec, now, width, offsetMs)
    local suffix = {}
    if rec.count > 1 then suffix[#suffix + 1] = "x" .. rec.count end
    if rec.cleared then suffix[#suffix + 1] = "resolved after " .. M.duration(rec.cleared - rec.raised)
    else
        if M.isAcked(rec) then suffix[#suffix + 1] = "ACK" end
        if M.isStale(h, rec) then suffix[#suffix + 1] = "STALE" end
    end
    local tail = table.concat(suffix, " ")
    local head = M.clock(rec.order, offsetMs) .. " " .. SEVTEXT[rec.sev] .. " " .. pad(rec.src, T.SRC_LEN) .. " "
    local room = width - #head - (#tail > 0 and #tail + 1 or 0)
    local title = rec.title ~= "" and rec.title or "(no title)"
    local text = head .. pad(title, math.max(0, room)) .. (#tail > 0 and " " .. tail or "")
    -- stale rows keep their colour unless acked: a grey unacked crit would look handled
    local grey = rec.cleared or M.isAcked(rec)
        or (rec.kind == "event" and rec.sev ~= "info" and not M.isActive(h, rec, now))
    return text:sub(1, width), grey and "grey" or rec.sev
end

function M.formatSource(h, e, width, offsetMs)
    local text = pad(e.src, T.SRC_LEN) .. " " .. pad("#" .. e.cid, 6) .. " " .. pad(e.state, 14)
        .. " last " .. M.clock(e.lastHeard, offsetMs) .. "   active " .. e.active
    local col = (e.state == "offline" and "warn") or (e.state == "online" and "white") or "grey"
    return text:sub(1, width), col
end

-- Word wrap that also splits words longer than the width.
function M.wrap(text, width)
    local lines = {}
    for para in (text .. "\n"):gmatch("(.-)\n") do
        local line = ""
        for word in para:gmatch("%S+") do
            while #word > width do
                if line ~= "" then lines[#lines + 1] = line; line = "" end
                lines[#lines + 1] = word:sub(1, width)
                word = word:sub(width + 1)
            end
            if line == "" then line = word
            elseif #line + 1 + #word <= width then line = line .. " " .. word
            else lines[#lines + 1] = line; line = word end
        end
        if line ~= "" then lines[#lines + 1] = line end
    end
    return lines
end

-- Detail panel lines: list of { text, colour }.
function M.recordDetail(h, rec, now, width, offsetMs)
    local state
    if rec.cleared then state = "resolved after " .. M.duration(rec.cleared - rec.raised)
    elseif M.isActive(h, rec, now) then state = "active" else state = "inactive" end
    if not rec.cleared and M.isAcked(rec) then state = state .. ", acked" end
    if M.isStale(h, rec) then state = state .. ", stale" end
    local kind = rec.kind == "cond" and "condition" or "event"
    local out = {
        { "Source: " .. rec.src .. " (computer " .. rec.cid .. ")", "white" },
        { "Severity: " .. SEVTEXT[rec.sev] .. "   " .. kind .. ", " .. state, rec.sev },
        { "First: " .. M.clock(rec.first, offsetMs, true) .. "   Last: " .. M.clock(rec.last, offsetMs, true)
            .. "   Count: " .. rec.count, "white" },
    }
    for _, l in ipairs(M.wrap(rec.title ~= "" and rec.title or "(no title)", width)) do out[#out + 1] = { l, "white" } end
    for _, l in ipairs(M.wrap(rec.detail or "", width)) do out[#out + 1] = { l, "info" } end
    return out
end

function M.sourceDetail(h, skey, now, width, offsetMs)
    local s = h.state.sources[skey]
    if not s then return {} end
    local recs, active = 0, 0
    for _, r in ipairs(h.state.records) do
        if r.skey == skey then
            recs = recs + 1
            if M.isActive(h, r, now) then active = active + 1 end
        end
    end
    return {
        { "Source: " .. s.src .. " (computer " .. s.cid .. ")", "white" },
        { "State: " .. M.sourceState(h, skey) .. "   Last heard: " .. M.clock(s.lastHeard, offsetMs, true), "white" },
        { "Active: " .. active .. "   Records: " .. recs .. "   Open conditions: " .. openCount(s), "white" },
        { "Forget removes this source until it sends again.", "info" },
    }
end

-- Persistence ------------------------------------------------------------------------
-- export returns a fresh table with no table stored twice (safe for textutils.serialise).
local function copy(v)
    if type(v) ~= "table" then return v end
    local t = {}
    for k, x in pairs(v) do t[k] = copy(x) end
    return t
end

function M.export(h) return copy(h.state) end

local function validRecord(r)
    return type(r) == "table" and isInt(r.id) and (r.kind == "event" or r.kind == "cond") and RANK[r.sev]
        and type(r.skey) == "string" and type(r.src) == "string" and isInt(r.cid) and type(r.title) == "string"
        and isNum(r.first) and isNum(r.last) and isNum(r.order) and isNum(r.raised) and isInt(r.count)
        and (r.kind == "event" or type(r.key) == "string")
        and type(r.detail) == "string"
        and (r.cleared == nil or isNum(r.cleared)) and (r.acked == nil or type(r.acked) == "boolean")
        and (r.ackSev == nil or RANK[r.ackSev] ~= nil) and (r.hud == nil or type(r.hud) == "boolean")
        and (r.boot == nil or isNum(r.boot)) and (r.forgotten == nil or type(r.forgotten) == "boolean")
end

-- cid and src of any message, sanitised for the terminal ("?" if missing or invalid).
function M.describeSender(msg)
    if type(msg) ~= "table" then return "?", "?" end
    local cid = (isInt(msg.cid) and msg.cid >= 0) and tostring(msg.cid) or "?"
    local src = clean(msg.src, T.SRC_LEN)
    src = src and src:match("^%s*(.-)%s*$")
    return cid, (src and src ~= "") and src or "?"
end

-- The clock jumped (game paused or server stalled): nobody was silent by
-- choice, so the offline timers start again from now.
function M.forgive(h, now)
    for skey in pairs(h.state.sources) do h.heardAt[skey] = now end
end

-- Returns a hub, or nil and a reason if the table is not a valid saved state.
-- nextId gets ID_GAP added, so a number shown before an unsaved crash is never
-- given to another alert.
function M.import(t, now)
    if type(t) ~= "table" or t.v ~= 1 or not isInt(t.nextId) or type(t.records) ~= "table"
        or type(t.sources) ~= "table" then
        return nil, "not a hub state"
    end
    local st = { v = 1, nextId = t.nextId, records = {}, sources = {} }
    local ids = {}
    for _, r in ipairs(t.records) do
        if not validRecord(r) then return nil, "bad record" end
        if r.id >= st.nextId then st.nextId = r.id + 1 end
        st.records[#st.records + 1] = copy(r)
        ids[r.id] = true
    end
    st.nextId = st.nextId + T.ID_GAP
    for skey, s in pairs(t.sources) do
        if type(skey) ~= "string" or type(s) ~= "table" or type(s.src) ~= "string" or not isInt(s.cid)
            or not isNum(s.boot) or type(s.open) ~= "table" then
            return nil, "bad source"
        end
        local ns = copy(s)
        ns.lastSeq = isNum(ns.lastSeq) and ns.lastSeq or 0
        ns.bootFirst = isNum(ns.bootFirst) and ns.bootFirst or now
        ns.lastHeard = isNum(ns.lastHeard) and ns.lastHeard or now
        if ns.n ~= nil and not isNum(ns.n) then ns.n = nil end
        for k, id in pairs(ns.open) do
            if not ids[id] then ns.open[k] = nil end
        end
        st.sources[skey] = ns
    end
    return wrap(st, now)
end

return M
