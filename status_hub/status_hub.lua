-- version: 1
-- status_hub.lua: base status hub. Collects notifications from notify.lua
-- senders, shows them on an advanced monitor (4x3 or larger) and sends the
-- goggle alert lines to NavHUD on channel + 1.
-- Needs beside it: hublib.lua, notify.lua (for the config), ButtonManager.lua
-- and basehub.cfg ({ channel = 4210, key = "change-me" }).
-- Ctrl+T stops it. Setup: status_hub/README.md.

local progDir = fs.getDir(shell.getRunningProgram())
local notify = require("notify")
local hublib = require("hublib")
local BM = require("ButtonManager")

-- Tunables -------------------------------------------------------------------
local SAVE_EVERY_MS   = 5000   -- after a real change
local SAVE_TOUCH_MS   = 60000  -- after heartbeats only (last heard times)
local HUD_EVERY_MS    = 5000
local HUD_GAP_MS      = 1000
local CONFIRM_MS      = 5000   -- second tap for Ack All / Forget
local WRONG_KEY_MS    = 30000  -- at most one "wrong key" terminal line per 30 s
local CLOCK_JUMP_MS   = 15000  -- no tick for this long: game paused or stalled
local MIN_W, MIN_H    = 79, 38 -- 4x3 advanced monitor at text scale 0.5
local TEXT_SCALE      = 0.5
-------------------------------------------------------------------------------

local STATE = fs.combine(progDir, "hub_state")
local cfg = notify.config(progDir)
local CH, KEY = cfg.channel, cfg.key

local function now() return os.epoch("utc") end
local function tz()
    local ok, l = pcall(os.epoch, "local")
    if ok and type(l) == "number" then return l - now() end
    return 0
end

-- Terminal status ------------------------------------------------------------
local logLines = {}
local termSig
local mon, monName, monStatus = nil, nil, "NO MONITOR"
local modems = {}
local diskError = false
local termCounts, termFlags = "", ""

local function configText()
    if not cfg.found then return "basehub.cfg not found, using channel 4210 and no key" end
    if cfg.problem then return "basehub.cfg " .. cfg.problem .. " (defaults used for it)" end
    return "basehub.cfg"
end

