-- version: 1
-- hubapp.lua: the base status hub without a screen of its own, run inside
-- NavHUD. Reads basehub.cfg, keeps hub_state, listens on the side modems,
-- checks every second, makes the goggle lines and answers !alerts / !ack.
-- The monitor screen is hubui.lua (optional). Rules: status_hub/README.md.
--
-- NavHUD calls (all protected here; a repeated error is printed once):
--   hubapp.start{ dir, log }   loads hub_state, then sets up notify("navhud")
--                              with notify.deliver into the hub (own alerts)
--   hubapp.handle(ev)          modem_message, monitor_*, peripheral(_detach)
--   hubapp.tick()              at least once a second
--   hubapp.view(), hubapp.takeChanged()   goggle lines / "they changed"
--   hubapp.command(cmd, rest, say, list)  chat commands (trusted players)
--   hubapp.stop()              Ctrl+T or a crash: save (only after a completed load)
-- Never sleeps, waits for events or calls a main-thread peripheral method.
local hublib = require("hublib")
local notify = require("notify")

local M = {}

-- Tunables -------------------------------------------------------------------
local T = {
    SAVE_EVERY_MS  = 5000,   -- after a real change
    SAVE_TOUCH_MS  = 60000,  -- after heartbeats only (last heard times)
    WRONG_KEY_MS   = 30000,  -- at most one "wrong key" terminal line per 30 s
    CLOCK_JUMP_MS  = 15000,  -- no tick for this long: game paused or stalled
    NO_MODEM_MS    = 10000,  -- basehub.cfg exists and no side modem this long: own warning
    WRONG_KEY_MAX  = 5,      -- "Rejected computer" warnings per run (one per computer id)
    LIST_MAX       = 6,      -- alerts listed by !alerts
    ACK_ALL_AGE_MS = 5000,   -- !ack all leaves alerts younger than this
    MSG_MAX        = 240,    -- one chat message
}
M.T = T
-------------------------------------------------------------------------------

local log = print
local dir = ""
local STATE
local cfg
local hub
local ui                     -- hubui, or nil
local canSave = false        -- a load completed in this run (the save guard)
local dirty, touched = false, false
local lastSaveTry, lastSaveOk
local diskError = false
local modems, modemSig = {}, nil -- { side, wireless }
local noModemSince
local lastWrongKey
local wrongKey = { warned = {}, count = 0 }
local lostState            -- hub_state was unreadable at start: warned once notify is ready
local lastTickAt
local view = { lines = {}, more = 0 }
local viewSig, viewChanged = "", false
local lastErr

local function now() return os.epoch("utc") end
local function tz()
    local ok, l = pcall(os.epoch, "local")
    if ok and type(l) == "number" then return l - now() end
    return 0
end

