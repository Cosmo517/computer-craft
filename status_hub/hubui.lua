-- version: 1
-- hubui.lua: the base status monitor screen (Active / History / Sources, Ack,
-- Ack All, Forget, paging). Runs inside NavHUD through hubapp.lua; optional:
-- without it (or without ButtonManager.lua, or a monitor) the alerts still
-- show in the goggles and in chat. Needs an advanced monitor, 4x3 or larger.
-- Never sleeps or waits for events: NavHUD's main loop calls it.
local hublib = require("hublib")
local BM = require("ButtonManager")

local M = {}

-- Tunables -------------------------------------------------------------------
local CONFIRM_MS   = 5000   -- second tap for Ack All / Forget
local MIN_W, MIN_H = 79, 38 -- 4x3 advanced monitor at text scale 0.5
local TEXT_SCALE   = 0.5
-------------------------------------------------------------------------------
M.MIN_W, M.MIN_H = MIN_W, MIN_H

-- ctx (from hubapp): hub(), now(), tz(), log(text), flags() -> { disk, modem, key },
-- changed() (save at once and redraw: after Ack / Forget)
local ctx
local mon, monName, monStatus = nil, nil, "none"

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
    local f = ctx.flags()
    local flags = {}
    if f.disk then flags[#flags + 1] = "DISK" end
    if not f.modem then flags[#flags + 1] = "NO MODEM" end
    if sum.full then flags[#flags + 1] = "SOURCES FULL" end
    if not f.key then flags[#flags + 1] = "NO KEY" end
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

local function drawUI(hub, t, off, sum, counts, right)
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

-- Redraw what changed (cheap when nothing did). Errors propagate (hubapp logs them).
function M.refresh()
    if not ui then return end
    local hub, t = ctx.hub(), ctx.now()
    local sum = hublib.summary(hub, t)
    local counts, right = headerParts(sum)
    BM.beginUpdate()
    local ok, err = pcall(drawUI, hub, t, ctx.tz(), sum, counts, right)
    BM.endUpdate() -- always balanced, or the monitor would never update again
    if not ok then
        sig = {} -- redraw everything next time
        error(err, 0)
    end
end
local refresh = M.refresh

local function try(fn, ...)
    local ok, err = pcall(fn, ...)
    if not ok then error(err, 0) end
end

local function cancelConfirm()
    if confirm then confirm = nil; refresh() end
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
    local t = ctx.now()
    local hub = ctx.hub()
    local s = visibleSelection()
    if view == "sources" then
        if confirm and confirm.action == "forget" and t - confirm.at < CONFIRM_MS and confirm.skey == s then
            tapUsedConfirm = true
            confirm = nil
            selected[view] = nil
            if hublib.forget(hub, s, t) then ctx.changed() else refresh() end
        elseif s ~= nil then
            tapUsedConfirm = true
            confirm = { action = "forget", at = t, skey = s }
            refresh()
        end
    elseif s ~= nil and hublib.ack(hub, s, t) then
        ctx.changed()
    end
end

local function onAckAll()
    if view ~= "active" then return end
    local t = ctx.now()
    tapUsedConfirm = true
    if confirm and confirm.action == "ackall" and t - confirm.at < CONFIRM_MS then
        confirm = nil
        if hublib.ackAll(ctx.hub(), t) then ctx.changed() else refresh() end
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
        monStatus = monName .. " " .. W .. "x" .. H .. " too small, need 4x3 (" .. MIN_W .. "x" .. MIN_H .. ")"
        ctx.log("Monitor too small: " .. W .. "x" .. H .. ", need 4x3 (" .. MIN_W .. "x" .. MIN_H .. ")")
        return
    end
    monStatus = monName .. " " .. W .. "x" .. H
    buildUI()
end

function M.init(c) ctx = c end

-- "monitor top 79x38" / "monitor none" (for NavHUD's Alerts: line)
function M.status() return "monitor " .. monStatus end

-- Finds the monitor (at start and on peripheral / peripheral_detach).
function M.scan()
    if monName and peripheral.isPresent(monName) and peripheral.getType(monName) == "monitor" then return end
    local found = peripheral.find("monitor")
    if found then
        mon, monName = found, peripheral.getName(found)
        ctx.log("Monitor: " .. monName)
        setupMonitor()
    elseif mon then
        mon, monName, ui, monStatus = nil, nil, false, "none"
        ctx.log("Monitor detached")
    end
end

-- monitor_touch and monitor_resize events.
function M.handle(ev)
    if ev[1] == "monitor_touch" then
        if ui and ev[2] == monName then
            local before = confirm
            tapUsedConfirm = false
            BM.handleClick(ev[3], ev[4])
            if before and confirm == before and not tapUsedConfirm then cancelConfirm() end -- any other tap cancels
        end
    elseif ev[1] == "monitor_resize" then
        if ev[2] == monName then setupMonitor(true) end
    end
end

-- Every second: an unconfirmed Ack All / Forget runs out.
function M.tick(t)
    if confirm and t - confirm.at >= CONFIRM_MS then confirm = nil end
end

-- NavHUD stopped (Ctrl+T or a crash): say so, the screen is no longer live.
function M.stopped()
    if ui then
        try(BM.updateControl, "header", { items = { " NAVHUD STOPPED: alerts are not updated" },
            itemColor = colors.gray, itemTextColor = colors.white })
    end
end

return M