local function drawTerm()
    local w, h = term.getSize()
    local head = {
        "Status hub  channel " .. CH .. " (HUD " .. (CH + 1) .. ")  " .. (KEY == "" and "NO KEY" or "key set"),
        "Config: " .. configText(),
        "Monitor: " .. monStatus,
        "Modem: " .. (#modems > 0 and table.concat(modems, ", ") or "NO MODEM"),
        "Status: " .. termCounts,
    }
    if termFlags ~= "" then head[#head + 1] = "Flags: " .. termFlags end
    head[#head + 1] = "Ctrl+T to stop. Hub log:"
    local lines = {}
    for _, l in ipairs(head) do for _, part in ipairs(hublib.wrap(l, w)) do lines[#lines + 1] = part end end
    local logPart = {}
    for _, l in ipairs(logLines) do for _, part in ipairs(hublib.wrap(l, w)) do logPart[#logPart + 1] = part end end
    while #lines + #logPart > h and #logPart > 0 do table.remove(logPart, 1) end -- keep the newest
    for _, l in ipairs(logPart) do lines[#lines + 1] = l end
    local sig = table.concat(lines, "\n")
    if sig == termSig then return end
    termSig = sig
    term.setBackgroundColor(colors.black)
    term.setTextColor(colors.white)
    term.clear()
    for y = 1, math.min(#lines, h) do
        term.setCursorPos(1, y)
        term.write(lines[y])
    end
    term.setCursorPos(1, math.min(#lines + 1, h))
end

local function log(msg)
    logLines[#logLines + 1] = hublib.clock(now(), tz(), true) .. " " .. msg
    while #logLines > 20 do table.remove(logLines, 1) end
    drawTerm()
end

local lastErr
local function try(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then
        err = "Error: " .. tostring(err)
        if err ~= lastErr then log(err) end -- the same error every second would push out the rest
        lastErr = err
    end
    return ok
end

-- Persistence ------------------------------------------------------------------
local hub
local dirty, touched = false, false
local lastSaveTry, lastSaveOk = nil, nil

-- Draws every view of every record without a monitor: a state that loads
-- but cannot be shown is as bad as one that cannot be read.
local function usable(h)
    local t = now()
    hublib.summary(h, t)
    hublib.hudLines(h, t)
    hublib.activeList(h, t)
    for _, r in ipairs(hublib.historyList(h)) do
        hublib.formatRow(h, r, t, MIN_W, 0)
        hublib.recordDetail(h, r, t, MIN_W, 0)
    end
    for _, e in ipairs(hublib.sourceList(h, t)) do
        hublib.formatSource(h, e, MIN_W, 0)
        hublib.sourceDetail(h, e.skey, t, MIN_W, 0)
    end
    hublib.tick(h, t)
end

local function loadState()
    local path = STATE
    if not fs.exists(path) and fs.exists(STATE .. ".tmp") then path = STATE .. ".tmp" end
    if not fs.exists(path) then return hublib.new(now()) end
    local text
    local f = fs.open(path, "r")
    if f then text = f.readAll(); f.close() end
    local ok, t = pcall(textutils.unserialise, text or "")
    local h = ok and hublib.import(t, now())
    if h and pcall(usable, h) then
        return hublib.import(t, now()) -- fresh copy: usable() ran tick on the test one
    end
    pcall(fs.delete, STATE .. ".bad")
    pcall(fs.move, path, STATE .. ".bad")
    log(fs.getName(path) .. " was unreadable: moved to hub_state.bad, starting empty")
    return hublib.new(now())
end

local function saveState()
    lastSaveTry = now()
    local ok, err = pcall(function()
        local text = textutils.serialise(hublib.export(hub))
        local f, e = fs.open(STATE .. ".tmp", "w")
        if not f then error(e or "cannot open", 0) end
        f.write(text)
        f.close()
        if fs.exists(STATE) then fs.delete(STATE) end
        fs.move(STATE .. ".tmp", STATE)
    end)
    if ok then
        dirty, touched, lastSaveOk = false, false, lastSaveTry
        if diskError then log("hub_state saved again") end
    elseif not diskError then
        log("Save failed: " .. tostring(err))
    end
    diskError = not ok
end

-- Devices -------------------------------------------------------------------------
local function scanModems()
    local list = {}
    for _, side in ipairs(redstone.getSides()) do
        if peripheral.getType(side) == "modem" then
            list[#list + 1] = side
            local ok, open = pcall(peripheral.call, side, "isOpen", CH)
            if ok and not open then pcall(peripheral.call, side, "open", CH) end
        end
    end
    if #list ~= #modems then log(#list > 0 and ("Modem: " .. table.concat(list, ", ")) or "NO MODEM") end
    modems = list
end

-- HUD message to NavHUD ---------------------------------------------------------
local lastHud, lastHudSig

local function sendHud(t)
    if #modems == 0 then return end
    local hl = hublib.hudLines(hub, t)
    local parts = { tostring(hl.more) }
    for _, l in ipairs(hl.lines) do parts[#parts + 1] = l.sev .. "|" .. l.text end
    local sig = table.concat(parts, "\n")
    local due = lastHud == nil or t - lastHud >= HUD_EVERY_MS
    local changed = sig ~= lastHudSig and (lastHud == nil or t - lastHud >= HUD_GAP_MS)
    if not (due or changed) then return end
    lastHud, lastHudSig = t, sig
    local msg = { p = "basehub", v = 1, kind = "hud", key = KEY, lines = hl.lines, more = hl.more }
    for _, side in ipairs(modems) do pcall(peripheral.call, side, "transmit", CH + 1, CH, msg) end
end

-- Monitor UI -----------------------------------------------------------------------
local COL = {
    crit = colors.red, warn = colors.orange, info = colors.lightGray, grey = colors.gray, white = colors.white,
}
local HEAD = {
    crit = { colors.red, colors.white }, warn = { colors.orange, colors.black },
    clear = { colors.green, colors.black }, none = { colors.gray, colors.white },
}
local ui = false
local W, H = 0, 0
local view = "active"
local selected = {}      -- view -> record id (or source key in Sources)
local entries = {}       -- what the list currently shows
local sig = {}
local listRows = 0
local confirm = nil      -- { action = "ackall"|"forget", at, skey } while waiting for the second tap
local tapUsedConfirm = false

local function keyOf(e) return view == "sources" and e.skey or e.id end

-- The header: flags most important first; drop "BASE STATUS" when they do not fit.
local function headerParts(sum)
    local flags = {}
    if diskError then flags[#flags + 1] = "DISK" end
    if #modems == 0 then flags[#flags + 1] = "NO MODEM" end
    if sum.full then flags[#flags + 1] = "SOURCES FULL" end
    if KEY == "" then flags[#flags + 1] = "NO KEY" end
    if sum.text and sum.text ~= "SOURCES FULL" then flags[#flags + 1] = sum.text end
    local counts = "CRIT " .. sum.crit .. "  WARN " .. sum.warn .. "   sources " .. sum.online .. "/" .. sum.monitored
    return counts, table.concat(flags, "  ")
end

-- Is list row `index` on the current page?
local function rowVisible(index)
    local c = BM.getControl("list")
    if not c or not index then return false end
    local height = c.absoluteY2 - c.absoluteY1 + 1
    local total = #(c.items or {})
    local rows = (total > height and height >= 3) and (height - 2) or height
    local off = c.scrollOffset or 0
    return index > off and index <= off + rows
end

local function drawUI(t, off, sum, counts, right)
    local left = " BASE STATUS   " .. counts
    if #left + #right + 2 > W then left = " " .. counts end
    local head = left .. string.rep(" ", math.max(1, W - #left - #right - 1)) .. right
    local hc = HEAD[sum.color]
    local hs = head .. hc[1]
    if hs ~= sig.head then
        BM.updateControl("header", { items = { head:sub(1, W) }, itemColor = hc[1], itemTextColor = hc[2] })
        sig.head = hs
    end

    if view == "sources" then entries = hublib.sourceList(hub, t)
    elseif view == "active" then entries = hublib.activeList(hub, t)
    else entries = hublib.historyList(hub) end
    local items, cols, cs, sel = {}, {}, {}, nil
    for i, e in ipairs(entries) do
        local text, c
        if view == "sources" then text, c = hublib.formatSource(hub, e, W, off)
        else text, c = hublib.formatRow(hub, e, t, W, off) end
        items[i], cols[i], cs[i] = text, COL[c], c
        if keyOf(e) == selected[view] then sel = i end
    end
    if not sel then selected[view] = nil end
    local ls = table.concat(items, "\n") .. "|" .. table.concat(cs, ",") .. "|" .. tostring(sel)
    if ls ~= sig.list then
        -- false, not nil: updateControl skips nil values, which would keep the old selection
        BM.updateControl("list", { items = items, itemColors = cols, selected = sel or false })
        sig.list = ls
    end

    local lines
    if sel and view == "sources" then lines = hublib.sourceDetail(hub, selected[view], t, W, off)
    elseif sel then lines = hublib.recordDetail(hub, entries[sel], t, W, off)
    elseif #entries == 0 then
        lines = { { view == "active" and "Nothing active." or "Nothing here yet.", "info" } }
    else
        lines = { { "Tap a row to see its details.", "info" } }
    end
    local ditems, dcols = {}, {}
    for i = 1, math.min(#lines, 8) do ditems[i], dcols[i] = lines[i][1]:sub(1, W), COL[lines[i][2]] end
    local dsig = table.concat(ditems, "\n")
    for _, c in ipairs(dcols) do dsig = dsig .. "," .. c end
    if dsig ~= sig.detail then
        BM.updateControl("detail", { items = ditems, itemColors = dcols })
        sig.detail = dsig
    end

    local ackText = (confirm and confirm.action == "forget") and "Confirm" or (view == "sources" and "Forget" or "Ack")
    if BM.getText("ack") ~= ackText then BM.setText("ack", ackText) end
    local allText = (confirm and confirm.action == "ackall") and "Confirm" or "Ack All"
    if BM.getText("ackall") ~= allText then BM.setText("ackall", allText) end
    if BM.isEnabled("ackall") ~= (view == "active") then BM.setEnabled("ackall", view == "active") end
end

local function refresh()
    local t, off = now(), tz()
    local sum = hublib.summary(hub, t)
    local counts, right = headerParts(sum)
    termCounts, termFlags = counts, right
    drawTerm()
    if not ui then return end
    BM.beginUpdate()
    local ok, err = pcall(drawUI, t, off, sum, counts, right)
    BM.endUpdate() -- always balanced, or the monitor would never update again
    if not ok then
        sig = {} -- redraw everything next time
        error(err, 0)
    end
end

local function afterAction()
    dirty = true
    saveState()
    try(refresh)
    sendHud(now())
end

local function cancelConfirm()
    if confirm then confirm = nil; try(refresh) end
end

local function setView(v)
    confirm = nil
    view = v
    BM.beginUpdate()
    BM.updateControl("tabActive", { state = v == "active" })
    BM.updateControl("tabHistory", { state = v == "history" })
    BM.updateControl("tabSources", { state = v == "sources" })
    BM.scrollList("list", -100000)
    BM.endUpdate()
    sig.list = nil
    refresh()
end

-- The selected record or source, only while its row is on the current page.
local function visibleSelection()
    local s = selected[view]
    if s == nil then return nil end
    for i, e in ipairs(entries) do
        if keyOf(e) == s then return rowVisible(i) and s or nil end
    end
end

local function onAck()
    local t = now()
    local s = visibleSelection()
    if view == "sources" then
        if confirm and confirm.action == "forget" and t - confirm.at < CONFIRM_MS and confirm.skey == s then
            tapUsedConfirm = true
            confirm = nil
            selected[view] = nil
            if hublib.forget(hub, s, t) then afterAction() else try(refresh) end
        elseif s ~= nil then
            tapUsedConfirm = true
            confirm = { action = "forget", at = t, skey = s }
            refresh()
        end
    elseif s ~= nil and hublib.ack(hub, s, t) then
        afterAction()
    end
end

local function onAckAll()
    if view ~= "active" then return end
    local t = now()
    tapUsedConfirm = true
    if confirm and confirm.action == "ackall" and t - confirm.at < CONFIRM_MS then
        confirm = nil
        if hublib.ackAll(hub, t) then afterAction() else try(refresh) end
    else
        confirm = { action = "ackall", at = t }
        refresh()
    end
end

local function page(dir)
    BM.scrollList("list", dir * math.max(1, listRows - 2))
end

local function buildUI()
    local listTop, listBottom = 5, H - 14
    local detailTop, detailBottom = H - 12, H - 5
    local btnTop, btnBottom = H - 3, H - 1
    listRows = listBottom - listTop + 1
    local function tab(id, x1, text, v)
        return { id = id, type = "button", x1 = x1, y1 = 3, x2 = x1 + 11, y2 = 3, text = text,
                 state = view == v, onColor = colors.white, offColor = colors.gray, textColor = colors.black,
                 callback = function() setView(v) end }
    end
    local bw = math.floor((W - 3) / 4)
    local function button(id, i, text, fn)
        local x1 = 1 + (i - 1) * (bw + 1)
        local x2 = (i == 4) and W or (x1 + bw - 1)
        return { id = id, type = "button", toggle = false, x1 = x1, y1 = btnTop, x2 = x2, y2 = btnBottom,
                 text = text, onColor = colors.lightGray, offColor = colors.gray, textColor = colors.white,
                 disabledColor = colors.black, disabledTextColor = colors.gray, callback = fn }
    end
    local controls = {
        { id = "header", type = "list", x1 = 1, y1 = 1, x2 = W, y2 = 1, items = { "" }, selectable = false },
        tab("tabActive", 2, "Active", "active"),
        tab("tabHistory", 15, "History", "history"),
        tab("tabSources", 28, "Sources", "sources"),
        { id = "list", type = "list", x1 = 1, y1 = listTop, x2 = W, y2 = listBottom, items = {}, autoScroll = false },
        { id = "detail", type = "list", x1 = 1, y1 = detailTop, x2 = W, y2 = detailBottom, items = {}, selectable = false },
        button("ack", 1, "Ack", onAck),
        button("ackall", 2, "Ack All", onAckAll),
        button("pgup", 3, "Page Up", function() page(-1) end),
        button("pgdn", 4, "Page Down", function() page(1) end),
    }
    BM.init(mon, controls, colors.black)
    BM.on("list", "itemSelected", function(_, index)
        local e = entries[index]
        selected[view] = e and keyOf(e) or nil
        refresh()
    end)
    mon.setBackgroundColor(colors.black)
    mon.clear()
    BM.drawAll()
    sig = {}
    ui = true
    refresh()
end

local function showTooSmall()
    mon.setBackgroundColor(colors.black)
    mon.setTextColor(colors.white)
    mon.clear()
    for i, l in ipairs(hublib.wrap("Monitor too small, need 4x3", W)) do
        mon.setCursorPos(1, i)
        mon.write(l)
    end
end

-- onResize: for monitor_resize. If the size did not change (setTextScale may
-- queue one), only redraw: the screen may have been cleared.
local function setupMonitor(onResize)
    if not mon then ui = false return end
    local ok, scale = pcall(mon.getTextScale)
    if not ok or scale ~= TEXT_SCALE then pcall(mon.setTextScale, TEXT_SCALE) end
    local w, h = mon.getSize()
    if onResize and w == W and h == H then
        if ui then
            mon.setBackgroundColor(colors.black)
            mon.clear()
            BM.drawAll()
            sig = {}
            refresh()
        elseif W < MIN_W or H < MIN_H then
            showTooSmall()
        end
        return
    end
    confirm = nil
    ui = false
    W, H = w, h
    if W < MIN_W or H < MIN_H then
        showTooSmall()
        monStatus = monName .. " " .. W .. "x" .. H .. ": too small, need 4x3 (" .. MIN_W .. "x" .. MIN_H .. ")"
        log("Monitor too small: " .. W .. "x" .. H)
        return
    end
    monStatus = monName .. " " .. W .. "x" .. H
    buildUI()
end

local function scanMonitor()
    if monName and peripheral.isPresent(monName) and peripheral.getType(monName) == "monitor" then return end
    local found = peripheral.find("monitor")
    if found then
        mon, monName = found, peripheral.getName(found)
        log("Monitor: " .. monName)
        setupMonitor()
    elseif mon then
        mon, monName, ui, monStatus = nil, nil, false, "NO MONITOR"
        log("Monitor detached")
    end
end

-- Main loop ---------------------------------------------------------------------------
local lastWrongKey

local function onMessage(msg)
    local t = now()
    local ok, changed, reason = pcall(hublib.ingest, hub, msg, t, KEY)
    if not ok then log("Bad message ignored: " .. tostring(changed)) return end
    if changed then dirty = true end
    if reason == nil then touched = true end
    if reason == "wrong key" and (lastWrongKey == nil or t - lastWrongKey >= WRONG_KEY_MS) then
        lastWrongKey = t
        local cid, src = hublib.describeSender(msg)
        log("ignored: wrong key from computer " .. cid .. " (" .. src .. ")")
    end
    try(refresh)
    sendHud(t)
end

local function handle(ev)
    local name = ev[1]
    if name == "modem_message" then
        if ev[3] == CH then onMessage(ev[5]) end
    elseif name == "monitor_touch" then
        if ui and ev[2] == monName then
            local before = confirm
            tapUsedConfirm = false
            BM.handleClick(ev[3], ev[4])
            if before and confirm == before and not tapUsedConfirm then cancelConfirm() end -- any other tap cancels
        end
    elseif name == "monitor_resize" then
        if ev[2] == monName then setupMonitor(true) end
    elseif name == "peripheral" or name == "peripheral_detach" then
        scanModems()
        scanMonitor()
        try(refresh)
    end
end

local lastTickAt

local function tick()
    local t = now()
    if lastTickAt and t - lastTickAt > CLOCK_JUMP_MS then
        hublib.forgive(hub, t) -- everyone was frozen too: restart the offline timers
        log("No tick for " .. math.floor((t - lastTickAt) / 1000) .. " s (game paused or busy): offline timers restarted")
    end
    lastTickAt = t
    try(scanModems)
    local ok, changed = pcall(hublib.tick, hub, t)
    if not ok then log("Error: " .. tostring(changed)) elseif changed then dirty = true end
    if confirm and t - confirm.at >= CONFIRM_MS then confirm = nil end
    if (dirty and (lastSaveTry == nil or t - lastSaveTry >= SAVE_EVERY_MS))
        or (touched and t - (lastSaveOk or 0) >= SAVE_TOUCH_MS and (lastSaveTry == nil or t - lastSaveTry >= SAVE_EVERY_MS)) then
        try(saveState)
    end
    try(refresh)
    try(sendHud, t)
end

local function main()
    hub = loadState()
    log("Started. Listening on channel " .. CH .. (KEY == "" and ", NO KEY" or ""))
    if cfg.problem then log("Config problem: basehub.cfg " .. cfg.problem) end
    scanModems()
    scanMonitor()
    if not mon then log("NO MONITOR: attach an advanced monitor, 4x3 or larger") end
    try(refresh)
    lastSaveOk = now()
    -- The 1 s timer is re-armed when it fires, and also by any event that
    -- arrives after it was due: CC drops events when 256 are queued, and a
    -- lost timer must not stop offline checks, saving and the HUD message.
    local timer, timerDue
    local function arm() timer = os.startTimer(1); timerDue = now() + 1000 end
    arm()
    while true do
        local ev = { os.pullEventRaw() }
        if ev[1] == "terminate" then
            if dirty or touched then saveState() end
            if ui then
                pcall(BM.updateControl, "header", { items = { " STATUS HUB STOPPED" }, itemColor = colors.gray,
                                                    itemTextColor = colors.white })
            end
            print("Status hub stopped.")
            return
        elseif ev[1] == "timer" and ev[2] == timer then
            try(tick)
            arm()
        else
            try(handle, ev)
            if now() >= timerDue then
                try(tick)
                arm()
            end
        end
    end
end

main()
