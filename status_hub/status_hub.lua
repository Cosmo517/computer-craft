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
local SAVE_EVERY_MS = 5000
local HUD_EVERY_MS  = 5000
local HUD_GAP_MS    = 1000
local MIN_W, MIN_H  = 79, 38   -- 4x3 advanced monitor at text scale 0.5
local TEXT_SCALE    = 0.5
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
local headerText = ""

local function drawTerm()
    local sides = #modems > 0 and table.concat(modems, ", ") or "NO MODEM"
    local lines = {
        "Status hub  channel " .. CH .. " (HUD " .. (CH + 1) .. ")  " .. (KEY == "" and "NO KEY" or "key set"),
        "Config: " .. (cfg.found and "basehub.cfg" or "basehub.cfg not found, using defaults"),
        "Monitor: " .. monStatus,
        "Modem: " .. sides,
        "Header: " .. headerText,
        "Ctrl+T to stop.",
        "",
    }
    for _, l in ipairs(logLines) do lines[#lines + 1] = l end
    local sig = table.concat(lines, "\n")
    if sig == termSig then return end
    termSig = sig
    term.clear()
    term.setCursorPos(1, 1)
    local w = term.getSize()
    for _, l in ipairs(lines) do print(l:sub(1, w)) end
end

local function log(msg)
    logLines[#logLines + 1] = hublib.clock(now(), tz(), true) .. " " .. msg
    while #logLines > 8 do table.remove(logLines, 1) end
    drawTerm()
end

-- Persistence ------------------------------------------------------------------
local hub
local dirty, lastSaveTry = false, nil

local function loadState()
    local path = STATE
    if not fs.exists(path) and fs.exists(STATE .. ".tmp") then path = STATE .. ".tmp" end
    if not fs.exists(path) then return hublib.new(now()) end
    local text
    local f = fs.open(path, "r")
    if f then text = f.readAll(); f.close() end
    local ok, t = pcall(textutils.unserialise, text or "")
    local h = ok and hublib.import(t, now())
    if h then return h end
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
        dirty = false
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

local function keyOf(e) return view == "sources" and e.skey or e.id end

local function refresh()
    local t, off = now(), tz()
    local sum = hublib.summary(hub, t)
    local flags = {}
    if sum.text then flags[#flags + 1] = sum.text end
    if sum.full and sum.text ~= "SOURCES FULL" then flags[#flags + 1] = "SOURCES FULL" end
    if KEY == "" then flags[#flags + 1] = "NO KEY" end
    if #modems == 0 then flags[#flags + 1] = "NO MODEM" end
    if diskError then flags[#flags + 1] = "DISK" end
    local left = "BASE STATUS   CRIT " .. sum.crit .. "  WARN " .. sum.warn .. "   sources " .. sum.online .. "/" .. sum.known
    local right = table.concat(flags, "  ")
    headerText = left .. (right ~= "" and ("   " .. right) or "")
    drawTerm()
    if not ui then return end

    BM.beginUpdate()
    local head = " " .. left
    head = head .. string.rep(" ", math.max(1, W - #head - #right - 1)) .. right
    local hc = HEAD[sum.color]
    local hs = head .. hc[1]
    if hs ~= sig.head then
        sig.head = hs
        BM.updateControl("header", { items = { head:sub(1, W) }, itemColor = hc[1], itemTextColor = hc[2] })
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
        sig.list = ls
        -- false, not nil: updateControl skips nil values, which would keep the old selection
        BM.updateControl("list", { items = items, itemColors = cols, selected = sel or false })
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
        sig.detail = dsig
        BM.updateControl("detail", { items = ditems, itemColors = dcols })
    end

    local ackText = view == "sources" and "Forget" or "Ack"
    if BM.getText("ack") ~= ackText then BM.setText("ack", ackText) end
    BM.endUpdate()
end

local function afterAction()
    dirty = true
    saveState()
    refresh()
    sendHud(now())
end

local function setView(v)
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

local function onAck()
    local t = now()
    local s = selected[view]
    if s == nil then return end
    local changed
    if view == "sources" then
        changed = hublib.forget(hub, s, t)
        selected[view] = nil
    else
        changed = hublib.ack(hub, s, t)
    end
    if changed then afterAction() end
end

local function onAckAll()
    if hublib.ackAll(hub, now()) then afterAction() end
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
                 callback = fn }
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

-- onResize: called for monitor_resize; does nothing if the size did not change
-- (in case setTextScale itself queues monitor_resize).
local function setupMonitor(onResize)
    if not mon then ui = false return end
    local ok, scale = pcall(mon.getTextScale)
    if not ok or scale ~= TEXT_SCALE then pcall(mon.setTextScale, TEXT_SCALE) end
    local w, h = mon.getSize()
    if onResize and w == W and h == H then return end
    ui = false
    W, H = w, h
    if W < MIN_W or H < MIN_H then
        mon.setBackgroundColor(colors.black)
        mon.setTextColor(colors.white)
        mon.clear()
        mon.setCursorPos(1, 1)
        mon.write("Monitor too small, need 4x3")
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
local function handle(ev)
    local name = ev[1]
    if name == "modem_message" then
        if ev[3] ~= CH then return end
        local ok, changed = pcall(hublib.ingest, hub, ev[5], now(), KEY)
        if not ok then log("Bad message ignored: " .. tostring(changed)) return end
        if changed then dirty = true end
        refresh()
        sendHud(now())
    elseif name == "monitor_touch" then
        if ui and ev[2] == monName then BM.handleClick(ev[3], ev[4]) end
    elseif name == "monitor_resize" then
        if ev[2] == monName then setupMonitor(true) end
    elseif name == "peripheral" or name == "peripheral_detach" then
        scanModems()
        scanMonitor()
        refresh()
    end
end

local function tick()
    local t = now()
    scanModems()
    if hublib.tick(hub, t) then dirty = true end
    if dirty and (lastSaveTry == nil or t - lastSaveTry >= SAVE_EVERY_MS) then saveState() end
    refresh()
    sendHud(t)
end

local function main()
    hub = loadState()
    log("Started. Listening on channel " .. CH .. (KEY == "" and ", NO KEY" or ""))
    scanModems()
    scanMonitor()
    if not mon then log("NO MONITOR: attach an advanced monitor, 4x3 or larger") end
    refresh()
    local timer = os.startTimer(1)
    while true do
        local ev = { os.pullEventRaw() }
        if ev[1] == "terminate" then
            if dirty then saveState() end
            if ui then
                BM.updateControl("header", { items = { " STATUS HUB STOPPED" }, itemColor = colors.gray,
                                             itemTextColor = colors.white })
            end
            print("Status hub stopped.")
            return
        elseif ev[1] == "timer" and ev[2] == timer then
            local ok, err = pcall(tick)
            if not ok then log("Error: " .. tostring(err)) end
            timer = os.startTimer(1)
        else
            local ok, err = pcall(handle, ev)
            if not ok then log("Error: " .. tostring(err)) end
        end
    end
end

main()