local function try(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        err = "Alerts error: " .. tostring(err)
        if err ~= lastErr then log(err) end -- the same error every second would push out the rest
        lastErr = err
    end
    return ok, err
end

-- Persistence ------------------------------------------------------------------
-- Draws every view of every record without a monitor: a state that loads
-- but cannot be shown is as bad as one that cannot be read.
local function usable(h)
    local t, w = now(), 79
    hublib.summary(h, t)
    hublib.hudLines(h, t)
    hublib.activeList(h, t)
    for _, r in ipairs(hublib.historyList(h)) do
        hublib.formatRow(h, r, t, w, 0)
        hublib.recordDetail(h, r, t, w, 0)
    end
    for _, e in ipairs(hublib.sourceList(h, t)) do
        hublib.formatSource(h, e, w, 0)
        hublib.sourceDetail(h, e.skey, t, w, 0)
    end
    hublib.tick(h, t)
end

-- Returns the hub. Sets canSave only when the load completed: the file was
-- loaded, there was none, or an unreadable one was moved to hub_state.bad.
local function loadState()
    local path = STATE
    if not fs.exists(path) and fs.exists(STATE .. ".tmp") then path = STATE .. ".tmp" end
    if not fs.exists(path) then canSave = true; return hublib.new(now()) end
    local text
    local f = fs.open(path, "r")
    if f then text = f.readAll(); f.close() end
    local ok, t = pcall(textutils.unserialise, text or "")
    local h = ok and hublib.import(t, now())
    if h and pcall(usable, h) then
        canSave = true
        return hublib.import(t, now()) -- fresh copy: usable() ran tick on the test one
    end
    local bad = STATE .. ".bad"
    pcall(fs.delete, bad)
    pcall(fs.move, path, bad)
    if fs.exists(bad) and not fs.exists(path) then
        canSave = true
        lostState = fs.getName(path) .. " was unreadable: moved to hub_state.bad, starting empty"
    else
        lostState = fs.getName(path) .. " is unreadable and could not be moved: alerts are not saved this run"
    end
    log(lostState)
    return hublib.new(now())
end

local function saveState()
    if not canSave then return end
    lastSaveTry = now()
    local ok, err = pcall(function()
        local text = textutils.serialise(hublib.export(hub))
        local f, e = fs.open(STATE .. ".tmp", "w")
        if not f then error(e or "cannot open", 0) end
        local wok, werr = pcall(f.write, text)
        f.close()
        if not wok then pcall(fs.delete, STATE .. ".tmp"); error(werr, 0) end
        if fs.exists(STATE) then fs.delete(STATE) end
        fs.move(STATE .. ".tmp", STATE)
    end)
    if ok then
        dirty, touched, lastSaveOk = false, false, lastSaveTry
        if diskError then log("hub_state saved again") end
        notify.clear("disk")
    else
        if not diskError then log("Save failed: hub_state: " .. tostring(err)) end
        notify.raise("disk", "warn", "Cannot save alerts", "hub_state: " .. tostring(err)
            .. ". Free some disk space on this computer.")
    end
    diskError = not ok
end

-- Goggle lines ------------------------------------------------------------------
local function updateView()
    local hl = hublib.hudLines(hub, now())
    local parts = { tostring(hl.more) }
    for _, l in ipairs(hl.lines) do parts[#parts + 1] = l.sev .. "|" .. l.text end
    local s = table.concat(parts, "\n")
    view = hl
    if s ~= viewSig then viewSig, viewChanged = s, true end
end

local function refresh()
    if ui then try(ui.refresh) end
    updateView()
end

-- After an Ack or Forget (monitor button or chat): saved at once.
local function changed()
    dirty = true
    saveState()
    refresh()
end

-- Devices -------------------------------------------------------------------------
local function startLine()
    local parts = {}
    for _, m in ipairs(modems) do parts[#parts + 1] = m.side .. " (" .. (m.wireless and "wireless" or "wired") .. ")" end
    log("Alerts: channel " .. cfg.channel .. ", " .. (cfg.key == "" and "NO KEY" or "key set") .. "; "
        .. (#parts > 0 and ("modem " .. table.concat(parts, ", ")) or "no modem") .. "; "
        .. (ui and ui.status() or "monitor screen off"))
end

local function scanModems()
    local list, s = {}, {}
    for _, side in ipairs(redstone.getSides()) do
        if peripheral.getType(side) == "modem" then
            local ok, open = pcall(peripheral.call, side, "isOpen", cfg.channel)
            if ok and not open then pcall(peripheral.call, side, "open", cfg.channel) end
            local wok, wl = pcall(peripheral.call, side, "isWireless")
            list[#list + 1] = { side = side, wireless = wok and wl == true }
            s[#s + 1] = side .. (wok and wl == true and "+" or "-")
        end
    end
    modems = list
    s = table.concat(s, ",")
    if modemSig ~= nil and s ~= modemSig then startLine() end
    modemSig = s
end

local ctx = {
    hub = function() return hub end, now = now, tz = tz, log = function(s) log(s) end, changed = changed,
    flags = function() return { disk = diskError, modem = #modems > 0, key = cfg.key ~= "" } end,
}

-- Messages ---------------------------------------------------------------------------
local function ingest(msg)
    local t = now()
    local ok, ch, reason = pcall(hublib.ingest, hub, msg, t, cfg.key)
    if not ok then log("Bad message ignored: " .. tostring(ch)) return end
    if ch then dirty = true end
    if reason == nil then touched = true end
    if reason == "wrong key" then
        local cid, src = hublib.describeSender(msg)
        if lastWrongKey == nil or t - lastWrongKey >= T.WRONG_KEY_MS then
            lastWrongKey = t
            log("ignored: wrong key from computer " .. cid .. " (" .. src .. ")")
        end
        if cid ~= "?" and not wrongKey.warned[cid] and wrongKey.count < T.WRONG_KEY_MAX then
            wrongKey.warned[cid] = true
            wrongKey.count = wrongKey.count + 1
            notify.warn("Wrong key: computer " .. cid, src
                .. ": use the same channel and key in basehub.cfg on every computer (startup basehub).")
        end
    end
    refresh()
end

-- Public -------------------------------------------------------------------------------
-- opts: dir (where basehub.cfg and hub_state are), log (print).
-- Errors (a missing module, an unreadable disk) mean "Alerts off": then
-- nothing is ever written.
function M.start(opts)
    log = opts.log or print
    dir = opts.dir or ""
    STATE = fs.combine(dir, "hub_state")
    cfg = notify.config(dir)
    hub = loadState()
    notify.setup("navhud")
    notify.deliver(ingest)
    local ok, mod = pcall(require, "hubui")
    if ok then
        ui = mod
        ui.init(ctx)
        if not try(ui.scan) then ui = nil end
    else
        log("No monitor screen: " .. tostring(mod))
    end
    try(scanModems)
    startLine()
    lastSaveOk = now()
    if lostState then notify.warn("Unreadable file: hub_state", lostState) end
    if cfg.problem then
        log("basehub.cfg " .. cfg.problem .. " (defaults used for it)")
        notify.warn("basehub.cfg problem", "basehub.cfg " .. cfg.problem .. ". Edit it, or run: startup basehub")
    end
    refresh()
    viewChanged = true
end

function M.handle(ev)
    try(function()
        local name = ev[1]
        if name == "modem_message" then
            if ev[3] == cfg.channel then ingest(ev[5]) end
        elseif name == "monitor_touch" or name == "monitor_resize" then
            if ui then try(ui.handle, ev); refresh() end
        elseif name == "peripheral" or name == "peripheral_detach" then
            scanModems()
            if ui then try(ui.scan) end
            refresh()
        end
    end)
end

local function tick()
    local t = now()
    if lastTickAt and t - lastTickAt > T.CLOCK_JUMP_MS then
        hublib.forgive(hub, t) -- everyone was frozen too: restart the offline timers
        log("No tick for " .. math.floor((t - lastTickAt) / 1000) .. " s (game paused or busy): offline timers restarted")
    end
    lastTickAt = t
    notify.tick() -- own heartbeat and held clears, delivered straight into the hub
    try(scanModems)
    if cfg.found and #modems == 0 then
        noModemSince = noModemSince or t
        if t - noModemSince >= T.NO_MODEM_MS then
            notify.raise("modem", "warn", "No modem for alerts", "Attach an ender modem to a side of this computer.")
        end
    else
        noModemSince = nil
        notify.clear("modem")
    end
    local ok, ch = pcall(hublib.tick, hub, t)
    if not ok then log("Alerts error: " .. tostring(ch)) elseif ch then dirty = true end
    if ui then ui.tick(t) end
    if (dirty and (lastSaveTry == nil or t - lastSaveTry >= T.SAVE_EVERY_MS))
        or (touched and t - (lastSaveOk or 0) >= T.SAVE_TOUCH_MS and (lastSaveTry == nil or t - lastSaveTry >= T.SAVE_EVERY_MS)) then
        try(saveState)
    end
    refresh()
end
function M.tick() try(tick) end

-- { lines = { { id, sev, text } }, more = n }: the unacked warn/crit alerts for the goggles.
function M.view() return view end

-- True once after the goggle lines changed (heartbeats change nothing).
function M.takeChanged()
    local c = viewChanged
    viewChanged = false
    return c
end

-- Ctrl+T or a crash. Saves only when this run's load completed.
function M.stop()
    if canSave and (dirty or touched) then try(saveState) end
    if ui then try(ui.stopped) end
end

-- Chat commands --------------------------------------------------------------------------
local SEV = { info = "INFO", warn = "WARN", crit = "CRIT" }
local HELP = {
    "!alerts - list the active alerts (trusted)",
    "!alerts <n> - details of alert #n (trusted)",
    "!ack <n> - acknowledge alert #n (trusted)",
    "!ack all - acknowledge every active alert (trusted)",
    "!alerts sources - computers sending alerts (trusted)",
    "!alerts forget <source> - remove a retired computer (trusted)",
}

local function plural(n, word) return n .. " " .. word .. (n == 1 and "" or "s") end

local function listLine(r, t)
    local s = "#" .. r.id .. " " .. SEV[r.sev] .. " " .. r.src .. ": " .. r.title .. " (" .. hublib.duration(t - r.order) .. ")"
    if r.count > 1 then s = s .. " x" .. r.count end
    if hublib.isAcked(r) and not r.cleared then s = s .. " [acked]" end
    if hublib.isStale(hub, r) then s = s .. " [stale]" end
    return s:sub(1, T.MSG_MAX)
end

local function detailText(r, t)
    local state
    if r.cleared then state = "resolved"
    elseif hublib.isActive(hub, r, t) then state = "active" else state = "inactive" end
    if not r.cleared and hublib.isAcked(r) then state = state .. ", acked" end
    if hublib.isStale(hub, r) then state = state .. ", stale" end
    -- the tail always fits; a long detail (then the title) is cut to make room for it
    local tail = ". " .. hublib.duration(t - r.order) .. " ago" .. (r.count > 1 and (", x" .. r.count) or "")
        .. ", " .. (r.kind == "cond" and "condition" or "event") .. ", " .. state .. "."
    local room = T.MSG_MAX - #tail
    local head = "#" .. r.id .. " " .. SEV[r.sev] .. " " .. r.src .. " (computer " .. r.cid .. "): " .. r.title
    if #head > room then return head:sub(1, room - 3) .. "..." .. tail end
    local detail = r.detail:gsub("%.$", "")
    if detail == "" then return head .. tail end
    detail = " - " .. detail
    if #head + #detail > room then detail = detail:sub(1, room - #head - 3) .. "..." end
    if detail == " - ..." or #detail < 6 then detail = "" end
    return head .. detail .. tail
end

local function ackOne(id, say)
    local t = now()
    local r = hublib.findRecord(hub, id)
    if not r then return say("No alert #" .. id .. ".") end
    if not hublib.isActive(hub, r, t) then return say("#" .. id .. " is no longer active.") end
    if hublib.isAcked(r) then return say("#" .. id .. " is already acked.") end
    hublib.ack(hub, id, t)
    changed()
    say("Acked #" .. id .. " " .. SEV[r.sev] .. " " .. r.src .. ": " .. r.title .. "."
        .. (r.kind == "cond" and " Listed until fixed." or ""))
end

local function ackAll(say)
    local t = now()
    local done, young = 0, 0
    for _, r in ipairs(hublib.activeList(hub, t)) do
        if not hublib.isAcked(r) then
            if t - r.order >= T.ACK_ALL_AGE_MS then
                if hublib.ack(hub, r.id, t) then done = done + 1 end
            else
                young = young + 1
            end
        end
    end
    if done > 0 then changed() end
    local left = young > 0 and (plural(young, "new alert") .. " left: !alerts") or ""
    if done > 0 then say("Acked " .. plural(done, "alert") .. "." .. (left ~= "" and (" " .. left) or ""))
    elseif young > 0 then say(left)
    else say("Nothing to acknowledge.") end
end

local function forget(arg, say)
    local name, cid = arg:match("^(.-)#(%d+)$")
    name = (name or arg):lower()
    local hits = {}
    for _, e in ipairs(hublib.sourceList(hub, now())) do
        if e.src:lower() == name and (not cid or tostring(e.cid) == cid) then hits[#hits + 1] = e end
    end
    if #hits == 0 then return say("No source '" .. arg .. "'. See !alerts sources.") end
    if #hits > 1 then
        local t = {}
        for i, e in ipairs(hits) do t[i] = e.src .. "#" .. e.cid end
        return say("Which one? " .. table.concat(t, ", "))
    end
    hublib.forget(hub, hits[1].skey, now())
    changed()
    say("Forgot " .. hits[1].src .. "#" .. hits[1].cid .. ". It is listed again if it sends.")
end

local function command(cmd, rest, say, list)
    local t = now()
    local arg = rest:match("^%s*(.-)%s*$")
    local larg = arg:lower()
    if cmd == "!ack" then
        local id = arg:match("^#?(%d+)$")
        if id then return ackOne(tonumber(id), say) end
        if larg == "all" then return ackAll(say) end
        return say("Usage: !ack <n> or !ack all")
    end
    if larg == "" then
        local act = hublib.activeList(hub, t)
        if #act == 0 then return say("No active alerts.") end
        local un = 0
        for _, r in ipairs(act) do if not hublib.isAcked(r) then un = un + 1 end end
        local head = #act .. " active, " .. un .. " unacked"
        local lines = { head }
        for i = 1, math.min(T.LIST_MAX, #act) do lines[#lines + 1] = listLine(act[i], t) end
        if #act > T.LIST_MAX then lines[#lines + 1] = "and " .. (#act - T.LIST_MAX) .. " more" end
        return list(lines, "Alerts: " .. head .. " (chat)")
    end
    local id = arg:match("^#?(%d+)$")
    if id then
        local r = hublib.findRecord(hub, tonumber(id))
        if not r then return say("No alert #" .. id .. ".") end
        return list({ detailText(r, t) }, "#" .. id .. " sent in chat")
    end
    if larg == "sources" then
        local src = hublib.sourceList(hub, t)
        if #src == 0 then return say("No sources heard yet.") end
        local lines = { plural(#src, "source") }
        for _, e in ipairs(src) do
            lines[#lines + 1] = e.src .. " #" .. e.cid .. " " .. e.state .. ", heard "
                .. hublib.duration(t - e.lastHeard) .. " ago"
        end
        return list(lines, plural(#src, "source") .. " (chat)")
    end
    local fname = arg:match("^[Ff][Oo][Rr][Gg][Ee][Tt]%s+(.+)$")
    if fname then return forget(fname, say) end
    if larg == "help" then return list(HELP) end
    say("That didn't work. Type !alerts help.")
end

-- cmd: "!alerts" or "!ack". say(text): a reply (HUD and chat).
-- list(lines, toast): private chat lines to the asker, and a HUD line if toast.
function M.command(cmd, rest, say, list)
    local ok, err = try(command, cmd, rest or "", say, list)
    if not ok then say("Alerts error: " .. tostring(err):sub(1, 80)) end
end

return M
